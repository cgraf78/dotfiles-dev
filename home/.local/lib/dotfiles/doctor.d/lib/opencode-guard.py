#!/usr/bin/env python3
"""Report what keeps OpenCode from running AgentGuard's plugin.

A project's configuration can switch a global plugin off without a word. A plugin
that fails to load gets a short notice in OpenCode's interface, which is easy to
miss and absent without the interface. A plugin that does not run cannot report
it, so this looks from outside.

Prints one finding per line, its fields separated by US (\\x1f):

    off     the configuration file, and the entry or policy in it that does this
    failed  the log file, and the reason OpenCode gave

`dot doctor` and other programs read this output, each with its own time limit.
It covers OpenCode 2, whose rules it repeats (2.6.7, 2026-12-23); OpenCode 1
keeps its sessions elsewhere.
"""

from __future__ import annotations

import contextlib
import functools
import json
import os
import re
import sqlite3
import time
from datetime import datetime
from pathlib import Path

PLUGIN_ID = "agentguard"
PLUGIN_FILE = "dotfiles-agentguard.js"
CONFIG_NAMES = ("opencode.json", "opencode.jsonc")
# For all users; the second is where macOS has it.
SYSTEM_CONFIGS = (Path("/etc/opencode"), Path("/Library/Application Support/opencode"))
# Projects that OpenCode has not been used in for longer are not worth a warning.
RECENT_DAYS = 90
LOG_LOADING = b'msg="loading plugin"'
LOG_FAILURES = (
    b'message="failed to load plugin"',
    b'message="disabled plugin after transform failure"',
)
# A JSON string and a comment, or a JSON string and a comma before a closing
# bracket. Two passes: one pattern for both takes exponential time on some files.
COMMENT = re.compile(r'("(?:[^"\\]|\\.)*")|//[^\n]*|/\*.*?\*/', re.S)
COMMA = re.compile(r'("(?:[^"\\]|\\.)*")|,(?=\s*[}\]])')


def base_dir(variable: str, default: str) -> Path:
    """Return OpenCode's folder below an XDG base directory."""
    return Path(os.environ.get(variable) or Path.home() / default) / "opencode"


# Used folders share most of their parents.
@functools.cache
def read_config(path: Path) -> dict:
    """Return a configuration file's object, or an empty one if it has none."""
    try:
        text = COMMENT.sub(lambda m: m[1] or " ", path.read_text(encoding="utf-8-sig"))
        value = json.loads(COMMA.sub(lambda m: m[1] or "", text))
    except (OSError, ValueError, RecursionError):
        # OpenCode itself reports a file that it cannot read.
        return {}
    return value if isinstance(value, dict) else {}


def entries(config: object, *keys: str) -> list:
    """Return the entries of the lists that these keys name, in this order."""
    if not isinstance(config, dict):
        return []
    lists = (config.get(key) for key in keys)
    return [entry for value in lists if isinstance(value, list) for entry in value]


def selects(selector: str) -> bool:
    """Tell whether a plugin entry names the guard, by OpenCode's own rule."""
    if selector in ("*", PLUGIN_ID):
        return True
    return selector.endswith(".*") and PLUGIN_ID.startswith(selector[:-1])


def off_by_entry(files: list[Path]) -> tuple[Path, str] | None:
    """Return the plugin entry that turns the guard off: the last to name it decides."""
    found = None
    for path in files:
        # `plugin` is the older name, which OpenCode 2 still reads, and first. Each
        # has its own form for an entry with options, which can only add a plugin.
        config = read_config(path)
        older = [
            {"package": entry[0]} if isinstance(entry, list) and entry else entry
            for entry in entries(config, "plugin")
            if not isinstance(entry, dict)
        ]
        for entry in older + entries(config, "plugins"):
            if entry == "-":
                # OpenCode gives up on all plugins, whatever follows.
                return path, 'plugin entry "-"'
            if isinstance(entry, str) and entry.startswith("-"):
                if selects(entry[1:]):
                    found = path, f'plugin entry "{entry}"'
                continue
            name = entry.get("package") if isinstance(entry, dict) else entry
            if isinstance(name, str) and selects(name):
                found = None
    return found


def off_by_policy(files: list[Path], plugin: Path) -> tuple[Path, str] | None:
    """Return the policy that denies the guard.

    The first file with a matching one decides, and in it the last match.
    """
    for path in files:
        config, last = read_config(path), None
        older = entries(config.get("experimental"), "policies")
        for policy in older + entries(config, "policies"):
            if not isinstance(policy, dict):
                continue
            action, resource = policy.get("action"), str(policy.get("resource", ""))
            if action == "integration.use" and resource.startswith("plugin:"):
                action, resource = "plugin.use", resource[len("plugin:") :]
            pattern = re.escape(resource).replace(r"\*", ".*").replace(r"\?", ".")
            if action == "plugin.use" and re.fullmatch(pattern, str(plugin), re.S):
                last = policy.get("effect"), resource
        if last:
            return (path, f'a policy for "{last[1]}"') if last[0] == "deny" else None
    return None


