"""What the user reads."""

from __future__ import annotations

import time

from .look import Job, Look
from .proposal import Proposal

# More than this per server hides the question below it.
JOBS = 12


def ago(seconds: int) -> str:
    """Return a duration in its largest unit."""
    for size, unit in ((86400, "day"), (3600, "hour"), (60, "minute")):
        if seconds >= size:
            count = seconds // size
            return f"{count} {unit}{'s' if count != 1 else ''}"
    return "less than a minute"


def megabytes(size: int) -> str:
    """Return a size for reading."""
    return f"{size / 1e6:.1f} MB"


def last_run(look: Look) -> tuple[str, list[str]]:
    """Return how the last run of this command on a host ended, and its problems."""
    result = dict(look.result)
    if "status" not in result:
        return "", []
    words = {"ok": "was complete", "stopped": "stopped before it changed anything"}
    how = words.get(result["status"], "had problems")
    when = ""
    if result.get("time", "").isdigit():
        when = time.strftime(" of %Y-%m-%d %H:%M", time.localtime(int(result["time"])))
    return f"The last update there{when} {how}.", problems(look)


def problems(look: Look) -> list[str]:
    """Return what the last run on a host found wrong."""
    return [value for key, value in look.result if key == "problem"]


def changes(proposal: Proposal) -> list[str]:
    """Return one line for everything that will change."""
    lines = []
    if proposal.mode == "adopt":
        lines.append("dot adopts ~/.dotfiles, which was replaced since dot init (record kept)")
    elif proposal.mode == "reinit":
        lines.append("dot's stale init transaction is moved aside (kept)")
    for path, _ in proposal.stale:
        lines.append(f"~/{path}, left over from an old version, is moved aside (kept)")
    for repo in proposal.repos:
        if repo.behind:
            lines.append(f"{repo.name} repository: {repo.old[:8]} -> {repo.source.latest[:8]}")
    if proposal.shdeps:
        lines.append(f"shdeps: -> {proposal.shdeps.release.tag}")
    for step in proposal.releases:
        lines.append(f"{step.name}: {step.installed or 'missing'} -> {step.files.release.tag}")
    for checkout in proposal.checkouts:
        if checkout.mirror and checkout.remote:
            old = checkout.have[:8] or "missing"
            lines.append(f"{checkout.name}: {old} -> {checkout.remote.commit[:8]}")
    for name in proposal.old_commands:
        lines.append(f"{name}: its commands still lead to the version before an update")
    for name, version in proposal.next_versions:
        lines.append(f"{name}: {version}, already installed, takes over")
    for failure in proposal.retry:
        # What is sent stands above already.
        if not any(failure.startswith(f"tools: {name}:") for name in proposal.sent):
            lines.append(f"tried again: {failure}")
    return lines


def jobs(look: Look) -> list[str]:
    """Return what runs in the user's sessions."""
    lines = []
    for server in look.servers:
        lines.append(f"{server.kind} server {server.pid}:")
        below = [job for job in look.jobs if job.server == server.pid]
        lines += [f"  {_job(job, look.user)}" for job in below[:JOBS]] or ["  nothing runs in it"]
        if len(below) > JOBS:
            lines.append(f"  and {len(below) - JOBS} more")
    return lines


def _job(job: Job, user: str) -> str:
    owner = "" if job.user == user else f" as {job.user}"
    return f"{job.command} (for {ago(job.seconds)}{owner}, process {job.pid})"


def printable(text: str) -> str:
    """Return text of a host without characters that could steer the terminal."""
    return "".join(char if char.isprintable() or char in "\n\t" else "?" for char in text)
