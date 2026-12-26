"""Work out what to send to one host, and put it into a folder."""

from __future__ import annotations

import hashlib
import re
from collections.abc import Callable, Iterable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path
from typing import TypeVar

from . import plan
from .declared import Declared, Pinned
from .git import Mirrors, Remote, bundle, contains, git, has, same_origin
from .look import Look, Server
from .releases import (
    Files,
    GitHub,
    NoRelease,
    Release,
    Unusable,
    collect,
    collect_pinned,
    digest,
    for_machine,
    lay_out,
    member,
)
from .remote import HOST_SCRIPTS
from .run import CommandError

# GitHub answers these questions slowly, but many at once.
PARALLEL = 8
HOOKS = ".local/lib/dotfiles/merge-hooks.d/"
Item = TypeVar("Item")
Answer = TypeVar("Answer")


@dataclass(frozen=True)
class Source:
    """A dotfiles repository on this machine."""

    name: str
    directory: Path
    url: str
    latest: str


@dataclass(frozen=True)
class RepoStep:
    """A dotfiles repository of the host; a current one is only checked."""

    name: str
    old: str
    source: Source

    @property
    def behind(self) -> bool:
        """Return whether the host needs commits."""
        return self.old != self.source.latest


@dataclass(frozen=True)
class CheckoutStep:
    """A program that is a Git checkout; `mirror` is set when commits are sent."""

    name: str
    url: str
    have: str = ""
    remote: Remote | None = None
    mirror: Path | None = None


@dataclass(frozen=True)
class ReleaseStep:
    """A release that is sent."""

    name: str
    installed: str
    files: Files
    # What the program shows, if the dotfiles name its version: no other will do.
    shown: str = ""


@dataclass
class Proposal:
    """All that would happen on a host, and why it may not."""

    mode: str = "update"
    blockers: list[str] = field(default_factory=list)
    repos: list[RepoStep] = field(default_factory=list)
    checkouts: list[CheckoutStep] = field(default_factory=list)
    releases: list[ReleaseStep] = field(default_factory=list)
    dot: Files | None = None
    shdeps: Files | None = None
    # Why programs stay as they are: for now, or as long as there is no internet.
    left_out: list[str] = field(default_factory=list)
    waiting: list[str] = field(default_factory=list)
    stale: list[tuple[str, str]] = field(default_factory=list)
    retry: list[str] = field(default_factory=list)
    # Checkouts whose commands an update has to lead back to the current version.
    old_commands: list[str] = field(default_factory=list)
    # Versions that are installed, and that an update lets take over.
    next_versions: list[tuple[str, str]] = field(default_factory=list)
    servers: list[Server] = field(default_factory=list)

    @property
    def pending(self) -> bool:
        """Return whether the host needs anything."""
        return bool(
            self.mode != "update"
            or any(step.behind for step in self.repos)
            or any(step.mirror for step in self.checkouts)
            or self.releases
            or self.shdeps
            or self.stale
            or self.retry
            or self.old_commands
            or self.next_versions
        )

    @property
    def sent(self) -> set[str]:
        """Return the names of the programs that are sent."""
        return {step.name for step in self.releases} | {
            step.name for step in self.checkouts if step.mirror
        }


def takes_over_later(name: str, version: str) -> str:
    """Say that an installed version waits for the end of the old one."""
    return (
        f"{name}: {version} is installed and takes over in an update while the old one does not run"
    )


