# GStack Merge Hook

This directory declares dotfiles' `gstack` activation policy. It has no
declarative source fragments: every `dot update` asks the shdeps-installed
[`gstack-register`](https://github.com/cgraf78/gstack-register) provider to
reconcile the current checkout with installed agents.

The ownership boundary is intentionally narrow:

- `gstack-register` owns discovery, generated skill transforms, Claude,
  Codex, Gemini, Grok, Muse, and OpenCode target shapes, caching,
  migration, and cleanup;
- dotfiles owns the `cgraf78/gstack-register` and `garrytan/gstack` dependency
  declarations, the actual exclusion choices in
  `~/.config/gstack-register/skills-exclude`, and activation timing; and
- the upstream gstack shdeps hook runs the same provider after checkout
  changes, while this merge hook also catches policy edits and agents installed
  since the last upstream update.

`~/.claude/skills` is maintained only where an agent reads it. Its readers are
listed in `claude-readers.d/*.txt`, by their id in the shared agent table (base
`agent-rules/README.md`, "Agent Presence"). An overlay adds a file there when it
brings another reader. The merge hook passes `GSTACK_REGISTER_CLAUDE` to the
provider:

- `yes` when one of the readers is present;
- `no` when all of them have been gone for two updates in a row; and
- `keep` otherwise, which maintains the directory only where it exists.

The shdeps hook always passes `keep`; the merge hook of the same update follows
with the decision.

The executable merge adapter lives at
`~/.local/lib/dotfiles/merge-hooks.d/gstack.sh`. It deliberately contains no
registration fallback: if a partial install or isolated merge-hook run lacks
the provider, it is a no-op. The upstream post-install hook performs the first
reconciliation once shdeps installs both dependencies.
