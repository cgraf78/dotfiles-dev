# Grok Config Merge Hook

This directory declares the `grok-config` merge-hook instance. The executable
hook at `~/.local/lib/dotfiles/merge-hooks.d/grok-config.sh` merges TOML layers
from `config.d/` into `~/.grok/config.toml`.

The fragment is local policy, not a Grok runtime adapter. It turns off the
Claude-compat cells that would otherwise duplicate first-class Grok hooks
and home rules after those native targets exist:

- `compat.claude.hooks` — `~/.claude/settings.json` AgentGuard. Plugin
  hooks are a separate source; `compat.claude.hooks = false` does not
  stop them.
- `compat.claude.rules` — `~/.claude/rules/` and project `.claude/rules/`
- `compat.claude.agents` — `~/.claude/CLAUDE.md` and project `.claude/CLAUDE*.md`

Grok defaults every Claude-compat cell to `true` when the section is absent.
The layer sets hooks/rules/agents. `skills`, `mcps`, and `sessions` stay unset
so those cells keep Grok's defaults, and any user-owned value stays in place.

The layer does not set `[plugins] disabled`. Plugin hooks still load when
`compat.claude.hooks` is false, but none of the currently loaded plugin
Stop hooks keep a Grok turn alive on every completion: hookify and
ralph-loop `decision:block` only when a rule or loop is active, and
security-guidance's Stop dispatcher reads Claude snake_case stdin so it
fails open on Grok. Superpowers SessionStart stdout is ignored.

`20-safety.toml` sets `[sandbox] profile = "workspace-agent-state"` and a
conservative `[permission] deny` list (`Bash(rm -rf *)` plus Read/Edit of SSH,
GnuPG, and common credential files). It does not set `ui.permission_mode`;
that key stays user-owned.

`sandbox.d/10-agentguard.toml` defines that profile in `~/.grok/sandbox.toml`:
the built-in `workspace` profile plus a read-write grant for
`~/.local/state/agentguard`. Grok hooks run inside the sandbox, and
`workspace` writes only CWD, `~/.grok`, and temp dirs, so a session started
outside `$HOME` could not write AgentGuard telemetry or hook state. Grok
treats grants as literal paths, so a `~/...` grant names a `~` directory under
the session's CWD, not home; the hook expands `~` and `$HOME` in
`read_only`/`read_write` to absolute paths. It also creates a missing
`read_write` directory 0700, since Grok would create it 0755; missing parents
get the normal umask. A profile a sandbox layer names is owned whole: it
replaces the live table rather than merging into it, so keys a user or an
older layer added cannot widen it. Other profiles are left alone. The grant
also lets the agent's own Bash write AgentGuard state (Landlock covers the
whole process); that matches sessions started in `$HOME`, and the layer
comment records the tradeoff.

Sandbox layers merge before config layers. A config `sandbox.profile` applies
only when it names a built-in profile or one `sandbox.toml` defines, because
Grok refuses to start under an undefined profile. Grok type-checks the whole
`[profiles]` map, and one malformed entry makes every custom profile
unresolvable, so "defines" means the whole map passes that check and the
profile's `extends` is a built-in. A sandbox layer that fails the same check
is never written. Otherwise the hook selects
built-in `workspace`, the profile this layer forced before, never Grok's
unsandboxed default or a current profile that is weaker or undefined. An
empty `sandbox.toml` (as Grok creates it) merges as an empty document. A
corrupt or symlinked one is preserved and fails the refresh.

`30-statusline.toml` enables `[ui.status_line]` as Grok's builtin row
(`cwd`, `model`, `context`, `session-name`). Nested merge keeps other `[ui]`
keys such as `permission_mode`.

Grok keeps the registered `gstack-*` skills. `gstack-register` rewrites those
bodies for Grok; this overlay does not disable them. The
`hive-memory-attach` skill from the `grok-skill` merge hook is unmanaged by
gstack-register and points Grok at `hm context` / `hm search` instead of native `[memory]`.

The merge is recursive and source-wins for keys the layer names. Other tables
in `~/.grok/config.toml` (`[ui]`, marketplace sources, auth-adjacent CLI state)
are preserved. Sibling files such as `~/.grok/hooks/*.json` are out of scope;
AgentGuard's Grok hooks fragment is a separate merge hook.

The hook applies `hooks` only when `~/.grok/hooks/agentguard.json` is a
regular file, and `rules`/`agents` only when `~/.grok/rules/agent-rules.md` is
a regular file. `skills` and `mcps` apply whenever the layer names them;
this overlay leaves both unset. If gating leaves `compat.claude` empty,
that object (and an empty parent `compat`) is deleted so other top-level
tables in the same layer still merge.
A filtered layer of `{}` is skipped.

A corrupt or symlinked `~/.grok/config.toml` is preserved and reported as a
failed refresh. The hook does not rebuild user UI or marketplace state from
the policy layer.
