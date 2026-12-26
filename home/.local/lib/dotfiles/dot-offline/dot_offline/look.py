"""What a host says about itself: the output of host/look.sh as values."""

from __future__ import annotations

import re
from dataclasses import dataclass, field

# A commit, never another way to name one: Git would resolve that here, in a
# repository that the host may know nothing about.
COMMIT = re.compile(r"[0-9a-f]{40}(?:[0-9a-f]{24})?")


class LookError(Exception):
    """The host's answer is incomplete."""


@dataclass(frozen=True)
class Repo:
    """A dotfiles repository on the host."""

    name: str
    head: str
    branch: str
    upstream: str
    dirty: bool
    url: str
    unfinished: str = "none"


@dataclass(frozen=True)
class Dependency:
    """A row of `shdeps list`."""

    method: str
    status: str
    details: str


@dataclass(frozen=True)
class Checkout:
    """A dependency that shdeps keeps as a Git checkout."""

    head: str
    branch: str
    upstream: str
    url: str


@dataclass(frozen=True)
class Noted:
    """The release that an earlier run sent, with the versions before and after.

    `failures` counts the runs in a row after which the version was the same.
    """

    tag: str
    before: str
    after: str
    failures: int = 0


@dataclass(frozen=True)
class Server:
    """A running tmux or Herdr server of the user."""

    kind: str
    pid: str
    start: str


@dataclass(frozen=True)
class Job:
    """A process at the end of a chain below a server."""

    server: str
    pid: str
    user: str
    seconds: int
    command: str


@dataclass(frozen=True)
class Failure:
    """One failed item of an update."""

    stage: str
    item: str
    detail: str


@dataclass(frozen=True)
class Hook:
    """A merge hook on the host that its base repository does not track."""

    path: str
    identity: str
    blob: str


@dataclass
class Look:
    """Everything known about a host. `-` marks what the host could not tell."""

    home: str = "-"
    user: str = "-"
    name: str = "-"
    system: str = "-"
    machine: str = "-"
    bash: str = "-"
    git: str = "-"
    space_kb: int = 0
    tmp_noexec: bool = False
    kills_on_logout: bool = False
    install_dir: str = "-"
    bin_dir: str = "-"
    missing_tools: list[str] = field(default_factory=list)
    dot: str = "-"
    active: list[str] | None = None
    repos: dict[str, Repo] = field(default_factory=dict)
    gate: str = "error"
    gate_lines: list[str] = field(default_factory=list)
    init: list[str] = field(default_factory=lambda: ["none"] + ["-"] * 5)
    adopt: list[str] = field(default_factory=lambda: ["-"] * 4)
    transaction: list[str] = field(default_factory=lambda: ["none", "-", "-"])
    snapshot: str = "-"
    legacy: str = "-"
    hooks: list[Hook] = field(default_factory=list)
    last_outcome: str = "none"
    last_stages: list[str] = field(default_factory=list)
    failures: list[Failure] = field(default_factory=list)
    # dot names only the first few of each stage and counts the others.
    more_failures: dict[str, int] = field(default_factory=dict)
    shdeps: str = "-"
    shdeps_silent: bool = False
    deps: dict[str, Dependency] = field(default_factory=dict)
    checkouts: dict[str, Checkout] = field(default_factory=dict)
    noted: dict[str, Noted] = field(default_factory=dict)
    # Programs that are installed, but whose setup did not succeed.
    pending: list[str] = field(default_factory=list)
    # Checkouts whose commands were left at the version before an update.
    old_commands: list[str] = field(default_factory=list)
    # Program, version, and whether the program runs.
    next_versions: list[tuple[str, str, bool]] = field(default_factory=list)
    servers: list[Server] = field(default_factory=list)
    jobs: list[Job] = field(default_factory=list)
    busy: str = ""
    leftovers: list[str] = field(default_factory=list)
    result: list[tuple[str, str]] = field(default_factory=list)


def _known(value: str) -> str:
    return "" if value == "-" else value


def _commit(value: str) -> str:
    if value != "-" and not COMMIT.fullmatch(value):
        raise ValueError(f"not a commit: {value}")
    return value


def parse(text: str) -> Look:
    """Turn the host's lines into a Look. Lines that are not facts are ignored.

    A login shell may print a greeting first, so unknown lines are normal. The
    last fact is `end`; without it the answer was cut off and nothing in it may
    be used.
    """
    look = Look()
    complete = False
    for line in text.splitlines():
        kind, *f = line.split("\t")
        try:
            complete = _take(look, kind, f) or complete
        except (IndexError, ValueError) as error:
            raise LookError(f"cannot read the host's answer: {line!r}") from error
    if not complete:
        raise LookError("the host's answer is incomplete")
    return look


def _take(look: Look, kind: str, f: list[str]) -> bool:
    """Store one fact and return whether it was the last one."""
    if kind == "home":
        look.home, look.user, look.name = f[:3]
    elif kind == "system":
        look.system, look.machine, look.bash, look.git = f[:4]
    elif kind == "space":
        look.space_kb = int(f[0])
    elif kind == "tmp_noexec":
        look.tmp_noexec = f[0] == "yes"
    elif kind == "kills_on_logout":
        look.kills_on_logout = f[0] == "true"
    elif kind == "dirs":
        look.install_dir, look.bin_dir = f[:2]
    elif kind == "missing_tools":
        look.missing_tools = _known(f[0]).split()
    elif kind == "dot":
        look.dot = f[0]
    elif kind == "active":
        look.active = None if f[0] == "?" else _known(f[0]).split()
    elif kind == "repo":
        look.repos[f[0]] = Repo(f[0], _commit(f[1]), f[2], f[3], f[4] == "yes", f[5], f[6])
    elif kind == "gate":
        look.gate = f[0]
    elif kind == "gate_line":
        look.gate_lines.append(f[0])
    elif kind == "init":
        look.init = f
    elif kind == "adopt":
        look.adopt = f[:4]
    elif kind == "transaction":
        look.transaction = f
    elif kind == "snapshot":
        look.snapshot = f[0]
    elif kind == "legacy":
        look.legacy = f[0]
    elif kind == "hook":
        look.hooks.append(Hook(f[0], f[1], f[2]))
    elif kind == "last":
        look.last_outcome = f[1]
        look.last_stages = [stage for stage in _known(f[2]).split(",") if stage]
    elif kind == "failure":
        if f[0] == "more":
            look.more_failures[f[1]] = int(f[2])
        else:
            look.failures.append(Failure(f[1], f[2], _known(f[3])))
    elif kind == "shdeps":
        look.shdeps = f[0]
    elif kind == "shdeps_silent":
        look.shdeps_silent = True
    elif kind == "dep":
        look.deps[f[0]] = Dependency(f[1], f[2], _known(f[3]))
    elif kind == "checkout":
        look.checkouts[f[0]] = Checkout(_commit(f[1]), *f[2:5])
    elif kind == "noted":
        look.noted[f[0]] = Noted(f[1], f[2], f[3], int(f[4]))
    elif kind == "pending":
        look.pending.append(f[0])
    elif kind == "old_command":
        look.old_commands.append(f[0])
    elif kind == "next":
        look.next_versions.append((f[0], f[1], f[2] == "runs"))
    elif kind == "server":
        look.servers.append(Server(f[0], f[1], f[2]))
    elif kind == "job":
        look.jobs.append(Job(f[0], f[1], f[2], int(f[3]), f[4]))
    elif kind == "busy":
        look.busy = f[0]
    elif kind == "leftover":
        look.leftovers.append(f[0])
    elif kind == "result":
        look.result.append((f[0], f[1]))
    return kind == "end"
