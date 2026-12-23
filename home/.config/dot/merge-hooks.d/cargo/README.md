# Cargo Merge Hook

This directory declares the `cargo` merge-hook instance. It has no declarative
source fragments.

Cargo starts one compiler per CPU by default. On a host with very many CPUs
that takes many gigabytes within seconds and saves almost no time. On hosts
with more than twice as many CPUs as the cap, the hook writes `[build] jobs`
to `~/.cargo/config.toml` (or under `CARGO_HOME`). Other hosts are unchanged.

`CARGO_BUILD_JOBS`, `cargo -j`, and a project's own `.cargo/config.toml` all
override the cap. The hook never touches a config that it did not write or
that was edited since.

Two limits to know about:

- The cap is a fixed number. A build confined to fewer CPUs than the cap, for
  example by `taskset`, starts that many jobs instead of one per usable CPU.
- An update that does not see your `CARGO_HOME`, such as one from cron, writes
  to `~/.cargo`. Cargo reads that file too for projects below your home
  directory, ahead of `$CARGO_HOME/config.toml`.

The executable hook implementation lives at
`~/.local/lib/dotfiles/merge-hooks.d/cargo.sh`. The cap itself is
`CARGO_JOBS_CAP` in `lib/cargo-jobs.sh` beside it.
