# shellcheck shell=bash
# The generated Cargo config that caps compile jobs on hosts with many CPUs.
#
# The cargo merge hook publishes the file and dev profile deactivation removes
# it, so both decide here where it lives and whether it is still Dot's.

# Cargo starts one compiler per CPU by default. On a host with very many CPUs
# that needs memory in proportion and buys almost no time, because a crate
# graph rarely has that much independent work.
CARGO_JOBS_CAP=16
# Move the old value here when the cap changes, so its files are still updated.
CARGO_JOBS_EARLIER_CAPS=()

# Resolve Cargo's user config path into REPLY.
cargo_jobs_config_path() {
  local cargo_home=${CARGO_HOME:-${HOME:-}/.cargo}
  [[ $cargo_home == /* && $cargo_home != /.cargo ]] || return 1
  REPLY=$cargo_home/config.toml
}

# Put the generated config for JOBS into REPLY. The first line repeats the
# value, so changing only the setting, even to a cap Dot once shipped, is
# recognizable as an edit.
cargo_jobs_config_text() {
  REPLY="# dot-managed:cargo-jobs $1
# Limits compile jobs because this host has many CPUs. CARGO_BUILD_JOBS,
# cargo's -j option, and a project's own config all override it. After any
# edit here, \`dot update\` leaves this file alone.
[build]
jobs = $1"
}

# Succeed when PATH still holds exactly what Dot generated. Only caps that Dot
# has shipped count: replacing the number throughout the file is an edit too.
cargo_jobs_config_owned() {
  local current cap
  [[ -f $1 && ! -L $1 && -r $1 ]] || return 1
  current=$(<"$1") || return 1
  for cap in "$CARGO_JOBS_CAP" ${CARGO_JOBS_EARLIER_CAPS[@]+"${CARGO_JOBS_EARLIER_CAPS[@]}"}; do
    cargo_jobs_config_text "$cap"
    [[ $current != "$REPLY" ]] || return 0
  done
  return 1
}

# Remove the config at PATH if it is still Dot's. Ownership is checked again
# after taking the generation, so an edit in between keeps the file.
cargo_jobs_config_remove() {
  local generation
  cargo_jobs_config_owned "$1" || return 0
  generation=$(dot_file_generation "$1") || return 1
  cargo_jobs_config_owned "$1" || return 0
  dot_remove_if_generation "$1" "$generation"
}
