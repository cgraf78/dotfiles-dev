"""Run local commands."""

from __future__ import annotations

import subprocess
from collections.abc import Mapping, Sequence


class CommandError(Exception):
    """A command failed; the text says which one and how."""


def capture(
    argv: Sequence[str], env: Mapping[str, str] | None = None, timeout: float = 300
) -> bytes:
    """Return the output of a command, or raise with its last error line."""
    try:
        done = subprocess.run(
            argv, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout
        )
    except FileNotFoundError as error:
        raise CommandError(f"{argv[0]} is not installed") from error
    except subprocess.TimeoutExpired as error:
        raise CommandError(f"{argv[0]} took longer than {timeout:.0f} seconds") from error
    if done.returncode != 0:
        lines = done.stderr.decode("utf-8", "replace").strip().splitlines()
        raise CommandError(lines[-1] if lines else f"{argv[0]} failed ({done.returncode})")
    return done.stdout


def text(argv: Sequence[str], env: Mapping[str, str] | None = None, timeout: float = 300) -> str:
    """Return the output of a command as stripped text."""
    return capture(argv, env, timeout).decode("utf-8", "replace").strip()