class Survey:
    """Compares hosts with GitHub. Answers are kept, so a second host is quick."""

    def __init__(self, sources: dict[str, Source], github: GitHub, mirrors: Mirrors) -> None:
        self.sources = sources
        self.github = github
        self.mirrors = mirrors
        self._latest: dict[str, Release | Unusable] = {}
        self._remotes: dict[str, Remote | CommandError] = {}

    def latest(self, repo: str) -> Release:
        """Return the newest release of a repository."""
        if repo not in self._latest:
            try:
                self._latest[repo] = self.github.latest(repo)
            except Unusable as error:
                self._latest[repo] = error
        answer = self._latest[repo]
        if isinstance(answer, Unusable):
            raise answer
        return answer

    def remote(self, name: str) -> Remote:
        """Return the default branch of a repository."""
        if name not in self._remotes:
            try:
                self._remotes[name] = self.mirrors.remote(name)
            except CommandError as error:
                self._remotes[name] = error
        answer = self._remotes[name]
        if isinstance(answer, CommandError):
            raise answer
        return answer

    def propose(self, look: Look) -> Proposal:
        """Compare a host with what is current."""
        proposal = Proposal(blockers=plan.cannot_run(look), servers=look.servers)
        if look.busy:
            proposal.blockers.append(f"another dot-offline update is at work there ({look.busy})")
        if proposal.blockers:
            return proposal
        records = plan.judge_records(look)
        proposal.mode = records.mode
        if records.blocked:
            proposal.blockers.append(records.blocked)
        self._repos(look, proposal)
        if proposal.blockers:
            return proposal
        declared = Declared()
        for step in proposal.repos:
            declared.add(step.source.directory, step.source.latest, look.machine)
        self._hooks(look, proposal)
        self._programs(look, declared, proposal)
        self._own_tools(look, proposal)
        waiting, real = plan.expected_failures(look, proposal.sent)
        named = {line.split(":")[0] for line in proposal.left_out}
        proposal.waiting += [line for line in waiting if line.split(":")[0] not in named]
        if look.last_outcome not in ("ok", "degraded") and not real and not look.failures:
            real.append(f"the last update there ended with '{look.last_outcome}'")
        proposal.waiting += [
            f"{name}: its setup is not complete; run `shdeps update` in a terminal there"
            for name in look.pending
            if name not in proposal.sent
        ]
        # Whatever went wrong, only a complete run can tell that it is over. One
        # that stopped before it began passes on what it had found.
        kind = {"failed": "problem", "stopped": "earlier"}.get(dict(look.result).get("status", ""))
        real += [value for key, value in look.result if key == kind]
        proposal.retry = real
        # An update leads back only the commands of what shdeps still installs
        # there. Any other would make every run a complete one, for nothing.
        installs = {name for name, row in look.deps.items() if row.status != "skipped"}
        proposal.old_commands = sorted(installs.intersection(look.old_commands))
        for name, version, in_use in look.next_versions:
            # Without the program's own setup, no update would ever finish this.
            if name not in installs or name in proposal.sent:
                continue
            if in_use:
                proposal.left_out.append(takes_over_later(name, version))
            else:
                proposal.next_versions.append((name, version))
        return proposal

    def _repos(self, look: Look, proposal: Proposal) -> None:
        for name, repo in look.repos.items():
            if name != "base" and look.active is not None and name not in look.active:
                continue
            if repo.unfinished == "unreadable":
                proposal.blockers.append(f"Git cannot read its {name} repository")
                continue
            source = self.sources.get(name)
            if source is None or not same_origin(source.url, repo.url):
                proposal.blockers.append(
                    f"its active repository {name} ({repo.url}) is not installed here"
                )
                continue
            if repo.unfinished == "busy":
                proposal.blockers.append(f"a Git command is at work in its {name} repository")
            elif repo.unfinished not in ("none", "leftover"):
                proposal.blockers.append(
                    f"its {name} repository is in the middle of a {repo.unfinished}"
                )
            if repo.dirty:
                proposal.blockers.append(f"its {name} repository has uncommitted changes")
            if repo.branch != "main" or repo.upstream != "origin/main":
                proposal.blockers.append(
                    f"its {name} repository is on {repo.branch} (from {repo.upstream}), not main"
                )
            if repo.head != source.latest and not (
                has(source.directory, repo.head)
                and contains(source.directory, repo.head, source.latest)
            ):
                proposal.blockers.append(f"its {name} repository has commits of its own")
            proposal.repos.append(RepoStep(name, repo.head, source))

    def _hooks(self, look: Look, proposal: Proposal) -> None:
        """Find leftover merge hooks that keep dot from running any."""
        base = self.sources["base"]
        shipped = {}
        listing = git(base.directory, "ls-tree", "--name-only", base.latest, "--", HOOKS)
        for path in listing.splitlines():
            if path.endswith(".sh"):
                shipped[hook_identity(path)] = path
        known = set()
        for hook in look.hooks:
            if shipped.get(hook.identity) in (None, hook.path):
                continue
            commits = git(base.directory, "log", "--format=%H", base.latest, "--", hook.path)
            for commit in commits.splitlines():
                try:
                    blob = git(base.directory, "rev-parse", f"{commit}:{hook.path}")
                except CommandError:
                    continue
                if blob == hook.blob:
                    known.add((hook.path, hook.blob))
                    proposal.stale.append((hook.path, hook.blob))
                    break
        proposal.blockers += plan.stale_hooks(look, shipped, known)

    def _programs(self, look: Look, declared: Declared, proposal: Proposal) -> None:
        found = plan.needs(look, declared, look.name)
        checkouts = list(found.checkouts)
        running = {server.kind for server in look.servers}

        for name in found.pinned:
            pinned = declared.pinned[name]
            row = look.deps.get(name)
            details = row.details if row else ""
            standing = plan.standing(details, pinned.tag, look.noted.get(name), pinned.shown)
            # A hook calls a working program missing when it is not the named one.
            missing = row is None or row.status != "installed"
            if standing == "current" and not missing:
                continue
            if name in running:
                proposal.left_out.append(f"{name}: {pinned.shown} waits; its server is running")
            elif standing == "held":
                proposal.left_out.append(f"{name}: {pinned.shown} did not install there before")
            else:
                self._pinned(name, details, pinned, look, proposal)

        def release(want: plan.Wanted) -> tuple[plan.Wanted, ReleaseStep | str | None]:
            stays = "is missing" if want.missing else f"stays at {want.installed or 'its version'}"
            try:
                newest = self.latest(want.repo)
                standing = plan.standing(want.installed, newest.tag, look.noted.get(want.name))
                if want.missing and standing == "current":
                    standing = "behind"
                if standing == "current":
                    return want, None
                if standing == "held":
                    return want, f"{want.name}: {stays}; {newest.tag} did not install there before"
                if want.either and not for_machine(newest.assets, look.machine):
                    return want, None
                files = collect(self.github, newest, look.machine)
            except NoRelease as error:
                return want, None if want.either else f"{want.name}: {stays}; {error}"
            except Unusable as error:
                return want, f"{want.name}: {stays}; {error}"
            return want, ReleaseStep(want.name, want.installed, files)

        for want, answer in in_parallel(release, found.releases):
            if isinstance(answer, ReleaseStep):
                proposal.releases.append(answer)
            elif answer:
                proposal.left_out.append(answer)
            elif want.either:
                checkouts.append(want.name)

        def checkout(name: str) -> CheckoutStep | str:
            return self._checkout(name, look, name in declared.deps)

        names = checkouts + [name for name in look.checkouts if name not in checkouts]
        for step in in_parallel(checkout, names):
            if isinstance(step, CheckoutStep):
                proposal.checkouts.append(step)
            else:
                proposal.left_out.append(step)

    def _pinned(
        self, name: str, details: str, pinned: Pinned, look: Look, proposal: Proposal
    ) -> None:
        try:
            files = collect_pinned(self.github, pinned)
        except Unusable as error:
            proposal.left_out.append(f"{name}: stays at {details or 'its version'}; {error}")
            return
        proposal.releases.append(ReleaseStep(name, details, files, pinned.shown))

    def _checkout(self, name: str, look: Look, declared: bool) -> CheckoutStep | str:
        there = look.checkouts.get(name)
        url = there.url if there else f"https://github.com/{name}"
        if not declared or (there and look.deps.get(name, plan.NOTHING).method != "github:repo"):
            # Not a checkout for shdeps, or not declared any more. Only what is
            # declared here is fetched: the host must not choose what it gets.
            return CheckoutStep(name, url)
        if not same_origin(url, f"https://github.com/{name}"):
            return f"{name}: stays; it comes from {url}"
        try:
            remote = self.remote(name)
            if there is None:
                return CheckoutStep(name, url, "", remote, self.mirrors.get(name, remote))
            if there.head == remote.commit:
                return CheckoutStep(name, url)
            if there.branch != remote.branch or there.upstream != f"origin/{remote.branch}":
                return f"{name}: stays; the checkout there is on {there.branch}"
            mirror = self.mirrors.get(name, remote)
        except CommandError as error:
            return f"{name}: stays; {error}"
        if not has(mirror, there.head) or not contains(mirror, there.head, remote.commit):
            return f"{name}: stays; the checkout there has commits of its own"
        return CheckoutStep(name, url, there.head, remote, mirror)

    def _own_tools(self, look: Look, proposal: Proposal) -> None:
        """Get dot and shdeps, which do the update; without them there is none."""
        try:
            proposal.dot = collect(self.github, self.latest(plan.DOT), look.machine)
            newest = self.latest(plan.SHDEPS)
            shdeps = collect(self.github, newest, look.machine)
        except Unusable as error:
            proposal.blockers.append(f"dot and shdeps cannot be sent: {error}")
            return
        if b"SHDEPS_RELEASE_DIR" not in (member(shdeps, "shdeps") or b""):
            proposal.blockers.append(f"shdeps {newest.tag} cannot install from a folder yet")
        # dot accepts exactly one installer of shdeps. With another it would
        # look for its own on the network and leave out all programs.
        installer = hashlib.sha256(member(shdeps, "install.sh") or b"").hexdigest()
        if installer.encode() not in (member(proposal.dot, "support/shdeps.lock") or b""):
            proposal.blockers.append(
                f"dot {proposal.dot.release.tag} and shdeps {newest.tag} do not fit together"
            )
        if plan.standing(look.shdeps, newest.tag, None) != "current":
            proposal.shdeps = shdeps