def used_folders(data: Path) -> set[Path]:
    """Return the folders of recent sessions."""
    since = (time.time() - RECENT_DAYS * 86400) * 1000
    query = "select distinct directory from session_v2 where time_updated > ?"
    found = set()
    for database in data.glob("opencode*.db"):
        # A database whose last user closed it has no `-wal` file. Only as
        # immutable can it be read then without creating files next to it.
        mode = "mode=ro" if Path(f"{database}-wal").exists() else "mode=ro&immutable=1"
        # An older OpenCode has no such table.
        with contextlib.suppress(sqlite3.Error):
            uri = f"{database.as_uri()}?{mode}"
            with contextlib.closing(sqlite3.connect(uri, uri=True, timeout=2)) as connection:
                found |= {row[0] for row in connection.execute(query, (since,))}
    return {Path(folder) for folder in found if folder and os.path.isabs(folder)}


def switched_off(config: Path, data: Path, plugin: Path) -> list[tuple[Path, str]]:
    """Return what turns the guard off in the used folders, or in any new one."""

    def named(folders: list[Path]) -> list[Path]:
        return [folder / name for folder in folders for name in CONFIG_NAMES]

    system = named(list(SYSTEM_CONFIGS))
    # One finding for each cause; a dict keeps their order.
    findings = {}
    for folder in [None, *sorted(used_folders(data))]:
        # OpenCode reads the folder and all its parents, the outermost first, and
        # only then their `.opencode` folders.
        above = [*reversed(folder.parents), folder] if folder else []
        above = [root for root in above if root != config]
        files = named([config]) + named(above) + named([root / ".opencode" for root in above])
        # Settings for all users have the last word; for policies that is the first.
        found = off_by_entry(files + system) or off_by_policy(system[::-1] + files, plugin)
        if found:
            findings[found] = None
    return list(findings)


def last_load(log: Path, plugin: Path) -> tuple[float, str] | None:
    """Return when the guard last failed to load and why, or None if it then loaded.

    Raises `LookupError` if the log does not mention it.
    """
    line = None
    failed = False
    setup = None
    name = re.compile(rb"%s|plugin\.id=%s\b" % (re.escape(os.fsencode(plugin)), PLUGIN_ID.encode()))
    with log.open("rb") as stream:
        for text in stream:
            failure = any(message in text for message in LOG_FAILURES)
            if (failure or LOG_LOADING in text) and name.search(text):
                # A reload reads the plugin again, but does not retry a failed setup.
                run = re.search(rb" run=(\S+)", text)
                if not failure and failed and setup and run and run[1] == setup:
                    continue
                setup = run[1] if failure and run and b"plugin.id=" in text else None
                line, failed = text.decode("utf-8", "replace"), failure
    if line is None:
        raise LookupError(log)
    if not failed:
        return None
    stamp = re.match(r"timestamp=(\S+)", line)
    cause = re.search(r'cause="?(.*)', line)
    when = datetime.fromisoformat(stamp[1].replace("Z", "+00:00")).timestamp() if stamp else 0
    return when, cause[1][:200] if cause else "no reason in the log"


def failed_load(plugin: Path, data: Path) -> tuple[Path, str] | None:
    """Return the log and reason if the installed plugin failed when last loaded."""
    logs = sorted((data / "log").glob("*.log"), key=lambda path: -path.stat().st_mtime)
    for log in logs[:2]:
        with contextlib.suppress(LookupError, OSError, ValueError):
            failure = last_load(log, plugin)
            # A failure of an earlier version says nothing about this one.
            if failure and failure[0] > plugin.stat().st_mtime:
                return log, failure[1]
            return None
    return None


def main() -> None:
    """Print the findings for this user's OpenCode."""
    configured = os.environ.get("OPENCODE_CONFIG_DIR")
    config = Path(configured) if configured else base_dir("XDG_CONFIG_HOME", ".config")
    data = base_dir("XDG_DATA_HOME", ".local/share")
    plugin = config / "plugins" / PLUGIN_FILE
    if not plugin.is_file():
        return
    findings = [("off", *found) for found in switched_off(config, data, plugin)]
    failure = failed_load(plugin, data)
    if failure:
        findings.append(("failed", *failure))
    for finding in findings:
        print(*(" ".join(str(field).split()) for field in finding), sep="\x1f")


if __name__ == "__main__":
    main()
