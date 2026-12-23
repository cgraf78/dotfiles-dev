# shellcheck shell=bash
dot_hook_source merge-hooks.d/lib/compat.sh || return
dot_hook_source merge-hooks.d/lib/cargo-jobs.sh || return

# shellcheck shell=bash
# Cap Cargo's compile jobs on hosts with many CPUs.
#
# The cap goes into Cargo's user config rather than CARGO_BUILD_JOBS in the
# shell environment: Cargo reads it however it was started, and the variable,
# -j, and a project's own config all rank above it.
#
# TOML allows only one [build] table, so nothing can be appended safely to a
# config the user wrote. The hook writes the whole file or leaves it alone.

# Succeed when this host has more than twice as many CPUs as the cap. Below
# that, Cargo's own default is close enough. Cargo counts the CPUs that the
# process may use, which `nproc` reports too, so a cap never raises the number.
# `nproc` also obeys two OpenMP variables that mean nothing to Cargo.
_cargo_many_cpus() {
  local count usable
  count=$(getconf _NPROCESSORS_ONLN 2>/dev/null) ||
    count=$(sysctl -n hw.ncpu 2>/dev/null) || return 1
  usable=$(unset OMP_NUM_THREADS OMP_THREAD_LIMIT && nproc 2>/dev/null) ||
    usable=$count
  for count in "$count" "$usable"; do
    [[ $count =~ ^[1-9][0-9]{0,5}$ ]] || return 1
    ((count > 2 * CARGO_JOBS_CAP)) || return 1
  done
}

# Publish the capped config at PATH unless the user has a config there. The
# generation ties the write to the check, so a file saved in between stays.
_cargo_write_config() {
  local config=$1 generation temporary
  mkdir -p "${config%/*}" 2>/dev/null || return 1
  generation=$(dot_file_generation "$config") || return 1
  if [[ -e $config || -L $config ]]; then
    cargo_jobs_config_owned "$config" || return 0
  fi
  cargo_jobs_config_text "$CARGO_JOBS_CAP"
  if [[ -e $config && $(<"$config") == "$REPLY" ]]; then
    return 0
  fi
  local text=$REPLY
  dot_sibling_tmp_for "$config" || return 1
  temporary=$REPLY
  if ! printf '%s\n' "$text" >"$temporary" ||
    ! dot_commit_tmp_if_generation "$temporary" "$config" "$generation"; then
    rm -f "$temporary"
    return 1
  fi
}

merge() {
  _dot_tool_any_command cargo || return 0

  local config
  cargo_jobs_config_path || return 0
  config=$REPLY
  if [[ -e $config || -L $config ]]; then
    cargo_jobs_config_owned "$config" || return 0
  fi

  # Cargo prefers the older name without the suffix, and warns if both exist.
  if ! _cargo_many_cpus || [[ -e ${config%.toml} || -L ${config%.toml} ]]; then
    cargo_jobs_config_remove "$config" ||
      dot_hook_warn "    warning: could not remove the generated $config"
    return 0
  fi

  dot_hook_log "  Cargo job cap"
  # The cap is a convenience; a Cargo home that cannot be written, or a file
  # that changed meanwhile, must not fail the update.
  _cargo_write_config "$config" ||
    dot_hook_warn "    warning: could not write $config; Cargo keeps its default jobs"
  return 0
}
