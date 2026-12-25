"""The user's list of hosts, with an optional note for each."""

from __future__ import annotations

import os
import re
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

# What ssh gets as its destination. No leading dash, which ssh would read as an
# option, and nothing a remote or local shell could read as more than a word.
HOST = re.compile(r"[A-Za-z0-9_\[][A-Za-z0-9@._:%\[\]-]*")


class ListError(Exception):
    """The host list cannot be used as it is."""


@dataclass(frozen=True)
class Host:
    """A host as the user names it, and what they want to be reminded of."""

    name: str
    note: str = ""


def list_path(environ: dict[str, str]) -> Path:
    """Return where the list lives; only an absolute XDG path counts."""
    config = environ.get("XDG_CONFIG_HOME", "")
    base = Path(config) if config.startswith("/") else Path(environ["HOME"]) / ".config"
    return base / "dot-offline" / "hosts"


def valid(name: str) -> bool:
    """Return whether a host name is safe to give to ssh."""
    return bool(HOST.fullmatch(name))


def parse(text: str, source: str = "hosts") -> list[Host]:
    """Read `HOST [NOTE]` lines; empty lines and lines that start with # are skipped."""
    found: dict[str, Host] = {}
    for number, line in enumerate(text.splitlines(), 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        name, *rest = line.split(maxsplit=1)
        if not valid(name):
            raise ListError(f"{source}:{number}: not a host name: {name!r}")
        if name in found:
            raise ListError(f"{source}:{number}: {name} is listed twice")
        found[name] = Host(name, rest[0] if rest else "")
    return list(found.values())


def load(path: Path) -> list[Host]:
    """Read the list; a missing file is an empty list."""
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return []
    except (OSError, UnicodeDecodeError) as error:
        raise ListError(f"cannot read {path}: {error}") from error
    return parse(text, os.fspath(path))


def short(name: str) -> str:
    """Return a machine's plain name: no user, no domain. An address stays whole."""
    name = name.rsplit("@", 1)[-1].lower()
    return name if re.fullmatch(r"[0-9.]+|.*:.*", name) else name.split(".", 1)[0]


def reminder(host: Host, own_name: str, listed: list[Host], address: Callable[[str], str]) -> str:
    """Return the note for a host once it has said what it calls itself.

    A name that only DNS knows, or a plain address, tells nothing before that.
    One question too many does no harm, a missed note can.
    """
    if host.note:
        return host.note
    names = {short(host.name), own_name.lower()}
    return " ".join(
        entry.note
        for entry in listed
        if entry.note and names & {short(entry.name), short(address(entry.name).rsplit(":", 1)[0])}
    )


def select(names: list[str], listed: list[Host], address: Callable[[str], str]) -> list[Host]:
    """Return the hosts to update, in order and without repeats.

    A host named on the command line gets its note from the list even when the
    user calls it by another name of their ssh config. `address` tells what ssh
    connects to for a name.
    """
    if not names:
        return listed
    notes = {host.name: host for host in listed}
    chosen: dict[str, Host] = {}
    for name in names:
        host = notes.get(name)
        if host is None and any(entry.note for entry in listed):
            target = address(name)
            same = [entry.note for entry in listed if entry.note and address(entry.name) == target]
            host = Host(name, " ".join(same))
        chosen.setdefault(name, host or Host(name))
    return list(chosen.values())