def in_parallel(call: Callable[[Item], Answer], items: Iterable[Item]) -> list[Answer]:
    """Call a function for many items at once and keep their order."""
    with ThreadPoolExecutor(PARALLEL) as pool:
        return list(pool.map(call, items))


def hook_identity(path: str) -> str:
    """Return dot's name for a merge hook; hook_identity in host/common.sh is the same."""
    key = path.rsplit("/", 1)[-1].removesuffix(".sh").removesuffix(".serial")
    match = re.fullmatch(r"[0-9]+[-_]([a-z][a-z0-9-]*)", key)
    return match.group(1) if match else key


def write(proposal: Proposal, look: Look, folder: Path) -> str:
    """Write everything that a host needs into an empty folder.

    Returns the checksum of its list of checksums. That one number, given to
    the host over the login itself, covers every file.
    """
    bundles = folder / "bundles"
    bundles.mkdir(mode=0o700)
    facts: list[tuple[str, ...]] = [("mode", proposal.mode)]
    if proposal.mode != "update":
        facts.append(("snapshot", look.snapshot))
    if proposal.stale:
        # No hook ran while they were in the way, so all have to run now.
        facts.append(("force",))
    if proposal.servers:
        facts.append(("prune", "never"))
    if proposal.shdeps:
        facts.append(("shdeps", "yes"))
    for server in proposal.servers:
        facts.append(("server", server.kind, server.pid, server.start))
    for path, blob in proposal.stale:
        facts.append(("stale", path, blob))
    for repo in proposal.repos:
        name = "-"
        if repo.behind:
            name = f"{repo.name}.bundle"
            source = repo.source
            bundle(source.directory, "main", source.latest, repo.old, bundles / name)
        facts.append(("repo", repo.name, repo.old, name, repo.source.latest))
    for step in proposal.checkouts:
        name = "-"
        if step.mirror and step.remote:
            name = f"dep.{step.name.replace('/', '+')}.bundle"
            bundle(step.mirror, step.remote.branch, step.remote.commit, step.have, bundles / name)
        facts.append(("checkout", step.name, name, step.url))
    for entry in proposal.releases:
        facts.append(("release", entry.name, entry.files.release.tag))
    if look.tmp_noexec:
        (folder / "own-tmp").touch()

    releases = {entry.files.release.repo: entry.files for entry in proposal.releases}
    for tool in (proposal.dot, proposal.shdeps):
        if tool:
            releases[tool.release.repo] = tool
    lay_out(releases.values(), folder / "releases")

    for fact in facts:
        if any("\t" in part or "\n" in part for part in fact):
            raise ValueError(f"a name with a tab or a line break: {fact!r}")
    (folder / "plan").write_text(
        "".join("\t".join(fact) + "\n" for fact in facts), encoding="utf-8"
    )
    parts = [
        (HOST_SCRIPTS / name).read_text(encoding="utf-8") for name in ("common.sh", "apply.sh")
    ]
    (folder / "apply.sh").write_text("\n".join(parts), encoding="utf-8")
    sums = [
        f"{digest(path)}  {path.relative_to(folder).as_posix()}\n"
        for path in sorted(folder.rglob("*"))
        if path.is_file()
    ]
    (folder / "SUMS").write_text("".join(sums), encoding="utf-8")
    return digest(folder / "SUMS")
