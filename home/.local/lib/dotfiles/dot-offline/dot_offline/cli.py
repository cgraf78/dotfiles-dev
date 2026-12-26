"""The command `dot-offline`."""

from __future__ import annotations

import argparse
import codecs
import enum
import os
import secrets
import shutil
import signal
import sys
import tempfile
import termios
import time
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from pathlib import Path

from . import hosts, local, look, plan, report
from .git import Mirrors
from .look import Look
from .proposal import Proposal, Survey, takes_over_later, write
from .releases import GitHub, Unusable
from .remote import Connection, HostError, Unreachable, address
from .run import CommandError

# On the host the files, their unpacked form and the new versions exist at once.
SPACE_FACTOR = 3
SPACE_SPARE = 200_000_000


class Outcome(enum.Enum):
    """How a host ended up, with the word for the summary."""

    UPDATED = "updated"
    CURRENT = "nothing to do"
    PLANNED = "dry run"
    FAILED = "FAILED"
    STOPPED = "left alone"


@dataclass(frozen=True)
class Result:
    """The last line for a host."""

    host: str
    outcome: Outcome
    text: str = ""


@dataclass(frozen=True)
class Options:
    """What the user asked for."""

    dry_run: bool
    adopt: bool
    reinit: bool
    interactive: bool


USAGE = """\
usage: dot-offline [-n | --dry-run] [--adopt] [--reinit] [HOST...]

Update the dotfiles and their programs on hosts that cannot reach the internet.
Everything is downloaded and checked here, copied over ssh, checked again there,
and installed by the host's own `dot update`. HOST is anything that ssh accepts.
Without HOST, the hosts of this list are updated, one after the other:

  {list}    (HOST [NOTE] per line, # for comments)

A host with a note, or with a running tmux or Herdr server, is updated only
after a question. Running servers are never restarted, reloaded or replaced.

  -n, --dry-run  show what would happen; nothing changes on the host
      --adopt    let dot accept a ~/.dotfiles that was replaced after dot init
      --reinit   move the leftover of a failed dot init aside
  -h, --help     show this text

exit status: 0 all hosts are up to date (or dry run), 1 a host failed, 2 usage,
3 a host was left alone by a safety check or by your answer
"""


def say(text: str = "") -> None:
    """Print at once, so that the order of the two hosts' words is kept."""
    print(report.printable(text), flush=True)


def listing(title: str, lines: Sequence[str]) -> None:
    """Print lines below a title, if there are any."""
    if lines:
        say(f"{title}:")
        for line in lines:
            say(f"  {line}")


def confirm(host: hosts.Host, found: Look, options: Options) -> str:
    """Ask before an update that can matter to somebody; return why not, or nothing."""
    if not host.note and not found.servers:
        return ""
    say()
    if found.servers:
        listing("Running in your sessions there", report.jobs(found))
        say("The servers and what runs in them go on. The new configuration is installed but")
        say("not loaded into them. Programs, libraries and shell files are replaced, so a job")
        say("that starts or reads one of them later gets the new version.")
    if any(server.kind == "tmux" for server in found.servers):
        say("An autossh link that reconnects at a bad moment of the update can give up. Its tmux")
        say(f"session goes on; to open it again: ds --mux tmux --target SESSION {host.name}")
    if host.note:
        say(f"Your note for {host.name}: {host.note}")
    if not options.interactive:
        return "it needs your answer; run this command in a terminal"
    # Only what is typed after the question is an answer to it.
    termios.tcflush(sys.stdin, termios.TCIFLUSH)
    try:
        answer = input(f"Update {host.name} now? [y/N] ")
    except EOFError:
        answer = ""
    return "" if answer.strip().lower() in ("y", "yes") else "you said no"


