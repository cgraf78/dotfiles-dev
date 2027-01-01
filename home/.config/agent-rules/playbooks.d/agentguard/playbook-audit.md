# Agent Playbook Delivery Audit

<!-- agent-rule-id: dev-agent-playbook-audit -->
<!-- agent-rule-trigger: Auditing observed agent playbook reads, delivery or post-compaction rereads using AgentGuard telemetry -->

Use the on-demand `agent-playbook-audit` report to assess observed playbook
delivery in the available AgentGuard telemetry. Keep the audit read-only and
within the authorized account and telemetry scope. Report aggregate evidence;
do not copy raw telemetry, prompts, tool arguments, or session identifiers into
reports, issues, or public repositories.

```bash
agent-playbook-audit
agent-playbook-audit --days 7 --agent codex
agent-playbook-audit --days 30 --json
agent-playbook-audit --days 7 --launcher wrapper-name
```

The default window is the last 30 days. Use `--days N` to change it and
`--agent NAME` to focus on one runtime. `--json` emits aggregate data for
comparison or downstream analysis. Run this audit when requested, using
existing scheduled jobs, hook registration, and telemetry collection as-is.
The report scans retained records, including earlier context needed to
interpret the selected window. It counts the first observed attempt per
action type and context for explicit Git worktree creation, Git push, GitHub
PR creation and landing commands, starting again after compaction. Landing
requires both the GitHub lifecycle and merged-branch cleanup playbooks. The
report does not establish that an attempt
succeeded or classify actions hidden inside scripts or unrecognized aliases.
For an explicit launcher that directly runs a command after `--`, supply its
executable basename with `--launcher NAME` (repeatable). The report lists the
three covered playbooks; other playbooks are outside its measurement scope.

## Interpret the evidence

- **Full**: the records support a complete read or restoration of the playbook.
  Unambiguous excerpts covering one historical version in the same context
  epoch also establish a complete read.
- **Partial**: a known excerpt or host preview is observed, or evidence covers
  only some of the playbooks required for the action.
- **Parent-only**: a read is observed in the parent context, but delivery to
  the agent performing the action is unconfirmed.
- **Before compaction**: a read precedes compaction. Delivery of complete,
  current text afterward is unconfirmed.
- **No observed read**: no matching read appears in the available records.
- **Uncertain**: the records do not establish a reliable delivery verdict.

Distinguish output truncated by the host before an agent saw it from a
telemetry record truncated during capture after delivery. The latter can leave
the extent of the agent's read uncertain. Retention, gaps in recording, and
runtime-specific tool formats can also limit evidence. Historical sessions
may have used different playbook paths, versions, or triggers than the current
rules. The report matches text against known versions committed by the time
of the read. This establishes observed historical content, while the exact
deployed revision at that time remains unconfirmed. Unknown versions and
capture-trimmed records remain uncertain.

Compare counts with their denominators, time window, runtime coverage, and
uncertainty. Check `classifier_errors`, incomplete input, and unavailable
history before drawing conclusions about missing reads. Hand-check apparent
misses using the authorized local telemetry before changing policy. An
`unrecognized_action_candidates` count includes lexical command candidates that
the classifier did not identify as covered actions. These include benign
lookalikes and unsupported launchers; the count alone is not missed actions. An
observed full read establishes delivery evidence. Understanding
and compliance require separate evidence. A missing read record leaves delivery
and compliance undecided. For policy changes supported by the audit, follow the
separately routed `agent-rules/maintenance.md` playbook.
