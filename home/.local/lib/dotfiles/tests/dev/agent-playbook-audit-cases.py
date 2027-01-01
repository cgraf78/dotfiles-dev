"""Exercise the audit CLI using only synthetic telemetry and isolated Git repositories."""

from __future__ import annotations

import contextlib
import json
import os
import runpy
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from unittest import mock

AUDIT = Path(sys.argv.pop(1)).resolve()
NOW = datetime.now(timezone.utc).replace(microsecond=0)  # noqa: UP017
WORKTREE = "git-worktree-default"
LIFECYCLE = "git-github-pr-lifecycle"
CLEANUP = "dev-git-tools-cleanup"
ROUTES = {
    WORKTREE: "git/worktrees.md",
    LIFECYCLE: "git/github-pr-lifecycle.md",
    CLEANUP: "git-tools/cleanup.md",
}
PRIVATE = "SYNTHETIC_PRIVATE_TELEMETRY_MARKER"


def stamp(instant: datetime) -> str:
    """Use the public telemetry schema's UTC timestamp format."""
    return instant.isoformat(timespec="microseconds").replace("+00:00", "Z")


def book(rule_id: str, version: str) -> str:
    """Construct distinct, complete versions of a small test playbook."""
    return (
        f"# {rule_id}\n\n<!-- agent-rule-id: {rule_id} -->\n"
        "<!-- agent-rule-trigger: A synthetic development task -->\n\n"
        f"## {version}\n\nRead the entire fixture before acting. {version}\n"
        "Verify the result at its normal entry point.\n"
    )


class Trace:
    """Build one runtime session's documented event and hook record shapes."""

    def __init__(
        self, fixture: AuditFixture, name: str, agent: str = "claude", age: int = 1
    ) -> None:
        self.fixture = fixture
        self.agent = agent
        self.session = f"{PRIVATE}-{name}"
        self.instant = NOW - timedelta(days=age)
        self.records: list[dict[str, Any]] = []

    def record(self, kind: str, event: str, **fields: Any) -> dict[str, Any]:
        self.instant += timedelta(seconds=1)
        result = {
            "schema": "agentguard.telemetry.v1",
            "kind": kind,
            "agent": self.agent,
            "session_key": self.session,
            "session_id": self.session,
            "ts": stamp(self.instant),
            "event": event,
            "cwd": str(self.fixture.home),
            "host": "fixture-host",
            "hook": "agent-hook-telemetry",
            "outcome": "ok",
            "exit_status": 0,
            "duration_ms": 2,
            **fields,
        }
        self.records.append(result)
        return result

    def event(self, name: str, child: str | None = None, **payload: Any) -> dict[str, Any]:
        """Mirror the runtime payload inside a passive telemetry record."""
        body = {"session_id": self.session, "hook_event_name": name, **payload}
        if child is not None:
            body["agent_id"] = child
        fields = {key: payload[key] for key in ("tool_name", "tool_use_id") if key in payload}
        return self.record("event", name, payload=body, **fields)

    def start(self) -> None:
        self.event("SessionStart", source="startup")

    def read(
        self,
        rule_id: str,
        *,
        version: str = "current",
        child: str | None = None,
        preview: bool = False,
        trimmed: bool = False,
    ) -> None:
        """Record a Bash playbook read, including host or recorder truncation."""
        source = self.fixture.source(rule_id)
        text = book(rule_id, version)
        response = {"stdout": text.rstrip("\n"), "stderr": ""}
        if preview:
            response["persistedOutputPath"] = f"/tmp/{PRIVATE}/preview.txt"
        if trimmed:
            response["stdout"] = text[: text.index("Verify the result")]
        record = self.event(
            "PostToolUse",
            child,
            tool_name="Bash",
            tool_use_id=f"read-{len(self.records)}",
            tool_input={"command": f"cat '{source}'"},
            tool_response=response,
        )
        if trimmed:
            record["payload_trimmed"] = [{"path": ["tool_response", "stdout"], "chars": len(text)}]

    def excerpt(self, rule_id: str, first: int, last: int, *, version: str = "current") -> None:
        """Read a selected line range through a fresh tool result."""
        self.read(rule_id, version=version)
        payload = self.records[-1]["payload"]
        payload["tool_input"]["command"] = (
            f"sed -n '{first},{last}p' '{self.fixture.source(rule_id)}'"
        )
        payload["tool_response"]["stdout"] = "\n".join(
            book(rule_id, version).splitlines()[first - 1 : last]
        )

    def action(self, command: str, child: str | None = None) -> None:
        """Record a passive action attempt and its accompanying guard record."""
        call_id = f"action-{len(self.records)}"
        self.event(
            "PreToolUse",
            child,
            tool_name="Bash",
            tool_use_id=call_id,
            tool_input={"command": command},
        )
        self.record(
            "hook",
            "PreToolUse",
            hook="agent-hook-pre-bash",
            tool_name="Bash",
            tool_use_id=call_id,
            command=command,
        )

    def compact(
        self,
        rule_id: str | None = None,
        *,
        path_only: bool = False,
        counter_only: bool = False,
        postcompact_first: bool = False,
    ) -> None:
        """Exercise both observed orderings of Claude's restoration and PostCompact markers."""
        self.event("PreCompact", trigger="auto")
        self.event("SessionStart", source="compact")
        if postcompact_first:
            self.event("PostCompact", trigger="auto")
        if rule_id is not None:
            route = ROUTES[rule_id]
            name = f"~/.config/agent-rules/playbooks.d/{route}"
            if path_only:
                context = (
                    "You had opened these playbooks as well. Their text is not repeated here, "
                    "so open each one again, whole, before the next action that it covers:\n"
                    f"- {name}"
                )
                counter = f"playbook-path.{rule_id}"
            else:
                context = (
                    "A compaction removed these playbooks, which you had opened, from your "
                    "context. Each text below is complete and current, so do not open it again."
                    f"\n\n=== {name} ===\n{book(rule_id, 'current').rstrip()}"
                )
                counter = f"playbook.{rule_id}"
            self.record(
                "hook",
                "SessionStart",
                hook="agent-hook-playbooks",
                context="" if counter_only else context,
                counters={counter: 1, "playbooks.given": 1, "playbooks.context.main": 1},
            )
        if not postcompact_first:
            self.event("PostCompact", trigger="auto")


