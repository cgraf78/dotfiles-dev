# Development merge hooks

This overlay contributes merge hooks for development applications including
Cargo, Git, GitHub CLI, agent tools, Mise, Sapling, and VS Code. The standalone Dot
client discovers these hooks only when the selected overlay is eligible for
automatic extensions; isolated repository tests invoke their public interfaces
explicitly.

The `zz-codex-trust-prune` serial barrier prunes stale Codex project-trust
entries from `~/.codex/config.toml` after the `codex` hook has merged that
file; its `zz-` name and barrier scheduling keep it from racing that merge.

The `zz-git` serial barrier keeps the shared Git config loaded and creates
`~/.gitconfig` where none exists, so that `git config --global` does not write
into this checkout. It is a barrier because `github-transport` writes and
removes the same file. Details are in
`~/.config/dot/merge-hooks.d/git/README.md`.

A `~/.codex/config.toml` that is not valid TOML, such as a half-finished save, is
rebuilt from the managed settings and the last recorded user settings. Its text is
kept first in `config.toml.damaged.*` beside it, and a warning names that file.
Every other program's damaged config is left as it is, and its hook fails.

## Private agent folders

The `agent-privacy` hook closes coding agents' own folders to other accounts:
`~/.claude`, `~/.codex`, `~/.grok`, `~/.pi`, the `muse` and `opencode` data
folders, AgentGuard's telemetry, and `~/.claude.json`. Session transcripts there
hold whatever an agent saw, and most runtimes create them with the default umask.
Only the top folder's mode changes, which covers everything inside it. A linked
folder is left alone.

Another overlay adds paths, one per line, in
`~/.config/dot/merge-hooks.d/agent-privacy/paths.d/*.txt`. A line that starts
with `#` or a space is ignored, and `$HOME` is expanded. Only paths below the home
folder count; any other is reported and skipped.

## AgentGuard

AgentGuard's guards refuse a tool call when they cannot start, and the refusal
shows the line in `~/.config/agentguard/repair-hint`: run `dot update`. So that
an update itself never causes one, guards run from a complete copy of AgentGuard
that is switched atomically (`support/live-copy` in that repository). The Shdeps
hook `cgraf78/agentguard.sh` publishes a new copy right after each update of the
checkout. The `agentguard` merge hook publishes one when the copy is missing,
damaged, or stale for another reason, for example after a manual `git pull` in a
development clone, whose guards keep running the previous version until then.
Guards run what is committed there, not local edits. `dot doctor` compares the
two.

`dot doctor` also checks each installed runtime's registration against the
AgentGuard asset its merge hook installs. For native hook tables, the event,
matcher and hook settings must match the provider, including the guard
command. The provider's reconciliation logic also detects stale or duplicate
managed commands while preserving user-owned hooks. The OpenCode and Pi adapters
are compared byte for byte with their provider copies. Missing provider assets
or an unavailable TOML parser leave registration verification unchecked.
Independent shell, edit and MCP metadata probes exercise the installed guard
commands, with private state and telemetry disabled. These checks establish
configuration coverage and guard behavior. Runtime startup options and plugin
loading still determine whether the runtime invokes the registered hooks.

Guards use the copy whatever its version. To roll this integration back, roll
back AgentGuard first, or delete `.git/agentguard-live` in its checkout: without
these hooks nothing would refresh the copy. When AgentGuard goes back to a
version whose guards do not confirm an allowed call, every guarded call is
refused until that `dot update` has registered the older commands, and in open
sessions until they are restarted. For the same reason, look at old AgentGuard
commits in a linked worktree, not in the clone that is installed. To stop installing AgentGuard while
keeping this overlay, remove its hook commands from the runtimes first, because
they refuse every guarded call once the program is gone.

## GitHub transport

`github-transport/policy.d/default.replace/60-dev.conf` sets `transport=ssh`
as the default for the base `github-transport` hook. Only the `dev` profile
selects this overlay, so every account that develops keeps pushing over SSH
even when another overlay makes HTTPS the default with a lower-sorting
`default.replace/` file such as `50-<overlay>.conf`. Dot keeps only the
last-sorting file in that group, so keep this name above every other overlay's
default. User and host records still override it, for example to put one
development account on HTTPS. `github-transport-dev-test` pins the record and,
where the base hook is installed, the composed result.
