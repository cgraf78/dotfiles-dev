"""What the new configuration asks for: shdeps' config and hooks at given commits."""

from __future__ import annotations

import re
import subprocess
from dataclasses import dataclass, field
from pathlib import Path

from .git import git
from .run import CommandError

# A hook that installs a release calls this helper of shdeps with the
# dependency, its command and the repository.
HOOK_RELEASE = re.compile(
    r"shdeps_github_release_install\s+([A-Za-z0-9./_-]+)\s+\S+\s+([A-Za-z0-9-]+/[A-Za-z0-9._-]+)"
)
SHA256 = re.compile(r"[0-9a-f]{64}")


@dataclass(frozen=True)
class Dependency:
    """A line of a shdeps config."""

    name: str
    method: str
    filters: str = ""

    def applies(self, system: str, user: str, host: str) -> bool:
        """Return whether the filters let this host have the dependency.

        Only for programs that the host has never heard of, since for all others
        it says so itself. A filter that this does not know counts as a match:
        sending too much does no harm.
        """
        for group in self.filters.split(";"):
            key, equals, names = group.partition("=")
            if equals and key in ("hosts", "users"):
                if (host if key == "hosts" else user) not in names.split(","):
                    return False
                continue
            wanted = [word[3:] for word in group.split(",") if word.startswith("os:")]
            if f"!{system}" in wanted:
                return False
            only = [word for word in wanted if not word.startswith("!")]
            if only and system not in only:
                return False
        return True


@dataclass(frozen=True)
class Pinned:
    """A build that a hook installs by its exact checksum."""

    name: str
    repo: str
    tag: str
    asset: str
    sha256: str
    shown: str


@dataclass
class Declared:
    """Everything that the active repositories declare."""

    # A name can have several lines, each with filters for other hosts.
    deps: dict[str, list[Dependency]] = field(default_factory=dict)
    hook_repos: dict[str, str] = field(default_factory=dict)
    pinned: dict[str, Pinned] = field(default_factory=dict)

    def add(self, directory: Path, commit: str, machine: str) -> None:
        """Take in one repository at one commit."""
        # Overlays keep what belongs into the home folder below home/.
        for prefix in ("", "home/"):
            root = f"{prefix}.config/shdeps/"
            names = git(directory, "ls-tree", "-r", "--name-only", commit, "--", root).splitlines()
            for name in names:
                if name.endswith(".conf") and "/" not in name[len(root) :]:
                    self._add_config(git(directory, "show", f"{commit}:{name}"))
                elif name.endswith(".sh"):
                    for dep, repo in HOOK_RELEASE.findall(
                        git(directory, "show", f"{commit}:{name}")
                    ):
                        self.hook_repos[dep] = repo
                elif name.endswith("/tmux-build.lock"):
                    self._pin(tmux_lock(git(directory, "show", f"{commit}:{name}"), machine))
                elif name.endswith("/herdr-build.lock"):
                    self._pin(herdr_lock(git(directory, "show", f"{commit}:{name}"), machine))
                elif name.endswith("/neovim-build.lock"):
                    self._pin(neovim_lock(git(directory, "show", f"{commit}:{name}"), machine))

    def _pin(self, pinned: Pinned | None) -> None:
        if pinned:
            self.pinned[pinned.name] = pinned

    def _add_config(self, text: str) -> None:
        for line in text.splitlines():
            words = line.split("#", 1)[0].split()
            if len(words) >= 2:
                filters = words[4] if len(words) > 4 else ""
                self.deps.setdefault(words[0], []).append(Dependency(words[0], words[1], filters))


def herdr_lock(text: str, machine: str) -> Pinned | None:
    """Read the lock of Herdr, whose release has the bare program for each system."""
    label = f"linux-{machine}"
    found = _build_lock(text, label, "Herdr")
    return found and Pinned("herdr", *found[:2], f"herdr-{label}", found[2], found[1])


def neovim_lock(text: str, machine: str) -> Pinned | None:
    """Read the lock of Neovim, whose own releases it names."""
    label = "linux-arm64" if machine == "aarch64" else f"linux-{machine}"
    found = _build_lock(text, label, "Neovim")
    return found and Pinned("neovim/neovim", *found[:2], f"nvim-{label}.tar.gz", found[2], found[1])


def _build_lock(text: str, label: str, program: str) -> tuple[str, str, str] | None:
    """Read `<version> <repo> <tag>` and then `<label> <sha256>` lines.

    Return repository, tag and checksum, or None without a build for this system.
    """
    rows = [line.split() for line in text.splitlines() if line.strip()]
    builds = [row[1:] for row in rows[1:] if row[0] == label]
    if (
        not rows
        or len(rows[0]) != 3
        or len(builds) > 1
        or not all(len(build) == 1 and SHA256.fullmatch(build[0]) for build in builds)
    ):
        raise CommandError(f"the {program} build lock of the dotfiles is not readable")
    _, repo, tag = rows[0]
    return (repo, tag, builds[0][0]) if builds else None


def tmux_lock(text: str, machine: str) -> Pinned | None:
    """Read shell assignments the way the hook does: by letting Bash expand them."""
    label = {"x86_64": "X86_64", "aarch64": "ARM64"}.get(machine)
    if label is None:
        return None
    script = (
        'set -eu; eval "$1"; printf "%s\\n" "$TMUX_BUILD_VERSION" "$TMUX_BUILD_RELEASE" '
        f'"${{TMUX_BUILD_REPORTED_VERSION:-$TMUX_BUILD_VERSION}}" "${{TMUX_BUILD_LINUX_{label}:-}}"'
    )
    try:
        done = subprocess.run(
            ["bash", "-c", script, "lock", text],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            env={},
            timeout=20,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise CommandError(f"cannot read the tmux build lock: {error}") from error
    fields = done.stdout.decode("utf-8", "replace").splitlines()
    if done.returncode != 0 or len(fields) != 4 or not SHA256.fullmatch(fields[3] or "0" * 64):
        raise CommandError("the tmux build lock of the dotfiles is not readable")
    if not fields[3]:
        return None
    version, release, reported, checksum = fields
    asset = f"tmux-{version}-linux-{machine if machine == 'x86_64' else 'arm64'}.tar.gz"
    return Pinned("tmux", "cgraf78/tmux-builds", release, asset, checksum, reported)
