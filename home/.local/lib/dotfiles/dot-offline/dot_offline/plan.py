"""Decide what a host needs. Everything here works on values and touches nothing."""

from __future__ import annotations

import re
from dataclasses import dataclass, field

from .declared import Declared
from .look import Dependency, Look, Noted

# What the programs on the host need: dot's oldest Bash, and the oldest Git that
# takes settings from the environment.
OLDEST_BASH = (4, 4)
OLDEST_GIT = (2, 31)
MACHINES = ("x86_64", "aarch64")
SHDEPS = "cgraf78/shdeps"
DOT = "cgraf78/dot"
NOTHING = Dependency("", "missing", "")


def numbers(version: str) -> tuple[int, ...]:
    """Return the leading numbers of a version, for comparing."""
    return tuple(int(part) for part in re.findall(r"\d+", version)[:3])


def cannot_run(look: Look) -> list[str]:
    """Return why this tool cannot work on a host at all."""
    reasons = []
    if look.system != "Linux" or look.machine not in MACHINES:
        reasons.append(
            f"it runs {look.system} on {look.machine}; only Linux on x86_64 or aarch64 is supported"
        )
    if look.dot == "-" or "base" not in look.repos:
        # Other answers can be wrong without it, since the dotfiles' own
        # launchers need it too.
        reasons.append("dotfiles are not installed there; this command only updates")
        return reasons
    if look.shdeps == "-":
        reasons.append("shdeps is not installed there as a release")
    elif look.shdeps_silent:
        reasons.append("`shdeps list` does not work there, or its temporary folder is full")
    if numbers(look.bash) < OLDEST_BASH:
        reasons.append(f"its Bash {look.bash} is older than 4.4")
    if numbers(look.git) < OLDEST_GIT:
        reasons.append(
            "it has no Git"
            if look.git == "-"
            else f"its Git {look.git} is older than 2.31, which the update needs"
        )
    if look.missing_tools:
        reasons.append(f"it lacks {', '.join(look.missing_tools)}")
    return reasons


@dataclass(frozen=True)
class Records:
    """What dot's init records need before it accepts the client."""

    mode: str = "update"
    blocked: str = ""


def judge_records(look: Look) -> Records:
    """Decide between a normal update, `--adopt`, `--reinit`, and leaving the host alone.

    dot refuses every command when ~/.dotfiles is not the client that it
    initialized. Only the case that dot itself documents a way out of is
    handled: the client was replaced, and it is one that dot would accept if it
    had no record of the old one.
    """
    home = look.home
    if look.gate == "ok":
        return Records()
    if look.gate == "refused":
        return Records(blocked="dot refuses its ~/.dotfiles; run `dot init --status` there")
    if look.gate != "replaced":
        return Records(blocked="dot does not work there; run `dot init --status` there")
    kind, phase, git_dir, _, live = look.init[:5]
    if kind not in ("transaction", "completed"):
        return Records(blocked="dot reports a replaced ~/.dotfiles, but has no init record")
    if git_dir != f"{home}/.dotfiles":
        return Records(blocked=f"dot's init record names another client: {git_dir}")
    if live == "missing":
        return Records(blocked="~/.dotfiles is missing")
    if look.legacy != "ok":
        return Records(blocked=f"dot would not accept ~/.dotfiles: it {look.legacy}")
    if kind == "transaction":
        if phase not in ("checkout", "converging", "complete"):
            return Records(blocked=f"dot init stopped there early (phase {phase}); finish it there")
        return Records("reinit")
    if phase != "complete":
        return Records(blocked=f"dot's init record is not complete (phase {phase})")
    origin, branch, live_origin, live_branch = look.adopt
    if "-" in (origin, branch):
        return Records(blocked="dot's init record has no origin or branch")
    if live_origin != origin or live_branch != branch:
        return Records(
            blocked=f"~/.dotfiles is {live_origin} on {live_branch}, "
            f"but dot was initialized with {origin} on {branch}"
        )
    # A transaction beside the record shows only once the record is gone, and
    # dot's adoption cannot get past it.
    state, transaction_phase, transaction_dir = look.transaction[:3]
    if state == "other":
        return Records(blocked="dot's init transaction there is not readable")
    if state == "record" and (
        transaction_dir != f"{home}/.dotfiles"
        or transaction_phase not in ("checkout", "converging", "complete")
    ):
        return Records(blocked="an unfinished dot init is there; finish it there")
    return Records("adopt")


def bare(tag: str) -> str:
    """Return a tag without what stands before its version, like `tool-v`."""
    return re.sub(r"^(?:[A-Za-z]+[-_])*v?(?=\d)", "", tag)


def shows(details: str, tag: str) -> bool:
    """Return whether shdeps' version text means this release."""
    wanted = bare(tag)
    for word in re.split(r"[\s,()\[\]]+", details):
        word = word.removeprefix("v")
        if word == wanted or word.startswith(f"{wanted}+"):
            return True
    return False


def newer(details: str, tag: str) -> bool:
    """Return whether an installed version is newer than a release.

    Somebody can have installed it by hand. shdeps keeps such a program, so
    sending the older release would change nothing, now and every time after.
    """
    own_tag = r"\d{8}-\d{6}-[0-9a-f]+"
    words = [word.removeprefix("v") for word in re.split(r"[\s,()\[\]]+", details)]
    if re.fullmatch(own_tag, tag):
        return any(re.fullmatch(own_tag, word) and word[:15] > tag[:15] for word in words)
    release = bare(tag)
    if not re.fullmatch(r"\d+(?:\.\d+)+", release):
        return False
    # Only the first version: others can be those of libraries.
    for word in words:
        if re.fullmatch(r"\d+(?:\.\d+)+", word):
            return _parts(word) > _parts(release)
    return False


