"""Talk to a host over ssh, with one login for everything."""

from __future__ import annotations

import io
import shlex
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import IO, cast

from .run import CommandError, text

HOST_SCRIPTS = Path(__file__).resolve().parent.parent / "host"
# ssh itself failed, not the command on the host.
SSH_FAILED = 255

# Commands only: no terminal, none of the user's tunnels a second time, and
# nothing that their config starts on every login. A dead connection ends after
# a minute.
OPTIONS = (
    *("-T", "-o", "RequestTTY=no", "-o", "RemoteCommand=none", "-o", "PermitLocalCommand=no"),
    *("-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no", "-o", "ForwardX11=no"),
    *("-o", "ConnectTimeout=20", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=4"),
    *("-o", "LogLevel=ERROR"),
)
LOG_STARTS = b"-- dot-offline log --\n"
# Keeps a login shell from joining the user's session there.
NO_SESSION = "env NO_MUX=1 NO_TMUX=1"


class Unreachable(Exception):
    """The host cannot be reached, or the connection ended."""


class HostError(Exception):
    """A script on the host failed; its own words are the text."""


@dataclass(frozen=True)
class Started:
    """The update on the host, named so that no other process can be meant."""

    pid: str
    start: str


def address(name: str) -> str:
    """Return what ssh connects to for a name, to tell two names of a host."""
    try:
        config = text(["ssh", "-G", "--", name], timeout=20)
    except CommandError:
        return name
    values = dict(line.split(" ", 1) for line in config.splitlines() if " " in line)
    return f"{values.get('hostname', name)}:{values.get('port', '22')}"


def script(name: str) -> str:
    """Return a host script behind the shared functions.

    It is a function in a subshell: Bash has read all of it before the first
    command runs, so no command can take the rest of it as its input, and the
    strict settings do not reach the login shell's own logout file.
    """
    common = (HOST_SCRIPTS / "common.sh").read_text(encoding="utf-8")
    body = (HOST_SCRIPTS / name).read_text(encoding="utf-8")
    return f'main() (\n{common}\n{body}\n)\nmain "$@"\n'


class Connection:
    """One host. The first use logs in; everything later shares that login."""

    def __init__(self, host: str, interactive: bool) -> None:
        self.host = host
        self.interactive = interactive
        # The path of a socket can have about 100 characters, and ssh adds some.
        place = "/tmp" if len(tempfile.gettempdir()) > 60 else None
        self._folder = Path(tempfile.mkdtemp(prefix="dot-offline.", dir=place))
        self._control = self._folder / "ssh"

    def __enter__(self) -> Connection:
        return self

    def __exit__(self, *_: object) -> None:
        self.close()

    def _ssh(self, *arguments: str) -> list[str]:
        # Without a terminal nobody can answer a question for a password.
        batch = "no" if self.interactive else "yes"
        shared = ["-o", f"ControlPath={self._control}", "-o", f"BatchMode={batch}"]
        return ["ssh", *OPTIONS, *shared, *arguments]

    def open(self) -> None:
        """Log in, or explain why not."""
        try:
            done = subprocess.run(
                # An hour is enough for an answer to the question. If this program
                # gets killed, the login does not stay for longer than that.
                self._ssh("-o", "ControlMaster=yes", "-o", "ControlPersist=3600", "-Nf", self.host),
                stdin=None if self.interactive else subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                # The connection stays in the background, so it must not hold a pipe.
                stderr=None,
                timeout=300,
            )
        except subprocess.TimeoutExpired as error:
            raise Unreachable(f"no login to {self.host} within 5 minutes") from error
        if done.returncode != 0:
            raise Unreachable(f"cannot log in to {self.host}")

    def close(self) -> None:
        """Log out."""
        if self._control.exists():
            subprocess.run(
                self._ssh("-O", "exit", self.host), stdin=subprocess.DEVNULL, capture_output=True
            )
        shutil.rmtree(self._folder, ignore_errors=True)

    def _command(self, arguments: tuple[str, ...]) -> str:
        return f"{NO_SESSION} bash -l -s -- {shlex.join(arguments)}"

    def ask(self, name: str, *arguments: str, timeout: float = 300) -> str:
        """Run a host script and return what it says."""
        try:
            done = subprocess.run(
                self._ssh(self.host, self._command(arguments)),
                input=script(name).encode(),
                capture_output=True,
                timeout=timeout,
            )
        except subprocess.TimeoutExpired as error:
            raise Unreachable(f"{self.host} did not answer in {timeout:.0f} seconds") from error
        output = done.stdout.decode("utf-8", "replace")
        if done.returncode == SSH_FAILED:
            raise Unreachable(f"the connection to {self.host} ended")
        if done.returncode != 0:
            words = done.stderr.decode("utf-8", "replace").strip() or output.strip()
            raise HostError(words or f"{name} failed on {self.host} ({done.returncode})")
        return output

    def send(self, folder: Path, run: str) -> None:
        """Copy a folder into the run folder on the host, which must be new."""
        # The checksums are compared there, by start.sh, before anything is used.
        command = (
            'umask 077 && mkdir -p "$HOME/.cache/dot-offline" && cd "$HOME/.cache/dot-offline" && '
            f"mkdir run.{run} && tar -xf - -C run.{run}"
        )
        sender = subprocess.Popen(
            self._ssh(self.host, f"sh -c {shlex.quote(command)}"),
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )
        stream = cast(IO[bytes], sender.stdin)
        broken = False
        try:
            with tarfile.open(fileobj=stream, mode="w|") as archive:
                for path in sorted(folder.rglob("*")):
                    entry = archive.gettarinfo(path, path.relative_to(folder).as_posix())
                    entry.uid = entry.gid = 0
                    entry.uname = entry.gname = ""
                    entry.mode = 0o700 if path.is_dir() else 0o600
                    if entry.isfile():
                        with path.open("rb") as content:
                            archive.addfile(entry, content)
                    else:
                        archive.addfile(entry)
        except BrokenPipeError:
            broken = True
        try:
            stream.close()
        except BrokenPipeError:
            broken = True
        words = cast(IO[bytes], sender.stderr).read().decode("utf-8", "replace").strip()
        code = sender.wait()
        if code == SSH_FAILED:
            raise Unreachable(f"the connection to {self.host} ended while files were sent")
        if code != 0 or broken:
            raise HostError(f"the files could not be stored there: {words or code}")

    def start(self, run: str, checksum: str) -> Started:
        """Check the files on the host and start the update."""
        for line in self.ask("start.sh", run, checksum).splitlines():
            kind, *fields = line.split("\t")
            if kind == "started" and len(fields) == 2:
                return Started(*fields)
        raise HostError("the update did not start")

    def follow(self, run: str, started: Started, show: Callable[[bytes], None]) -> None:
        """Show the update's output until it ends, across short interruptions."""
        seen = 0
        pauses = [2.0, 5.0, 10.0, 30.0, 60.0]
        while True:
            reader = subprocess.Popen(
                self._ssh(self.host, self._command((run, started.pid, started.start, str(seen)))),
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
            )
            try:
                sink = cast(IO[bytes], reader.stdin)
                try:
                    sink.write(script("follow.sh").encode())
                    sink.close()
                except BrokenPipeError:
                    pass
                source = cast(io.BufferedReader, reader.stdout)
                head: bytes | None = b""
                while block := source.read1(65536):
                    if head is not None:
                        head += block
                        if LOG_STARTS not in head:
                            continue
                        block, head = head.split(LOG_STARTS, 1)[1], None
                    seen += len(block)
                    show(block)
                    pauses = [2.0, 5.0, 10.0, 30.0, 60.0]
                if reader.wait() == 0:
                    return
            finally:
                if reader.poll() is None:
                    reader.kill()
                    reader.wait()
            if not pauses:
                raise Unreachable(f"the connection to {self.host} ended")
            print("dot-offline: connection lost; trying again", file=sys.stderr)
            time.sleep(pauses.pop(0))