class AuditFixture:
    """Own all application, repository, and tool state used by one test suite."""

    def __init__(self, root: Path) -> None:
        self.home = root / "home"
        self.home.mkdir()
        self.state = root / "state"
        self.state.mkdir()
        self.playbooks = self.home / ".config/agent-rules/playbooks.d"
        self.base = self.home / ".dotfiles"
        self.overlay = self.home / ".dotfiles-dev"
        self.records = root / "records.jsonl"
        self.tools = root / "bin"
        self.tools.mkdir()
        self.env = os.environ.copy()
        self.env.update(
            HOME=str(self.home),
            XDG_CONFIG_HOME=str(self.home / ".config"),
            XDG_STATE_HOME=str(self.state),
            XDG_DATA_HOME=str(root / "data"),
            XDG_CACHE_HOME=str(root / "cache"),
            XDG_RUNTIME_DIR=str(root / "runtime"),
            GIT_CONFIG_GLOBAL=os.devnull,
            GIT_CONFIG_NOSYSTEM="1",
            GIT_TERMINAL_PROMPT="0",
            PATH=f"{self.tools}{os.pathsep}{self.env['PATH']}",
            FIXTURE_RECORDS=str(self.records),
        )
        self.base.mkdir()
        self.overlay.mkdir()
        # Dot's base checkout keeps its repository separate from its home
        # worktree, unlike the ordinary overlay repo.
        self.git(self.base, "init", "--quiet", "--bare")
        self.git(self.overlay, "init", "--quiet")
        for rule_id in (WORKTREE, LIFECYCLE):
            self.write(self.source(rule_id), book(rule_id, "old"))
        self.commit(self.home, NOW - timedelta(days=20))
        for rule_id in (WORKTREE, LIFECYCLE):
            self.write(self.source(rule_id), book(rule_id, "current"))
        self.commit(self.home, NOW - timedelta(days=5))
        overlay_source = self.overlay / "home/.config/agent-rules/playbooks.d" / ROUTES[CLEANUP]
        self.write(overlay_source, book(CLEANUP, "current"))
        self.commit(self.overlay, NOW - timedelta(days=20))
        self.source(CLEANUP).parent.mkdir(parents=True, exist_ok=True)
        self.source(CLEANUP).symlink_to(overlay_source)
        rules = self.playbooks.parent / "rules.d"
        self.write(rules / "base.md", "# Rules\n\n<!-- agent-rules-sync-playbook-index -->\n")
        self.manifest_text = "\n".join(
            [
                "version\tagent-rules-sync-manifest-v1",
                f"rule-root\t{rules}",
                f"playbook-root\t{self.playbooks}",
                f"rule\t{rules / 'base.md'}",
                *(
                    f"playbook\t{route}\t{self.source(rule_id)}"
                    for rule_id, route in ROUTES.items()
                ),
                f"target-file\t{self.home / 'AGENTS.md'}",
                "",
            ]
        )
        self.manifest = self.state / "dot/agent-rules-sync-manifest-v1.tsv"
        self.write(self.manifest, self.manifest_text)
        self.manifest.chmod(0o600)
        self.install_stubs()

    @staticmethod
    def write(target: Path, content: str) -> None:
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content, encoding="utf-8")

    def source(self, rule_id: str) -> Path:
        return self.playbooks / ROUTES[rule_id]

    def git(self, repo: Path, *args: str, date: datetime | None = None) -> None:
        command = ["git", "-C", str(repo)]
        if repo == self.home and (self.base / "HEAD").exists():
            command.extend([f"--git-dir={self.base}", f"--work-tree={self.home}"])
        env = self.env.copy()
        if date is not None:
            env.update(GIT_AUTHOR_DATE=stamp(date), GIT_COMMITTER_DATE=stamp(date))
        subprocess.run([*command, *args], env=env, check=True, capture_output=True)

    def commit(self, repo: Path, date: datetime) -> None:
        if repo == self.home:
            self.git(repo, "add", "--", ".config/agent-rules/playbooks.d")
        else:
            self.git(repo, "add", "--", "home")
        self.git(
            repo,
            "-c",
            "user.name=Fixture",
            "-c",
            "user.email=fixture@example.invalid",
            "commit",
            "--quiet",
            "-m",
            "Synthetic playbook version",
            date=date,
        )

    def install_stubs(self) -> None:
        """Use AgentGuard's public JSON response shapes without invoking real hooks."""
        self.write(
            self.tools / "agentguard-telemetry",
            "#!/usr/bin/env python3\n"
            "import json, os, signal, subprocess, sys\n"
            "from pathlib import Path\n"
            "assert sys.argv[1:] == ['show', 'all', '--json']\n"
            "if os.environ.get('FIXTURE_TELEMETRY_FAILURE'):\n"
            f"    sys.stderr.write('{PRIVATE}')\n"
            "    raise SystemExit(1)\n"
            "if os.environ.get('FIXTURE_BLOCKING_READY'):\n"
            "    ignore = bool(os.environ.get('FIXTURE_IGNORE_TERM'))\n"
            "    child_code = 'import signal; '\n"
            "    if ignore:\n"
            "        child_code += 'signal.signal(signal.SIGTERM, signal.SIG_IGN); '\n"
            "    child_code += 'print(\"ready\", flush=True); signal.pause()'\n"
            "    child = subprocess.Popen([sys.executable, '-c', child_code],\n"
            "                             stdout=subprocess.PIPE)\n"
            "    assert child.stdout.readline() == b'ready\\n'\n"
            "    def terminate(*_):\n"
            "        # Only reap: the audit must signal our shared group to stop the child.\n"
            "        child.wait()\n"
            "        raise SystemExit(0)\n"
            "    signal.signal(signal.SIGTERM, signal.SIG_IGN if ignore else terminate)\n"
            "    ready = Path(os.environ['FIXTURE_BLOCKING_READY'])\n"
            "    pending = ready.with_suffix('.tmp')\n"
            "    pending.write_text(json.dumps({'producer': os.getpid(), 'child': child.pid,\n"
            "                                   'group': os.getpgrp()}))\n"
            "    pending.replace(ready)\n"
            "    while True:\n"
            "        signal.pause()\n"
            "sys.stdout.write(Path(os.environ['FIXTURE_RECORDS']).read_text())\n",
        )
        self.write(
            self.tools / "agentguard-classify-command",
            "#!/usr/bin/env python3\n"
            "import json, os, shlex, sys\n"
            "def classify(text):\n"
            "    # Fixture commands use one simple fragment per physical line.\n"
            "    commands = []\n"
            "    for fragment in text.splitlines():\n"
            "        if fragment.strip():\n"
            "            word = shlex.split(fragment)[0]\n"
            "            commands.append({'fragment': fragment, 'command': word,\n"
            "                             'basename': os.path.basename(word)})\n"
            "    return {'commands': commands}\n"
            "assert sys.argv[1:] in (['--json'], ['--json-lines'], [])\n"
            "if '--json-lines' in sys.argv:\n"
            "    for index, line in enumerate(sys.stdin):\n"
            "        line = line.rstrip('\\n')\n"
            "        identity = line\n"
            "        if '\\t' in line or (index == 0 and\n"
            "                            os.environ.get('FIXTURE_CLASSIFIER_MISMATCH')):\n"
            "            identity = 'mismatched input'\n"
            "        print(json.dumps({'input': identity, **classify(line)}))\n"
            "else:\n"
            "    print(json.dumps(classify(sys.stdin.read().rstrip('\\n'))))\n",
        )
        for executable in self.tools.iterdir():
            executable.chmod(0o700)

    def install_launcher(self) -> Path:
        """Return a folder whose `python3` runs the interpreter as a child and relays SIGTERM."""
        folder = self.tools.with_name("launcher")
        launcher = folder / "python3"
        self.write(
            launcher,
            f"#!{sys.executable}\n"
            "import signal, subprocess, sys\n"
            "child = subprocess.Popen([sys.executable, *sys.argv[1:]])\n"
            "signal.signal(signal.SIGTERM, lambda number, _: child.send_signal(number))\n"
            "status = child.wait()\n"
            "raise SystemExit(status if status >= 0 else 128 - status)\n",
        )
        launcher.chmod(0o700)
        return folder

    def run(
        self, *traces: Trace, args: tuple[str, ...] = ("--json",), env: dict[str, str] | None = None
    ) -> subprocess.CompletedProcess[str]:
        records = [record for trace in traces for record in trace.records]
        # The provider's session output need not be globally chronological.
        self.records.write_text(
            "".join(json.dumps(record) + "\n" for record in records), encoding="utf-8"
        )
        return subprocess.run(
            [str(AUDIT), *args],
            cwd=self.home,
            env={**self.env, **(env or {})},
            text=True,
            capture_output=True,
            timeout=30,
            check=False,
        )


