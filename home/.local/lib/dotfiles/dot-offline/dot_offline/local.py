"""The dotfiles on this machine, from which hosts are updated."""

from __future__ import annotations

import re
import subprocess
from pathlib import Path

from .git import git
from .proposal import Source
from .run import CommandError


class NotReady(Exception):
    """This machine cannot update others as it is."""


def fetch() -> None:
    """Get the newest commits; the user's own checkouts stay where they are."""
    try:
        done = subprocess.run(["dot", "fetch"], stdin=subprocess.DEVNULL, timeout=900)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise NotReady(f"dot fetch: {error}") from error
    if done.returncode != 0:
        raise NotReady("dot fetch failed; this machine needs access to GitHub")


def sources(home: Path) -> dict[str, Source]:
    """Return the base repository and the overlays that are installed here."""
    found = {}
    for path in [home / ".dotfiles", *sorted(home.glob(".dotfiles-*"))]:
        name = path.name.removeprefix(".dotfiles").removeprefix("-") or "base"
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", name) or not path.is_dir():
            continue
        try:
            url = git(path, "config", "--get", "remote.origin.url")
            latest = git(path, "rev-parse", "--verify", "refs/remotes/origin/main^{commit}")
        except CommandError:
            continue
        found[name] = Source(name, path, url, latest)
    if "base" not in found:
        raise NotReady("the dotfiles are not installed here")
    return found