class Update:
    """The way of one host from the first look to the last line."""

    def __init__(
        self, host: hosts.Host, options: Options, survey: Survey, listed: Sequence[hosts.Host] = ()
    ) -> None:
        self.host = host
        self.options = options
        self.survey = survey
        self.listed = list(listed)

    def _end(self, outcome: Outcome, text: str = "") -> Result:
        return Result(self.host.name, outcome, text)

    def run(self) -> Result:
        """Update the host; every expected trouble becomes the result."""
        try:
            with Connection(self.host.name, self.options.interactive) as connection:
                connection.open()
                return self._run(connection)
        except (Unreachable, HostError, look.LookError, CommandError, Unusable, OSError) as error:
            return self._end(Outcome.FAILED, str(error))
        except Exception as error:  # A mistake in here must not cost the other hosts their turn.
            return self._end(Outcome.FAILED, f"unexpected {type(error).__name__}: {error}")

    def _run(self, connection: Connection) -> Result:
        say(f"Looking at {self.host.name}")
        found = look.parse(connection.ask("look.sh"))
        note = hosts.reminder(self.host, found.name, self.listed, address)
        self.host = hosts.Host(self.host.name, note)
        if not found.busy:
            last, problems = report.last_run(found)
            if last:
                say(last)
                for problem in problems:
                    say(f"  {problem}")
        say("Comparing it with GitHub and getting what it needs")
        proposal = self.survey.propose(found)
        if proposal.blockers:
            listing(f"{self.host.name} cannot be updated", proposal.blockers + found.gate_lines)
            return self._end(Outcome.STOPPED, "; ".join(proposal.blockers))
        listing("Stays as it is", proposal.left_out)
        listing("Cannot be installed without the internet", proposal.waiting)
        if not proposal.pending:
            return self._end(Outcome.CURRENT, waiting(proposal))
        listing("Changes", report.changes(proposal))

        with tempfile.TemporaryDirectory(prefix="dot-offline.") as scratch:
            folder = Path(scratch)
            checksum = write(proposal, found, folder)
            size = sum(path.stat().st_size for path in folder.rglob("*") if path.is_file())
            say(f"To send: {report.megabytes(size)}")
            if size * SPACE_FACTOR + SPACE_SPARE > found.space_kb * 1024:
                return self._end(
                    Outcome.STOPPED,
                    f"it has {report.megabytes(found.space_kb * 1024)} of free space, and the "
                    f"update needs {report.megabytes(size * SPACE_FACTOR + SPACE_SPARE)}",
                )
            for mode, allowed in (("adopt", self.options.adopt), ("reinit", self.options.reinit)):
                if proposal.mode == mode and not allowed:
                    return self._end(Outcome.STOPPED, f"it needs --{mode}, see the changes above")
            if self.options.dry_run:
                if found.servers:
                    listing("Running in your sessions there", report.jobs(found))
                if self.host.note:
                    say(f"Your note for {self.host.name}: {self.host.note}")
                return self._end(Outcome.PLANNED, "changes are waiting")
            refusal = confirm(self.host, found, self.options)
            if refusal:
                return self._end(Outcome.STOPPED, refusal)
            if found.kills_on_logout:
                say("This host ends all programs at logout: keep this connection open.")
            return self._apply(connection, proposal, folder, checksum, found.kills_on_logout)

    def _apply(
        self,
        connection: Connection,
        proposal: Proposal,
        folder: Path,
        checksum: str,
        ends_with_us: bool,
    ) -> Result:
        run = f"{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(4)}"
        say(f"Sending the files to {self.host.name}")
        connection.send(folder, run)
        try:
            started = connection.start(run, checksum)
            connection.follow(run, started, log_printer())
        except (Unreachable, KeyboardInterrupt) as error:
            goes_on = "the update there goes on by itself"
            if ends_with_us:
                goes_on = "the update there may have ended with the connection"
            say(f"{goes_on[0].upper()}{goes_on[1:]}. Run this command again")
            say("later: it shows how the update ended and does what is left.")
            if isinstance(error, KeyboardInterrupt):
                raise
            return self._end(Outcome.FAILED, f"{error}; {goes_on}")
        return self._judge(connection, proposal, run)

    def _judge(self, connection: Connection, proposal: Proposal, run: str) -> Result:
        """Look at the host again and compare, instead of trusting the update's word."""
        found = look.parse(connection.ask("look.sh"))
        outcome = dict(found.result)
        problems = report.problems(found)
        if outcome.get("run") != run:
            return self._end(Outcome.FAILED, "the update there ended without a result")
        kept = [value for key, value in found.result if key == "kept"]
        listing("Moved aside", kept)
        if outcome.get("status") == "stopped":
            return self._end(Outcome.STOPPED, "; ".join(problems))
        _, real = plan.expected_failures(found, proposal.sent)
        problems += real
        for step in proposal.releases:
            row = found.deps.get(step.name, plan.NOTHING)
            tag = step.files.release.tag
            noted = found.noted.get(step.name)
            standing = plan.standing(row.details, tag, noted, step.shown)
            # After a change to `missing`, the note alone looks like a success.
            if row.status == "missing" or standing != "current":
                problems.append(f"{step.name} did not get {tag}; it is {row.details or 'missing'}")
        after = self.survey.propose(found)
        problems += after.blockers
        # These are among the problems already.
        after.retry = []
        # What ran during the update has ended since, and the next run finishes
        # this. A version that should have taken over in this run is a problem.
        ended = [waits for waits in after.next_versions if waits not in proposal.next_versions]
        after.left_out += [takes_over_later(*waits) for waits in ended]
        after.next_versions = [waits for waits in after.next_versions if waits not in ended]
        if after.pending:
            problems += [f"still to do: {line}" for line in report.changes(after)]
        if problems:
            listing("Problems", problems)
            return self._end(Outcome.FAILED, "; ".join(problems))
        return self._end(Outcome.UPDATED, waiting(after))


