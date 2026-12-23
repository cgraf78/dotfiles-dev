# Development merge hooks

This overlay contributes merge hooks for development applications including
Cargo, Git, GitHub CLI, agent tools, Mise, Sapling, and VS Code. The standalone Dot
client discovers these hooks only when the selected overlay is eligible for
automatic extensions; isolated repository tests invoke their public interfaces
explicitly.

The `zz-codex-trust-prune` serial barrier prunes stale Codex project-trust
entries from `~/.codex/config.toml` after the `codex` hook has merged that
file; its `zz-` name and barrier scheduling keep it from racing that merge.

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