def _parts(version: str) -> list[int]:
    parts = [int(part) for part in version.split(".")]
    while parts and parts[-1] == 0:
        parts.pop()
    return parts


# After this many runs without an effect a release is not sent again.
TRIES = 2


def standing(details: str, tag: str, noted: Noted | None, shown: str = "") -> str:
    """Compare an installed program with a release: `current`, `behind` or `held`.

    Version texts do not always resemble the name of the release, so what an
    earlier run noted counts too. `held` is a release that was sent twice and
    did not take, for example because it does not start there. `shown` is what a
    program shows whose version the dotfiles name; then a newer one is not
    current either.
    """
    if shows(details, shown or tag) or (not shown and newer(details, tag)):
        return "current"
    if noted and noted.tag == tag and noted.after == (details or "-"):
        if noted.before != noted.after:
            return "current"
        if noted.failures >= TRIES:
            return "held"
    return "behind"


@dataclass(frozen=True)
class Wanted:
    """A program for which a release may have to be sent."""

    name: str
    repo: str
    installed: str
    missing: bool = False
    # A release only if it has one for this system, else a checkout.
    either: bool = False


@dataclass
class Needs:
    """What a host's configuration needs from GitHub."""

    releases: list[Wanted] = field(default_factory=list)
    checkouts: list[str] = field(default_factory=list)
    pinned: list[str] = field(default_factory=list)


def needs(look: Look, declared: Declared, short_name: str) -> Needs:
    """Return which releases and checkouts matter for this host.

    What the host has decides first. Programs that it lacks, or that the new
    configuration brings, are added when their filters let the host have them.
    """
    found = Needs()
    for name, lines in sorted(declared.deps.items(), key=lambda item: item[0].lower()):
        row = look.deps.get(name)
        if row and row.status == "skipped":
            continue
        fitting = [dep for dep in lines if dep.applies("linux", look.user, short_name)]
        if row:
            # A program can be declared once for each package manager. The host
            # knows which line is for it; the method of a bare `github` is what
            # shdeps made of it.
            fitting = [
                dep
                for dep in lines
                if row.method == dep.method or row.method.startswith(f"{dep.method}:")
            ] or fitting
        if not fitting:
            continue
        dep = fitting[-1]
        missing = row is None or row.status != "installed"
        installed = row.details if row else ""
        if name in declared.pinned:
            found.pinned.append(name)
        elif name in declared.hook_repos and dep.method == "custom":
            # shdeps installs such a program only while its hook says that it is
            # missing, and never replaces a working one. A release for an
            # installed one would be sent for nothing and then reported missing.
            # Only a program that comes to its hook from another method is
            # installed again in any case.
            if missing or (row and row.method != "custom"):
                found.releases.append(Wanted(name, declared.hook_repos[name], installed, missing))
        elif dep.method == "github:release":
            found.releases.append(Wanted(name, name, installed, missing))
        elif dep.method == "github:repo":
            found.checkouts.append(name)
        elif dep.method == "github":
            if missing:
                found.releases.append(Wanted(name, name, installed, missing, either=True))
            elif row and row.method == "github:repo":
                found.checkouts.append(name)
            else:
                found.releases.append(Wanted(name, name, installed))
    return found


def expected_failures(look: Look, sent: set[str]) -> tuple[list[str], list[str]]:
    """Split the last update's failures into those to wait for and real ones.

    A package or a program that was not sent cannot be installed without the
    internet, and no update changes that. Anything else is a real failure, also
    shdeps itself, which is no program of its own list.
    """
    waiting, real, named = [], [], set()
    for failure in look.failures:
        text = f"{failure.item}: {failure.detail}" if failure.detail else failure.item
        named.add(failure.item)
        if failure.stage == "tools" and failure.item in look.deps and failure.item not in sent:
            waiting.append(text)
        else:
            real.append(f"{failure.stage}: {text}")
    for stage, count in look.more_failures.items():
        # dot does not say which. If as many programs are missing there, it is those.
        missing = [
            name
            for name, row in look.deps.items()
            if row.status not in ("installed", "skipped") and name not in named and name not in sent
        ]
        if stage == "tools" and count <= len(missing):
            waiting += [f"{name}: is missing" for name in missing]
        else:
            real.append(f"{stage}: {count} more, which dot does not name")
    return waiting, real


def stale_hooks(look: Look, shipped: dict[str, str], known: set[tuple[str, str]]) -> list[str]:
    """Return why leftover merge hooks stand in the way, or an empty list.

    dot runs no merge hook at all while two of them have one name. `shipped`
    maps names to the paths of the new base commit, and `known` holds the paths
    and contents that the base repository once had, which are safe to move.
    """
    reasons, seen = [], {}
    for hook in look.hooks:
        if not re.fullmatch(r"[a-z][a-z0-9-]*", hook.identity):
            reasons.append(f"the merge hook ~/{hook.path} has a name that dot rejects")
        elif hook.identity in seen:
            reasons.append(f"the merge hooks ~/{seen[hook.identity]} and ~/{hook.path} collide")
        else:
            seen[hook.identity] = hook.path
        path = shipped.get(hook.identity)
        if path and path != hook.path and (hook.path, hook.blob) not in known:
            reasons.append(f"the merge hook ~/{hook.path} collides with the new ~/{path}")
    return reasons
