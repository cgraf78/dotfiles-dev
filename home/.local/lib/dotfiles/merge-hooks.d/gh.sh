# shellcheck shell=bash
dot_hook_source merge-hooks.d/lib/compat.sh || return
dot_hook_source merge-hooks.d/lib/profile-state.sh || return

# shellcheck shell=bash
# Merge GitHub CLI preferences from dotfiles into the local gh config.
# Runs during standalone Dot client convergence.
# Requires yq.
#
# Policy: dotfiles keys overwrite matching local keys.
# Local-only keys are preserved.

_gh_config_sources() {
  _gh_sources=()

  local source
  while IFS= read -r source; do
    _gh_sources+=("$source")
  done < <(dot_hook_family_files_matching gh/config.d '*.yml' '*.yaml' '*.replace/*.yml' '*.replace/*.yaml')
}

_gh_merge_layer() {
  local yq_bin="$1" dst="$2" src="$3" merged

  # Merge: source keys overwrite destination, local-only keys are preserved.
  # Gh writes unset top-level options as blank YAML values, but reads a
  # serialized `null` such as `http_unix_socket: null` as the literal string
  # "null". Omit those empty defaults after yq materializes them.
  # An empty layer, or one that is no mapping, would take everything along.
  merged=$([[ $("$yq_bin" eval 'tag' "$src") == '!!map' ]] && "$yq_bin" eval-all \
    '(select(fileIndex == 0) * select(fileIndex == 1)) | with_entries(select(.value != null))' \
    "$dst" "$src") || {
      # Without this layer, its settings would count as removed.
      dot_hook_warn "    warning: cannot merge $src into the GitHub CLI config; it is left as it is"
      return 1
    }

  dot_write_text_if_changed "$dst" "$merged"
}

# Apply every managed layer to the config named by the last argument.
_build_gh_config() {
  local target=${!#} yq_bin src
  yq_bin=$(_merge_hook_mikefarah_yq) || return 1
  for src in "${@:1:$#-1}"; do
    if [[ ! -f $target ]]; then
      cp -- "$src" "$target" || return 1
    else
      _gh_merge_layer "$yq_bin" "$target" "$src" || return 1
    fi
  done
}

# Bring the live config up to date from `_gh_sources` of merge(). It is built
# beside the live file and put in place once, so that `gh` never reads a config
# without its managed settings and a killed update leaves none behind.
_converge_gh_config() {
  local managed_dir managed
  merged=1
  _merge_hook_mikefarah_yq >/dev/null || return 0
  dot_hook_log "  GitHub CLI"

  _dev_profile_state_tempdir || return 1
  managed_dir=$REPLY
  managed=$managed_dir/gh.yml
  if ! printf '{}\n' >"$managed" ||
    ! _build_gh_config "${_gh_sources[@]}" "$managed" ||
    ! dev_profile_state_converge gh yaml "$dst" "$managed" \
      _build_gh_config "${_gh_sources[@]}"; then
    _dev_profile_state_tempdir_remove "$managed_dir" || true
    return 1
  fi
  _dev_profile_state_tempdir_remove "$managed_dir"
}

merge() {
  _dot_tool_any_command gh || return 0
  local dst="$HOME/.config/gh/config.yml" merged=0
  local -a _gh_sources

  _gh_config_sources
  ((${#_gh_sources[@]} > 0)) || return 0
  dev_profile_state_unless_current gh yaml "$dst" _converge_gh_config \
    "${_gh_sources[@]}" || return 1
  # The merge announces itself once it has begun; say the same without it.
  ((merged)) || dot_hook_log "  GitHub CLI"
}