def waiting(proposal: Proposal) -> str:
    """Return the names of the programs that stay old, for the last line."""
    names = dict.fromkeys(line.split(":")[0] for line in proposal.left_out + proposal.waiting)
    return f"waiting: {', '.join(names)}" if names else ""


def log_printer() -> Callable[[bytes], None]:
    """Return what prints the update's own output as it comes."""
    # A block can end in the middle of a character.
    decoder = codecs.getincrementaldecoder("utf-8")("replace")

    def show(block: bytes) -> None:
        sys.stdout.write(report.printable(decoder.decode(block)))
        sys.stdout.flush()

    return show


def forget_old_files(cache: Path, days: int = 30) -> None:
    """Remove downloads that no run has used for a while."""
    for pattern in ("files/*", "repos/*/*.git", "verified/*"):
        for path in cache.glob(pattern):
            if time.time() - path.stat().st_mtime <= days * 86400:
                continue
            if path.is_dir():
                shutil.rmtree(path, ignore_errors=True)
            else:
                path.unlink(missing_ok=True)


def interrupt(*_: object) -> None:
    """End like after Ctrl-C, which logs out and removes the temporary files."""
    raise KeyboardInterrupt


def parse(arguments: Sequence[str], source: Path) -> tuple[Options, list[str]] | int:
    """Read the command line, or return the exit status."""
    usage = USAGE.format(list=source)
    parser = argparse.ArgumentParser(prog="dot-offline", add_help=False, usage=argparse.SUPPRESS)
    parser.add_argument("-n", "--dry-run", action="store_true")
    parser.add_argument("--adopt", action="store_true")
    parser.add_argument("--reinit", action="store_true")
    parser.add_argument("-h", "--help", action="store_true")
    parser.add_argument("hosts", nargs="*")
    try:
        found = parser.parse_intermixed_args(arguments)
    except SystemExit:
        print(usage, end="", file=sys.stderr)
        return 2
    if found.help:
        print(usage, end="")
        return 0
    for name in found.hosts:
        if not hosts.valid(name):
            print(f"dot-offline: not a host name: {name}", file=sys.stderr)
            return 2
    interactive = sys.stdin.isatty() and sys.stdout.isatty()
    return Options(found.dry_run, found.adopt, found.reinit, interactive), found.hosts


def main(arguments: Sequence[str]) -> int:
    """Update every host and return the exit status."""
    # A closed terminal, or a polite kill. `nohup` wants the first one ignored.
    for number in (signal.SIGHUP, signal.SIGTERM):
        if signal.getsignal(number) != signal.SIG_IGN:
            signal.signal(number, interrupt)
    try:
        return _main(arguments)
    except KeyboardInterrupt:
        return 130


def _main(arguments: Sequence[str]) -> int:
    home = Path(os.environ["HOME"])
    source = hosts.list_path(dict(os.environ))
    parsed = parse(arguments, source)
    if isinstance(parsed, int):
        return parsed
    options, names = parsed
    try:
        listed = hosts.load(source)
        chosen = hosts.select(names, listed, address)
    except hosts.ListError as error:
        print(f"dot-offline: {error}", file=sys.stderr)
        return 2
    if not chosen:
        print(USAGE.format(list=source), end="", file=sys.stderr)
        return 2
    for tool in ("dot", "gh", "git", "ssh"):
        if shutil.which(tool) is None:
            print(f"dot-offline: {tool} is not installed here", file=sys.stderr)
            return 1

    os.umask(0o077)
    base = os.environ.get("XDG_CACHE_HOME", "")
    cache = (Path(base) if base.startswith("/") else home / ".cache") / "dot-offline"
    try:
        local.fetch()
        sources = local.sources(home)
    except local.NotReady as error:
        print(f"dot-offline: {error}", file=sys.stderr)
        return 1
    survey = Survey(sources, GitHub(cache / "files"), Mirrors(cache / "repos"))
    results: list[Result] = []
    try:
        for host in chosen:
            say()
            results.append(Update(host, options, survey, listed).run())
    except KeyboardInterrupt:
        summary(results)
        raise
    finally:
        forget_old_files(cache)
    summary(results)
    outcomes = {result.outcome for result in results}
    if Outcome.FAILED in outcomes:
        return 1
    return 3 if Outcome.STOPPED in outcomes else 0


def summary(results: Sequence[Result]) -> None:
    """Print the last line of every host."""
    say()
    for result in results:
        say(f"{result.host}: {result.outcome.value}{'; ' if result.text else ''}{result.text}")
