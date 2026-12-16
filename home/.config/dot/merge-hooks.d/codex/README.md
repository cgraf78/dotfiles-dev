# Codex Merge Hook Instance

This directory declares the `codex` merge-hook instance and contains its
declarative source families.

The executable hook and its private implementation helpers live under
`~/.local/lib/dotfiles/merge-hooks.d/`.

## Integration ownership

The client-owned Codex helper resolves AgentGuard's native `codex/hooks.toml`
generation and shared
`_shared/reconcile-hooks.jq` through shdeps. It converts the live and provider
TOML documents to JSON, lets AgentGuard replace only its historical generation,
then renders the result through the existing stable TOML serializer. AgentGuard
therefore owns Codex hook enablement, lifecycle tables, matchers, commands,
identity environment, timeouts, and retirement knowledge. Exact compatibility
behavior and tests live under `share/agentguard/integrations/` there.

Dotfiles owns the generic TOML merge, trust-hash refresh, cache invalidation,
profile rendering, and local settings in `config.d/`. Keeping those roles apart
lets any AgentGuard consumer reuse the native integration without inheriting
this repository's models, UI, MCP servers, profiles, or project policy.

The provider fragment and reconciler participate in the same cache signature as
every other source. Reconciliation preserves Codex's mutable `hooks.state`
records and user hooks before trust hashes are refreshed. If either provider
asset cannot be resolved, the hook reports a failed refresh and preserves the
whole last-known-good `~/.codex/config.toml`; local policy is deferred until the
security base is available again.

When changing an agent-specific hook, edit AgentGuard. When changing how Codex
state is safely merged, cached, or trusted on this fleet, edit the helper under
`~/.local/lib/dotfiles/merge-hooks.d/lib/codex/`.

## Pull-request watching

The `pr_watch` MCP server runs the `git-pr-watch` installed by Git Tools.
Codex waits for one tool result in the active turn while the watcher queries
GitHub. Startup can continue when the server is unavailable. The
[pull-request watching playbook](../../../agent-rules/playbooks.d/git-tools/pr-watch.md)
describes the tool and shell fallback.