class AuditCases(unittest.TestCase):
    """Assert observable evidence categories and aggregate-only output."""

    @classmethod
    def setUpClass(cls) -> None:
        temporary = tempfile.TemporaryDirectory(prefix="agent-playbook-audit-")
        cls.addClassCleanup(temporary.cleanup)
        cls.fixture = AuditFixture(Path(temporary.name).resolve())

    def trace(self, name: str, *, agent: str = "claude", age: int = 1) -> Trace:
        return Trace(self.fixture, name, agent, age)

    def audit(self, *traces: Trace, args: tuple[str, ...] = ("--json",)) -> dict[str, Any]:
        result = self.fixture.run(*traces, args=args)
        self.assertNotIn(PRIVATE, result.stdout + result.stderr)
        self.assertNotIn("Read the entire fixture before acting", result.stdout + result.stderr)
        self.assertNotIn(str(self.fixture.home), result.stdout + result.stderr)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def expect(
        self, result: dict[str, Any], action: str, counts: dict[str, int], agent: str = "claude"
    ) -> None:
        self.assertEqual(result["observations"].get(agent, {}).get(action, {}), counts)

    @staticmethod
    def exists(pid: int) -> bool:
        """Probe PID presence portably, including a child that has not been reaped."""
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return False
        return True

    def ready(self, process: subprocess.Popen[str], marker: Path) -> dict[str, int]:
        """Wait on the producer's atomic readiness marker, checking for early failure.

        `python3` may be a launcher that runs the interpreter as its child. Then the launcher
        leads the group, not the producer, so only membership in one separate group counts.
        """
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            self.assertIsNone(process.poll(), "audit exited before telemetry producer was ready")
            if marker.is_file():
                ownership = json.loads(marker.read_text())
                group = ownership["group"]
                self.assertEqual(os.getpgid(ownership["producer"]), group)
                self.assertEqual(os.getpgid(ownership["child"]), group)
                # The audit signals this group, so nothing else may be in it.
                self.assertNotIn(group, (os.getpgrp(), os.getpgid(process.pid)))
                return ownership
            time.sleep(0.02)
        self.fail("telemetry producer did not publish readiness within the deadline")

    def assert_gone(self, ownership: dict[str, int]) -> None:
        """Require the producer, its child, and the group leader to be gone, zombies included."""
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if not any(self.exists(pid) for pid in ownership.values()):
                return
            time.sleep(0.02)
        self.fail("owned telemetry process or child remained after cancellation")

    def clean_blocking(self, process: subprocess.Popen[str], marker: Path) -> None:
        """Recover on test failure using only this invocation's recorded processes."""
        if process.poll() is None:
            process.terminate()
            with contextlib.suppress(subprocess.TimeoutExpired):
                process.communicate(timeout=5)
        # End the producer before the audit: a kill reaches only the launcher `python3` may be,
        # and the audit behind it ends by itself once its producer is gone. Never signal the
        # group here, because a failed test may mean that it is the runner's own.
        if marker.is_file():
            ownership = json.loads(marker.read_text())
            for pid in (ownership["producer"], ownership["child"]):
                with contextlib.suppress(ProcessLookupError):
                    if os.getpgid(pid) == ownership["group"]:
                        os.kill(pid, signal.SIGKILL)
        if process.poll() is None:
            try:
                process.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.communicate(timeout=5)

    def start_blocking(
        self, label: str, *, ignore_term: bool = False, launcher: bool = False
    ) -> tuple[subprocess.Popen[str], dict[str, int]]:
        """Start one independent invocation, with cleanup installed before waiting for readiness."""
        marker = self.fixture.home / f"{label}-ready.json"
        env = {**self.fixture.env, "FIXTURE_BLOCKING_READY": str(marker)}
        if ignore_term:
            env["FIXTURE_IGNORE_TERM"] = "1"
        if launcher:
            env["PATH"] = f"{self.fixture.install_launcher()}{os.pathsep}{env['PATH']}"
        process = subprocess.Popen(
            [str(AUDIT), "--json"],
            cwd=self.fixture.home,
            env=env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        self.addCleanup(self.clean_blocking, process, marker)
        return process, self.ready(process, marker)

    def cancel_blocking(
        self, process: subprocess.Popen[str], owned: dict[str, int], signum: int
    ) -> None:
        """Signal only the audit CLI and check its resulting group cleanup and exit status."""
        process.send_signal(signum)
        stdout, stderr = process.communicate(timeout=10)
        self.assertEqual(process.returncode, 128 + signum, stderr)
        self.assertEqual(stdout, "", "cancelled invocation published a partial report")
        self.assertNotIn(PRIVATE, stderr)
        self.assert_gone(owned)

    def test_historical_playbook_and_distinct_history(self) -> None:
        older = self.trace("historical", age=10)
        older.start()
        older.read(WORKTREE, version="old")
        older.action("git worktree add /tmp/fixture-history main")
        current = self.trace("current")
        current.start()
        current.read(WORKTREE)
        current.action("git worktree add /tmp/fixture-current main")
        result = self.audit(older, current)
        self.expect(result, "worktree", {"full": 2})
        self.assertEqual(result["days"], 30)
        self.assertEqual(result["history"][WORKTREE], 2)
        self.assertEqual(result["history"][LIFECYCLE], 2)
        self.assertEqual(result["history"][CLEANUP], 1)

    def test_future_version_not_available_at_read_time(self) -> None:
        trace = self.trace("future-version", age=10)
        trace.start()
        trace.read(WORKTREE)
        trace.action("git worktree add /tmp/fixture-copy main")
        self.expect(self.audit(trace), "worktree", {"uncertain": 1})

    def test_action_before_any_known_version_is_uncertain(self) -> None:
        trace = self.trace("earlier-than-history", age=25)
        trace.start()
        trace.action("git worktree add /tmp/fixture-copy main")
        self.expect(self.audit(trace), "worktree", {"uncertain": 1})

    def test_preview_is_partial_and_telemetry_trim_is_uncertain(self) -> None:
        preview = self.trace("preview")
        preview.start()
        preview.read(WORKTREE, preview=True)
        preview.action("git worktree add /tmp/fixture-preview main")
        trimmed = self.trace("trimmed")
        trimmed.start()
        trimmed.read(WORKTREE, trimmed=True)
        trimmed.action("git worktree add /tmp/fixture-trimmed main")
        result = self.audit(preview, trimmed)
        self.expect(result, "worktree", {"partial": 1, "uncertain": 1})
        self.assertEqual(result["coverage"]["telemetry_trimmed_reads"], 1)
        self.assertEqual(result["coverage"]["host_preview_reads"], 1)

    def test_complete_delivery_across_multiple_reads(self) -> None:
        trace = self.trace("multiread")
        trace.start()
        trace.excerpt(WORKTREE, 7, 999)
        trace.excerpt(WORKTREE, 1, 6)
        trace.action("git worktree add /tmp/fixture-copy main")
        self.expect(self.audit(trace), "worktree", {"full": 1})

    def test_excerpt_gap_does_not_count_as_complete(self) -> None:
        trace = self.trace("gap")
        trace.start()
        trace.excerpt(WORKTREE, 1, 4)
        trace.excerpt(WORKTREE, 7, 999)
        trace.action("git worktree add /tmp/fixture-copy main")
        self.expect(self.audit(trace), "worktree", {"partial": 1})

    def test_repeated_excerpt_does_not_fill_an_ambiguous_gap(self) -> None:
        audit = runpy.run_path(str(AUDIT))
        context = audit["Context"]()
        versions = {WORKTREE: {"prefix repeat middle repeat suffix": 0.0}}
        for part in ("prefix", "middle repeat suffix", "repeat"):
            context.observe(WORKTREE, audit["text_evidence"](WORKTREE, part, versions, 1.0))
        self.assertEqual(context.seen[WORKTREE], "partial")
        context.observe(WORKTREE, audit["text_evidence"](WORKTREE, "repeat middle", versions, 1.0))
        self.assertEqual(context.seen[WORKTREE], "full")

    def test_excerpts_from_different_versions_do_not_combine(self) -> None:
        trace = self.trace("different-versions")
        trace.start()
        trace.excerpt(WORKTREE, 1, 6, version="old")
        trace.excerpt(WORKTREE, 7, 999)
        trace.action("git worktree add /tmp/fixture-copy main")
        self.expect(self.audit(trace), "worktree", {"partial": 1})

    def test_excerpts_before_compaction_do_not_combine_afterwards(self) -> None:
        trace = self.trace("compacted-excerpts")
        trace.start()
        trace.excerpt(WORKTREE, 1, 6)
        trace.compact()
        trace.excerpt(WORKTREE, 7, 999)
        trace.action("git worktree add /tmp/fixture-copy main")
        self.expect(self.audit(trace), "worktree", {"partial": 1})

    def test_compaction_with_no_full_restore(self) -> None:
        missing = self.trace("not-restored")
        missing.start()
        missing.read(LIFECYCLE)
        missing.compact()
        missing.action("git push origin feature")
        path_only = self.trace("path-only")
        path_only.start()
        path_only.read(LIFECYCLE)
        path_only.compact(LIFECYCLE, path_only=True)
        path_only.action("git push origin feature")
        self.expect(self.audit(missing, path_only), "push", {"before_compaction": 2})

    def test_compaction_restored_full_text_survives_postcompact(self) -> None:
        trace = self.trace("restored")
        trace.start()
        trace.read(LIFECYCLE)
        trace.compact(LIFECYCLE)
        trace.action("gh pr create --draft --title Fixture")
        self.expect(self.audit(trace), "pr_create", {"full": 1})

    def test_postcompact_before_restoration_is_same_context(self) -> None:
        trace = self.trace("postcompact-first")
        trace.start()
        trace.read(LIFECYCLE)
        trace.compact(LIFECYCLE, postcompact_first=True)
        trace.action("gh pr create --draft --title Fixture")
        self.expect(self.audit(trace), "pr_create", {"full": 1})

    def test_aborted_precompact_is_uncertain(self) -> None:
        trace = self.trace("aborted-compact")
        trace.start()
        trace.read(LIFECYCLE)
        trace.event("PreCompact", trigger="auto")
        trace.action("git push origin feature")
        self.expect(self.audit(trace), "push", {"uncertain": 1})

    def test_precompact_preserves_context_until_completion(self) -> None:
        trace = self.trace("pending-compact")
        trace.start()
        trace.read(LIFECYCLE)
        trace.event("PreCompact", trigger="auto")
        trace.action("git push origin feature")
        trace.action("git push origin second")
        trace.event("SessionStart", source="compact")
        trace.action("git push origin third")
        trace.event("PostCompact", trigger="auto")
        trace.action("git push origin fourth")
        self.expect(self.audit(trace), "push", {"full": 1, "before_compaction": 1})

    def test_restoration_counter_without_context_is_uncertain(self) -> None:
        trace = self.trace("counter-only")
        trace.start()
        trace.read(LIFECYCLE)
        trace.compact(LIFECYCLE, counter_only=True)
        trace.action("gh pr create --draft --title Fixture")
        self.expect(self.audit(trace), "pr_create", {"uncertain": 1})

    def test_named_host_preview_with_clipped_marker_is_uncertain(self) -> None:
        trace = self.trace("clipped-marker")
        trace.start()
        trace.read(WORKTREE, preview=True)
        trace.records[-1]["payload"]["tool_response"]["stdout"] = "# Clipped preview"
        trace.action("git worktree add /tmp/fixture-copy main")
        result = self.audit(trace)
        self.expect(result, "worktree", {"uncertain": 1})
        self.assertEqual(result["coverage"]["host_preview_reads"], 1)

    def test_named_recorder_trim_with_clipped_marker_is_uncertain(self) -> None:
        trace = self.trace("trimmed-marker")
        trace.start()
        trace.read(WORKTREE, trimmed=True)
        trace.records[-1]["payload"]["tool_response"]["stdout"] = "# Clipped telemetry"
        trace.action("git worktree add /tmp/fixture-copy main")
        result = self.audit(trace)
        self.expect(result, "worktree", {"uncertain": 1})
        self.assertEqual(result["coverage"]["telemetry_trimmed_reads"], 1)

    def test_full_identified_text_in_backup_is_delivery_evidence(self) -> None:
        trace = self.trace("backup-file")
        trace.start()
        trace.read(WORKTREE)
        trace.records[-1]["payload"]["tool_input"]["command"] = (
            f"cat '{self.fixture.source(WORKTREE)}.bak'"
        )
        trace.action("git worktree add /tmp/fixture-copy main")
        self.expect(self.audit(trace), "worktree", {"full": 1})

    def test_partial_text_from_similarly_named_backup_is_not_route_evidence(self) -> None:
        trace = self.trace("partial-backup")
        trace.start()
        trace.read(WORKTREE, trimmed=True)
        trace.records[-1]["payload"]["tool_input"]["command"] = (
            f"cat '{self.fixture.source(WORKTREE)}.bak'"
        )
        trace.action("git worktree add /tmp/fixture-copy main")
        self.expect(self.audit(trace), "worktree", {"none_observed": 1})

    def test_relative_read_with_full_text_before_recorder_clip(self) -> None:
        trace = self.trace("relative-full-then-clip")
        trace.start()
        trace.read(WORKTREE)
        trace.records[-1]["payload"]["tool_input"]["command"] = "cd /tmp/git && cat worktrees.md"
        trace.records[-1]["payload_trimmed"] = [{"path": ["tool_response"], "chars": 20000}]
        trace.action("git worktree add /tmp/fixture-copy main")
        self.expect(self.audit(trace), "worktree", {"full": 1})

    def test_unrelated_truncation_notice_does_not_hide_complete_indirect_read(self) -> None:
        trace = self.trace("full-with-other-truncation")
        trace.start()
        trace.read(WORKTREE)
        record = trace.records[-1]
        record["payload"]["tool_input"]["command"] = "cd /tmp/git && cat worktrees.md"
        record["payload"]["tool_response"]["stdout"] += "\n123 tokens truncated"
        trace.action("git worktree add /tmp/fixture-copy main")
        self.expect(self.audit(trace), "worktree", {"full": 1})

    def test_muse_json_terminal_envelope_is_unwrapped(self) -> None:
        trace = self.trace("muse-envelope", agent="muse")
        trace.start()
        trace.read(WORKTREE)
        payload = trace.records[-1]["payload"]
        payload["tool_response"] = json.dumps(
            {
                "command": payload["tool_input"]["command"],
                "description": "Read fixture playbook",
                "output": book(WORKTREE, "current"),
                "exit_code": 0,
                "terminal_status": "completed",
            }
        )
        trace.action("git worktree add /tmp/fixture-copy main")
        self.expect(self.audit(trace), "worktree", {"full": 1}, agent="muse")

    def test_muse_native_numbered_file_read_is_complete(self) -> None:
        trace = self.trace("muse-numbered-read", agent="muse")
        trace.start()
        trace.read(WORKTREE)
        record = trace.records[-1]
        record["tool_name"] = "read_file"
        record["payload"]["tool_response"] = "\n".join(
            f"{number}| {line}"
            for number, line in enumerate(book(WORKTREE, "current").splitlines(), 1)
        )
        trace.action("git worktree add /tmp/fixture-copy main")
        self.expect(self.audit(trace), "worktree", {"full": 1}, agent="muse")

    def test_native_tool_result_and_tool_output_aliases(self) -> None:
        traces = []
        for field in ("tool_result", "tool_output"):
            trace = self.trace(field)
            trace.start()
            trace.read(WORKTREE)
            payload = trace.records[-1]["payload"]
            payload[field] = payload.pop("tool_response")
            trace.action("git worktree add /tmp/fixture-copy main")
            traces.append(trace)
        self.expect(self.audit(*traces), "worktree", {"full": 2})

    def test_parent_read_is_not_child_read(self) -> None:
        trace = self.trace("child")
        trace.start()
        trace.read(WORKTREE)
        trace.event("SubagentStart", child="fixture-child", agent_type="general-purpose")
        trace.action("git worktree add /tmp/fixture-child main", child="fixture-child")
        trace.event("SubagentStart", child="fixture-child-2", agent_type="general-purpose")
        trace.read(WORKTREE, child="fixture-child-2")
        trace.action("git worktree add /tmp/fixture-child-2 main", child="fixture-child-2")
        self.expect(self.audit(trace), "worktree", {"parent_only": 1, "full": 1})

    def test_launcher_key_difference_does_not_change_native_context(self) -> None:
        trace = self.trace("nested-launcher", agent="codex")
        trace.start()
        trace.read(WORKTREE)
        trace.action("git worktree add /tmp/fixture-copy main")
        for record in trace.records:
            record["launcher_key"] = "outer-launcher"
        self.expect(self.audit(trace), "worktree", {"full": 1}, agent="codex")

    def test_differing_state_key_remains_uncertain(self) -> None:
        trace = self.trace("distinct-state", agent="muse")
        trace.start()
        trace.read(WORKTREE)
        trace.action("git worktree add /tmp/fixture-copy main")
        for record in trace.records:
            record["state_key"] = "unresolved-state"
        self.expect(self.audit(trace), "worktree", {"uncertain": 1}, agent="muse")

    def test_distinct_nested_parent_calls_are_separate_uncertain_contexts(self) -> None:
        trace = self.trace("nested-parent-calls")
        trace.start()
        trace.read(WORKTREE)
        for parent in ("parent-call-1", "parent-call-2"):
            trace.action("git worktree add /tmp/fixture-copy main")
            trace.records[-2]["payload"]["parent_tool_use_id"] = parent
        self.expect(self.audit(trace), "worktree", {"uncertain": 2})

    def test_pi_script_parent_calls_keep_main_context(self) -> None:
        trace = self.trace("pi-script", agent="pi")
        trace.start()
        trace.read(WORKTREE)
        trace.records[-1]["payload"]["parent_tool_use_id"] = "read-script"
        trace.action("git worktree add /tmp/fixture-copy main")
        trace.records[-2]["payload"]["parent_tool_use_id"] = "worktree-script"
        self.expect(self.audit(trace), "worktree", {"full": 1}, agent="pi")

    def test_missing_start_is_uncertain(self) -> None:
        trace = self.trace("missing-start")
        trace.action("git push origin feature")
        self.expect(self.audit(trace), "push", {"uncertain": 1})

    def test_no_observed_read_with_known_start(self) -> None:
        trace = self.trace("known-start")
        trace.start()
        trace.action("git push origin feature")
        self.expect(self.audit(trace), "push", {"none_observed": 1})

    def test_missing_history_is_uncertain(self) -> None:
        base = self.fixture.base
        saved = base.with_name(".dotfiles-saved")
        base.rename(saved)
        try:
            trace = self.trace("missing-history")
            trace.start()
            trace.read(WORKTREE)
            trace.action("git worktree add /tmp/fixture-copy main")
            self.expect(self.audit(trace), "worktree", {"uncertain": 1})
        finally:
            saved.rename(base)

    def test_non_mutating_lookalikes_are_not_actions(self) -> None:
        trace = self.trace("lookalikes")
        trace.start()
        for command in (
            "git worktree list",
            "git worktree add --help",
            "git push --dry-run origin feature",
            "git --version push",
            "git --exec-path pr-land",
            "gh pr create --help",
            "git pr-land --dry-run 123",
            'printf %s "git push origin feature"',
            'printf %s "gh pr create"',
        ):
            trace.action(command)
        self.assertEqual(self.audit(trace)["observations"], {})

    def test_explicit_launcher_recovers_actions_and_exposes_unmatched_candidates(self) -> None:
        trace = self.trace("launcher-action")
        trace.start()
        trace.read(LIFECYCLE)
        trace.read(CLEANUP)
        for command in (
            "fixture-launcher --option value -- git push origin feature",
            "fixture-launcher -- gh pr create --draft",
            "fixture-launcher-alt -- git pr-land 123",
            "fixture-launcher -- git push --dry-run origin feature",
        ):
            trace.action(command)
        default = self.audit(trace)
        self.assertEqual(default["observations"], {})
        self.assertEqual(default["coverage"]["unrecognized_action_candidates"], 4)
        result = self.fixture.run(
            trace,
            args=("--json", "--launcher", "fixture-launcher", "--launcher", "fixture-launcher-alt"),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        for action in ("push", "pr_create", "land"):
            self.expect(report, action, {"full": 1})
        self.assertEqual(report["coverage"]["unrecognized_action_candidates"], 1)
        self.assertEqual(report["covered_playbooks"], sorted(ROUTES.values()))

    def test_configured_launcher_does_not_infer_nested_commands(self) -> None:
        trace = self.trace("launcher-exclusions")
        trace.start()
        for command in (
            "fixture-launcher --help -- git push origin feature",
            "fixture-launcher git push origin feature",
            "fixture-launcher -- echo 'git push origin feature'",
        ):
            trace.action(command)
        result = self.fixture.run(trace, args=("--json", "--launcher", "fixture-launcher"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["observations"], {})

    def test_multiline_command_uses_individual_classifier_input(self) -> None:
        trace = self.trace("multiline")
        trace.start()
        trace.read(LIFECYCLE)
        trace.action("printf %s fixture\ngit -C /tmp/fixture push origin feature")
        result = self.audit(trace)
        self.expect(result, "push", {"full": 1})
        self.assertEqual(result["coverage"].get("classifier_errors", 0), 0)

    def test_mismatched_batch_identity_recovers_each_action(self) -> None:
        trace = self.trace("batch-mismatch")
        trace.start()
        trace.read(LIFECYCLE)
        trace.read(WORKTREE)
        trace.action("git -C /tmp/fixture push origin feature")
        trace.action("git worktree add /tmp/fixture-copy main")
        result = self.fixture.run(trace, env={"FIXTURE_CLASSIFIER_MISMATCH": "1"})
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.expect(report, "push", {"full": 1})
        self.expect(report, "worktree", {"full": 1})
        self.assertEqual(report["coverage"]["classifier_batch_fallbacks"], 1)
        self.assertEqual(report["coverage"].get("classifier_errors", 0), 0)

    def test_tab_in_batch_does_not_hide_other_actions(self) -> None:
        trace = self.trace("tab-action")
        trace.start()
        trace.read(LIFECYCLE)
        trace.read(WORKTREE)
        trace.action("git\tpush origin feature")
        trace.action("git worktree add /tmp/fixture-copy main")
        report = self.audit(trace)
        self.expect(report, "push", {"full": 1})
        self.expect(report, "worktree", {"full": 1})
        self.assertEqual(report["coverage"]["classifier_batch_fallbacks"], 1)

    def test_tagged_child_other_tool_counts_as_observed_child_activity(self) -> None:
        trace = self.trace("tagged-child")
        trace.start()
        trace.read(WORKTREE)
        trace.event("SubagentStart", child="fixture-child")
        trace.event(
            "PreToolUse", child="fixture-child", tool_name="Bash", tool_input={"command": "ls"}
        )
        trace.action("git worktree add /tmp/fixture-copy main")
        report = self.audit(trace)
        self.expect(report, "worktree", {"full": 1})
        self.assertEqual(report["coverage"].get("sessions_with_untagged_subagent_activity", 0), 0)

    def test_land_requires_both_playbooks(self) -> None:
        one = self.trace("lifecycle-only")
        one.start()
        one.read(LIFECYCLE)
        one.action("git pr-land 123")
        other = self.trace("cleanup-only")
        other.start()
        other.read(CLEANUP)
        other.action("git pr-land 124")
        both = self.trace("both")
        both.start()
        both.read(LIFECYCLE)
        both.read(CLEANUP)
        both.action("git pr-land 125")
        self.expect(self.audit(one, other, both), "land", {"partial": 2, "full": 1})

    def test_stack_landing_recognizes_both_call_forms(self) -> None:
        traces = []
        for command in ("git pr-land-stack 123", "git-pr-land-stack 124"):
            trace = self.trace(command)
            trace.start()
            trace.read(LIFECYCLE)
            trace.read(CLEANUP)
            trace.action(command)
            traces.append(trace)
        self.expect(self.audit(*traces), "land", {"full": 2})

    def test_first_action_per_context_and_tool_id_dedup(self) -> None:
        trace = self.trace("first-action")
        trace.start()
        trace.action("git push origin first")
        trace.read(LIFECYCLE)
        trace.action("git push origin second")
        trace.compact(LIFECYCLE)
        trace.action("git push origin third")
        self.expect(self.audit(trace), "push", {"none_observed": 1, "full": 1})

    def test_duplicate_passive_action_after_compaction_keeps_first_observation(self) -> None:
        trace = self.trace("duplicate-event")
        trace.start()
        trace.action("git push origin first")
        first_call = trace.records[-2]["tool_use_id"]
        trace.compact()
        trace.event(
            "PreToolUse",
            tool_name="Bash",
            tool_use_id=first_call,
            tool_input={"command": "git push origin first"},
        )
        trace.read(LIFECYCLE)
        trace.action("git push origin second")
        self.expect(self.audit(trace), "push", {"none_observed": 1, "full": 1})

    def test_window_and_runtime_filter(self) -> None:
        old = self.trace("old", age=8)
        old.start()
        old.action("git worktree add /tmp/fixture-old main")
        claude = self.trace("claude")
        claude.start()
        claude.read(WORKTREE)
        claude.action("git -C /tmp/fixture worktree add /tmp/fixture-claude main")
        codex = self.trace("codex", agent="codex")
        codex.start()
        codex.action("git worktree add /tmp/fixture-codex main")
        result = self.audit(old, claude, codex, args=("--json", "--days", "2", "--agent", "claude"))
        self.assertEqual(result["days"], 2)
        self.assertEqual(result["observations"], {"claude": {"worktree": {"full": 1}}})

    def test_unknown_runtime_is_binned_without_leaking_label(self) -> None:
        trace = self.trace("other-runtime", agent=PRIVATE)
        trace.start()
        trace.read(WORKTREE)
        trace.action("git worktree add /tmp/fixture-copy main")
        result = self.audit(trace, args=("--json", "--agent", "other"))
        self.assertEqual(result["observations"], {"other": {"worktree": {"full": 1}}})

    def test_empty_telemetry_and_provider_error_do_not_leak(self) -> None:
        self.assertEqual(self.audit()["observations"], {})
        result = self.fixture.run(env={"FIXTURE_TELEMETRY_FAILURE": "1"})
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(PRIVATE, result.stdout + result.stderr)

    def test_human_output_contains_only_aggregated_evidence(self) -> None:
        trace = self.trace("human-output")
        trace.start()
        trace.read(WORKTREE)
        trace.action("git worktree add /tmp/fixture-copy main")
        result = self.fixture.run(trace, args=())
        self.assertEqual(result.returncode, 0, result.stderr)
        output = result.stdout + result.stderr
        self.assertIn("full=1", output)
        self.assertNotIn(PRIVATE, output)
        self.assertNotIn(str(self.fixture.home), output)
        self.assertNotIn("Read the entire fixture before acting", output)

    def test_sigterm_reaps_only_the_cancelled_invocations_processes(self) -> None:
        first, first_owned = self.start_blocking("first")
        second, second_owned = self.start_blocking("second")
        self.assertNotEqual(first_owned["producer"], second_owned["producer"])
        self.cancel_blocking(first, first_owned, signal.SIGTERM)
        self.assertIsNone(second.poll(), "cancellation also stopped the other audit")
        self.assertTrue(all(self.exists(pid) for pid in second_owned.values()))
        self.cancel_blocking(second, second_owned, signal.SIGTERM)

    def test_sigint_reaps_telemetry_processes(self) -> None:
        process, owned = self.start_blocking("interrupt")
        self.cancel_blocking(process, owned, signal.SIGINT)

    def test_sigterm_escalates_when_producer_and_child_ignore_term(self) -> None:
        process, owned = self.start_blocking("forced", ignore_term=True)
        self.cancel_blocking(process, owned, signal.SIGTERM)

    def test_cancellation_when_python_runs_behind_a_launcher(self) -> None:
        process, owned = self.start_blocking("launcher", ignore_term=True, launcher=True)
        self.assertNotEqual(owned["group"], owned["producer"], "no launcher in between")
        self.cancel_blocking(process, owned, signal.SIGTERM)

    def test_zombie_only_group_permission_error_reaps_leader(self) -> None:
        stop_group = runpy.run_path(str(AUDIT))["stop_group"]
        process = mock.Mock(pid=123, returncode=None)
        with mock.patch.object(os, "killpg", side_effect=[None, PermissionError]) as kill:
            stop_group(process)
        self.assertEqual(kill.call_args_list, [mock.call(123, signal.SIGTERM), mock.call(123, 0)])
        process.wait.assert_has_calls([mock.call(timeout=2), mock.call()])

    def test_permission_error_escalates_if_leader_is_still_running(self) -> None:
        stop_group = runpy.run_path(str(AUDIT))["stop_group"]
        process = mock.Mock(pid=123, returncode=None)
        process.wait.side_effect = [subprocess.TimeoutExpired("synthetic", 2), 0]
        with mock.patch.object(os, "killpg", side_effect=[None, PermissionError, None]) as kill:
            stop_group(process)
        self.assertEqual(
            kill.call_args_list,
            [mock.call(123, signal.SIGTERM), mock.call(123, 0), mock.call(123, signal.SIGKILL)],
        )
        process.wait.assert_has_calls([mock.call(timeout=2), mock.call()])

    def test_invalid_record_is_counted_without_leaking_payload(self) -> None:
        trace = self.trace("invalid-schema")
        trace.records.append({"schema": "unrecognized", "payload": PRIVATE})
        result = self.audit(trace)
        self.assertEqual(result["observations"], {})
        self.assertEqual(result["coverage"]["invalid_records"], 1)

    def test_missing_manifest_fails_without_scan(self) -> None:
        manifest = self.fixture.manifest
        saved = manifest.with_suffix(".saved")
        manifest.rename(saved)
        try:
            result = self.fixture.run()
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn(PRIVATE, result.stdout + result.stderr)
        finally:
            saved.rename(manifest)

    def test_insecure_manifest_fails_without_scan(self) -> None:
        manifest = self.fixture.manifest
        manifest.chmod(0o644)
        try:
            result = self.fixture.run()
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
        finally:
            manifest.chmod(0o600)

    def test_symlink_manifest_fails_without_scan(self) -> None:
        manifest = self.fixture.manifest
        saved = manifest.with_suffix(".saved")
        manifest.rename(saved)
        manifest.symlink_to(saved)
        try:
            result = self.fixture.run()
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
        finally:
            manifest.unlink()
            saved.rename(manifest)

    def test_wrong_manifest_root_fails_without_scan(self) -> None:
        manifest = self.fixture.manifest
        original = self.fixture.manifest_text
        try:
            manifest.write_text(
                original.replace(
                    f"playbook-root\t{self.fixture.playbooks}",
                    f"playbook-root\t{self.fixture.home / 'wrong-root'}",
                )
            )
            result = self.fixture.run()
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
        finally:
            manifest.write_text(original)

    def test_malformed_manifest_record_fails_without_scan(self) -> None:
        manifest = self.fixture.manifest
        original = self.fixture.manifest_text
        try:
            for bad in (
                "playbook\tmissing-source.md\n",
                f"playbook\t{ROUTES[WORKTREE]}\t{self.fixture.source(WORKTREE)}\n",
            ):
                with self.subTest(record=bad.split("\t")[1]):
                    manifest.write_text(original + bad)
                    result = self.fixture.run()
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(result.stdout, "")
        finally:
            manifest.write_text(original)

    def test_relative_state_home_falls_back_to_home(self) -> None:
        fallback = self.fixture.home / ".local/state/dot/agent-rules-sync-manifest-v1.tsv"
        self.fixture.write(fallback, self.fixture.manifest_text)
        fallback.chmod(0o600)
        trace = self.trace("xdg-fallback")
        trace.start()
        trace.read(WORKTREE)
        trace.action("git worktree add /tmp/fixture-copy main")
        result = self.fixture.run(trace, env={"XDG_STATE_HOME": "relative"})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.expect(json.loads(result.stdout), "worktree", {"full": 1})


if __name__ == "__main__":
    unittest.main(verbosity=2)
