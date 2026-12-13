# mise Config

This directory pins tool versions used by the dotfiles toolchain.

## Files

- `config.toml` declares global tool versions and plugins.
- `mise.lock` pins resolved versions and release assets for reproducible
  installs across supported platforms.

`dot update` runs `mise install --locked` through the merge hook in
`~/.local/lib/dotfiles/merge-hooks.d/mise.sh`. After a successful install the
hook runs `mise prune` so superseded versions do not accumulate, ignoring
configs under `~/.dot-backup` and `~/.dotfiles-backup` so backed-up copies of
this config cannot pin old versions. CI revalidates the lock after
bootstrap, exercises representative locked installs, and checks that required
tools are available.

## Policy

Use mise for portable developer binaries that need a pinned upstream version
across platforms. Prefer Aqua registry entries; use the direct GitHub backend
when a project has predictable release assets and the tracked lock covers every
configured platform.

Use shdeps for system packages, repository dependencies, bootstrap ordering,
custom lifecycle hooks, and tools that mise cannot manage cleanly. Neovim
treats both providers as authoritative and uses Mason only when their commands
are absent.

Checkrun's Rust advisory checker uses the prebuilt `cargo-audit` pinned here
to the shared Rust CI version. The release omits native ARM64 musl. Shdeps
provides `yamllint` from the native package on supported desktop package
managers. Both are provisioned by `dot update`.
