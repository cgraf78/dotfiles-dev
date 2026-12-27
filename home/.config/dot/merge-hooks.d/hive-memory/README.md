# Hive Memory Merge Hook

This directory declares the `hive-memory` merge-hook instance. It has no
declarative source fragments: the hook initializes and checks the configured
Hive Memory store when `hm` and its resolved config are present. Where the
tracked launcher is linked but the real binary is not installed (Android, or a
client without a dependency provider), the launcher exits 127 and the hook
skips quietly, as `dot doctor` does. A 127 while the real binary is installed
still warns. Config resolution follows Hive itself: `HIVE_MEMORY_CONFIG`, then
an absolute `XDG_CONFIG_HOME`, then `~/.config/hive-memory/config.toml`. The
hook asks Hive for the effective store so a sibling `config.local.toml`
override is honored without duplicating Hive's layering rules in shell.

The hook never creates a store under `~/gdrive`. It only warns when there is
none, because an unmounted drive looks the same as an empty one. Without any
`~/gdrive` entry the machine never had the drive, so the hook logs that instead
(`dot update --verbose` shows it). Create the first store of a new drive by hand
with `hm stores init NAME --root ROOT`.

The executable hook implementation lives at
`~/.local/lib/dotfiles/merge-hooks.d/hive-memory.sh`.
