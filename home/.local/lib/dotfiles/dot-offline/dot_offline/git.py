"""Git on this side: what is current, and bundles that bring a host there."""

from __future__ import annotations

import os
import re
import tempfile
from dataclasses import dataclass
from pathlib import Path

from .run import CommandError, text

GITHUB = re.compile(
    r"(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)"
    r"([A-Za-z0-9-]+/[A-Za-z0-9._-]+?)(?:\.git)?/?"
)


def github_name(url: str) -> str | None:
    """Return `owner/repo` for any spelling of a GitHub address."""
    match = GITHUB.fullmatch(url)
    return match.group(1) if match else None


def same_origin(one: str, other: str) -> bool:
    """Return whether two addresses name one repository."""
    return one == other or (github_name(one) or one) == (github_name(other) or other)


def git(directory: Path, *arguments: str, timeout: float = 300) -> str:
    """Run Git in a repository, given its Git directory or its checkout."""
    where = ["-C", str(directory)]
    if not (directory / ".git").exists():
        where = [f"--git-dir={directory}"]
    return text(["git", *where, *arguments], timeout=timeout)


def has(directory: Path, commit: str) -> bool:
    """Return whether a repository has a commit."""
    try:
        git(directory, "cat-file", "-e", f"{commit}^{{commit}}")
    except CommandError:
        return False
    return True


def contains(directory: Path, older: str, newer: str) -> bool:
    """Return whether `older` is part of the history of `newer`."""
    try:
        git(directory, "merge-base", "--is-ancestor", older, newer)
    except CommandError:
        return False
    return True


def bundle(directory: Path, branch: str, commit: str, have: str, target: Path) -> None:
    """Write a bundle with `branch` at `commit`, for a repository that has `have`.

    An empty `have` puts the whole history in. The bundle is made in a throwaway
    repository that borrows the objects, because its branch must have the plain
    name that a fetch asks for, and the user's own branch may be elsewhere.
    """
    objects = Path(git(directory, "rev-parse", "--absolute-git-dir")) / "objects"
    common = git(directory, "rev-parse", "--git-common-dir")
    if common not in (".git", "."):
        objects = (directory / common).resolve() / "objects"
    with tempfile.TemporaryDirectory(prefix="dot-offline.") as scratch:
        bare = Path(scratch) / "bundle.git"
        text(["git", "init", "--quiet", "--bare", str(bare)])
        (bare / "objects" / "info").mkdir(exist_ok=True)
        (bare / "objects" / "info" / "alternates").write_text(f"{objects}\n", encoding="utf-8")
        shallow = objects.parent / "shallow"
        if shallow.exists():
            (bare / "shallow").write_bytes(shallow.read_bytes())
        git(bare, "update-ref", f"refs/heads/{branch}", commit)
        git(bare, "symbolic-ref", "HEAD", f"refs/heads/{branch}")
        revisions = [f"refs/heads/{branch}", "HEAD"] + ([f"^{have}"] if have else [])
        git(bare, "bundle", "create", "--quiet", str(target), *revisions)


@dataclass(frozen=True)
class Remote:
    """The default branch of a repository on GitHub."""

    branch: str
    commit: str


class Mirrors:
    """Copies of GitHub repositories in the cache, fetched only when one is behind."""

    def __init__(self, root: Path) -> None:
        self.root = root

    @staticmethod
    def remote(name: str) -> Remote:
        """Ask GitHub where the default branch is."""
        answer = text(
            ["git", "ls-remote", "--symref", f"https://github.com/{name}", "HEAD"], timeout=60
        )
        branch = commit = ""
        for line in answer.splitlines():
            value, _, _ = line.partition("\t")
            if value.startswith("ref: refs/heads/"):
                branch = value[len("ref: refs/heads/") :]
            elif re.fullmatch(r"[0-9a-f]{40,64}", value):
                commit = value
        if not branch or not commit:
            raise CommandError(f"{name} has no default branch")
        return Remote(branch, commit)

    def get(self, name: str, remote: Remote) -> Path:
        """Return a full copy that has the remote's commit."""
        path = self.root / f"{name}.git"
        if not path.exists():
            path.parent.mkdir(parents=True, exist_ok=True)
            text(["git", "init", "--quiet", "--bare", str(path)])
        if not has(path, remote.commit):
            ref = f"refs/heads/{remote.branch}"
            git(
                path,
                "fetch",
                "--quiet",
                "--no-tags",
                f"https://github.com/{name}",
                f"+{ref}:{ref}",
                timeout=900,
            )
        # Copies that no run uses are removed after a while (see cli.py).
        os.utime(path)
        if not has(path, remote.commit):
            raise CommandError(f"{name} changed on GitHub just now; try again")
        return path
