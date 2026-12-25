# shellcheck shell=bash
# Codex config merge implementation for the dot Codex merge hook.
#
# The hook is intentionally thin; this module owns the stateful Codex merge
# policy so the large TOML/profile/trust workflow can be reviewed and tested as
# a focused component.

# Source-relative lookup keeps this component usable from tests, bootstrap
# fixtures, and ad-hoc shells where HOME may not point at the real checkout.
_DOT_CODEX_CONFIG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || return

# This module is client policy loaded by the validated extension worker. Keep
# it intentionally dependent on that public API rather than recreating a
# fallback into the retired embedded runtime. The AgentGuard resolver comes
# from this overlay's merge-hooks.d/lib/agentguard.sh, which the hook sources
# first.
declare -F dot_hook_family >/dev/null 2>&1 || return 1
declare -F dot_agentguard_integration_file >/dev/null 2>&1 || return 1

_codex_toml_renderer() {
  printf '%s\n' "$_DOT_CODEX_CONFIG_DIR/toml-render.py"
}

# Discover Codex profile families rendered as standalone
# ~/.codex/<name>.config.toml overlays.
#
# `--profile NAME` loads config.toml, then overlays ~/.codex/NAME.config.toml
# on top. Any `codex/profiles/<name>.d` family becomes one such rendered
# profile, so overlays can add profiles without editing this shell module.
# `default` is intentionally ignored: its settings are folded into config.toml's
# base keys, which are what bare `codex` (no --profile) resolves to.
#
# Args: none
# Returns profile names on stdout, one per line.
_codex_profiles() {
  local hooks_dir dir base profile
  dot_xdg_path config dot/merge-hooks.d || return
  hooks_dir=$REPLY

  for dir in "$hooks_dir"/codex/profiles/*.d; do
    [[ -d "$dir" ]] || continue
    base=${dir##*/}
    profile="${base%.d}"
    [[ -n "$profile" && "$profile" != "default" ]] || continue
    printf '%s\n' "$profile"
  done | LC_ALL=C sort -u
}

# Print profile names whose source families were intentionally removed.
#
# Removing a family stops future rendering, but it cannot remove an overlay
# produced by an older dot update. Keep the exact former dot-owned names here
# so cleanup stays narrow and does not infer ownership from arbitrary files in
# ~/.codex.
_codex_retired_profiles() {
  printf '%s\n' allow_all no_prompt
}

_codex_prune_retired_profiles() {
  local profile path

  while IFS= read -r profile; do
    path="$HOME/.codex/$profile.config.toml"

    # A directory at a retired path is not an output this hook could have
    # generated. Remove only regular files and symlinks, including dangling
    # symlinks left by the older generated-config layout.
    if [[ -f "$path" || -L "$path" ]]; then
      rm -f -- "$path" || return 1
    fi
  done < <(_codex_retired_profiles)
}

# Print the main Codex config source stream.
#
# The hook treats this as the only authoritative config-layer discovery path.
# Cache signatures and the actual merge both call this helper so a future family
# policy change cannot make the cache skip a fragment that the merge would read,
# or vice versa.
#
# Args: none
# Returns absolute TOML fragment paths on stdout, one per line.
_codex_agentguard_source() {
  dot_agentguard_integration_file codex hooks.toml
}

_codex_agentguard_reconciler() {
  dot_agentguard_integration_file _shared reconcile-hooks.jq
}

_codex_config_sources() {
  local agentguard_src=""

  # This complete stream feeds cache signatures. The actual merge preflights
  # both AgentGuard assets and applies the first source through the provider's
  # ownership-aware reconciler rather than treating it as an ordinary layer.
  agentguard_src=$(_codex_agentguard_source 2>/dev/null) || agentguard_src=""
  [[ -r "$agentguard_src" ]] && printf '%s\n' "$agentguard_src"

  dot_hook_family_files_matching codex/config.d '*.toml' '*.replace/*.toml'
}

# Print the source stream for a named Codex profile overlay.
#
# Profiles are still an explicit Codex concept, but their internal layering is
# the generic family policy. That keeps per-profile overrides extensible without
# teaching this module about environment names such as personal or work.
#
# Args: $1 = profile name from _codex_profiles
# Returns absolute TOML fragment paths on stdout, one per line.
_codex_profile_sources() {
  local profile="$1"
  dot_hook_family_files_matching "codex/profiles/$profile.d" '*.toml' '*.replace/*.toml'
}

_codex_yq() {
  _merge_hook_mikefarah_yq
}

_codex_config_cache_file() {
  printf '%s\n' "$HOME/.codex/.dotfiles-config-merge-cache-v1"
}

# Print a checksum line for every program file that shapes the merged config.
# A file missing here is a file whose changes reach a machine only when some
# config source or the live config happens to change too.
_codex_code_fingerprint() {
  local file
  # shellcheck disable=SC2154 # codex.sh sets these before it sources this file.
  local -a code=(
    "$_dot_codex_hook_dir/codex.sh"
    "$_dot_codex_hook_dir/lib/agentguard.sh"
    "$_dot_codex_hook_dir/lib/profile-state.sh"
    "$_dot_codex_config_lib"
    "$_dot_codex_trust_helper"
    "$(_codex_toml_renderer)"
  )
  _dev_profile_state_engine_path || return 1
  code+=("$REPLY")
  # The base profile and Dot own these. One that is absent, or a pattern that
  # matches nothing after they move a file, must not turn the cache off.
  for file in "$_dot_codex_hook_dir/lib/compat.sh" \
    ${DOT_SOURCE_ROOT:+"$DOT_SOURCE_ROOT"/lib/dot/public/*.sh} \
    ${DOT_SOURCE_ROOT:+"$DOT_SOURCE_ROOT"/lib/dot/public/hook-runtime-v1/*.sh}; do
    [[ -f $file ]] && code+=("$file")
  done
  # One process for all of them: this runs on every update.
  cksum "${code[@]}" 2>/dev/null
}

# Append one line to the array `lines` of the caller for each path in $2..., in
# this form: PART<TAB>KIND<TAB>PATH<TAB>CHECKSUM, where $1 is the part. One
# `cksum` reads all of them.
_codex_fingerprint_files() {
  local part=$1 path sums index=0
  local -a files=() read_sums=()
  shift
  for path in "$@"; do
    [[ ! -f $path || ! -r $path ]] || files+=("$path")
  done
  if ((${#files[@]} > 0)); then
    sums=$(cksum "${files[@]}" 2>/dev/null) || return 1
    mapfile -t read_sums <<<"$sums"
    ((${#read_sums[@]} == ${#files[@]})) || return 1
  fi
  for path in "$@"; do
    if [[ -n $path && $path == "${files[index]-}" ]]; then
      sums=${read_sums[index]}
      lines+=("$part"$'\tfile\t'"$path"$'\t'"${sums%" $path"}")
      index=$((index + 1))
    elif [[ -e $path || -L $path ]]; then
      lines+=("$part"$'\tother\t'"$path"$'\t')
    else
      lines+=("$part"$'\tmissing\t'"$path"$'\t')
    fi
  done
}

# Set REPLY to the record of what the config named $1 is merged from: the merge
# code and the complete source stream. The main config also depends on
# AgentGuard's reconciliation program.
# Args: $1 = profile, or nothing for the main config, $2 = output of _codex_code_fingerprint
_codex_inputs_record() {
  local name=$1 program=$2 source sources
  local -a paths=() lines=()
  if [[ -z $name ]]; then
    sources=$(_codex_config_sources) || return 1
    source=$(_codex_agentguard_reconciler 2>/dev/null) || source=''
    paths+=("$source")
  else
    sources=$(_codex_profile_sources "$name") || return 1
  fi
  while IFS= read -r source; do
    [[ -z $source ]] || paths+=("$source")
  done <<<"$sources"
  _codex_fingerprint_files source ${paths[@]+"${paths[@]}"} || return 1
  REPLY=$(printf '%s\n' "$program" ${lines[@]+"${lines[@]}"} | cksum) || return 1
}

# Set REPLY to the line for one config in the cache.
# Args: $1 = profile, or nothing for the main config, $2 = its inputs record, $3 = path
_codex_cache_line() {
  local -a lines=()
  _codex_fingerprint_files config "$3" || return 1
  REPLY=$1$'\t'$2$'\t'${lines[0]}
}

_codex_write_config_cache() {
  local cache=$1 line tmp
  shift
  dot_sibling_tmp_for "$cache" || return 1
  tmp="$REPLY"
  for line in "$@"; do
    [[ -z $line ]] || printf '%s\n' "$line"
  done >"$tmp" || {
    rm -f "$tmp"
    return 1
  }
  mv "$tmp" "$cache" || {
    rm -f "$tmp"
    return 1
  }
}

_merge_codex_config() {
  local src="$1" dst="$2"
  local out

  local yq_bin=""
  yq_bin=$(_codex_yq) || {
    dot_hook_warn "    warning: mikefarah/yq not found; skipping Codex config merge"
    return 1
  }
  command -v python3 >/dev/null 2>&1 || {
    dot_hook_warn "    warning: python3 not found; skipping Codex config merge"
    return 1
  }

  # A missing or empty destination is where a build starts: copy the source
  # layer. One that cannot be read fails in the merge below, because a copy
  # would drop every setting in it.
  if [[ ! -s "$dst" ]]; then
    dot_sibling_tmp_for "$dst" || return 1
    out="$REPLY"
    cp "$src" "$out" || {
      rm -f "$out"
      return 1
    }
    mv "$out" "$dst" || {
      rm -f "$out"
      return 1
    }
    return 0
  fi

  local merged_json=""
  merged_json=$(mktemp) || return 1
  dot_sibling_tmp_for "$dst" || {
    rm -f "$merged_json"
    return 1
  }
  out="$REPLY"

  # yq recursive multiply: source scalars/objects win on conflicts, while
  # destination-only Codex state (CLI counters, migration notices) is preserved.
  # Note: arrays are replaced wholesale, not merged element-by-element.
  #
  # del(.profiles)/del(.profile) then drops stale inline profile tables and the
  # old selector. The multiply alone would never remove them (it only
  # adds/overrides, preserving dest-only keys), so stripping here is what
  # actually completes the migration. It is a harmless no-op on the profile
  # overlay files, which never carry those keys.
  #
  # yq's TOML writer can place root scalars after nested tables, and TOML then
  # interprets those scalars as belonging to the most recent table. The Python
  # renderer keeps scalars ahead of child tables so top-level keys like model
  # stay at the root after a merge.
  if ! "$yq_bin" eval-all --input-format toml --output-format json \
    'select(fileIndex == 0) * select(fileIndex == 1) | del(.profiles) | del(.profile)' \
    "$dst" "$src" >"$merged_json"; then
    dot_hook_warn "    warning: Codex config merge failed; skipping"
    rm -f "$merged_json"
    return 1
  fi

  if ! python3 "$(_codex_toml_renderer)" render-json "$merged_json" >"$out"; then
    dot_hook_warn "    warning: Codex config merge failed; skipping"
    rm -f "$out" "$merged_json"
    return 1
  fi

  rm -f "$merged_json"
  mv "$out" "$dst" || {
    rm -f "$out"
    return 1
  }
}

# Apply AgentGuard's complete Codex generation before ordinary dotfiles layers.
#
# Codex stores both declarative hook arrays and mutable trust metadata below the
# same TOML tree. Convert each document to JSON, let AgentGuard's shared jq
# program replace only its prior commands/events, then render the result through
# the existing stable TOML writer. This keeps runtime ownership upstream while
# preserving Codex state and user hooks that dotfiles does not own.
_merge_codex_agentguard_config() {
  local src="$1" dst="$2" reconciler="$3"
  local yq_bin="" dst_json="" src_json="" merged_json="" out=""

  yq_bin=$(_codex_yq) || {
    dot_hook_warn "    warning: mikefarah/yq not found; skipping Codex config merge"
    return 1
  }
  command -v jq >/dev/null 2>&1 || {
    dot_hook_warn "    warning: jq not found; skipping Codex AgentGuard reconciliation"
    return 1
  }
  command -v python3 >/dev/null 2>&1 || {
    dot_hook_warn "    warning: python3 not found; skipping Codex config merge"
    return 1
  }

  dst_json=$(mktemp) || return 1
  src_json=$(mktemp) || {
    rm -f "$dst_json"
    return 1
  }
  merged_json=$(mktemp) || {
    rm -f "$dst_json" "$src_json"
    return 1
  }
  dot_sibling_tmp_for "$dst" || {
    rm -f "$dst_json" "$src_json" "$merged_json"
    return 1
  }
  out="$REPLY"

  # An empty target is normal: it is where a build starts. Text that cannot be
  # read must stop here. A damaged live config was replaced by its last good
  # settings before this, so it means that one of our own writers is broken,
  # and going on would drop every setting without a word.
  if [[ ! -s "$dst" ]]; then
    printf '{}\n' >"$dst_json"
  elif ! "$yq_bin" eval --input-format toml --output-format json '.' \
    "$dst" >"$dst_json" 2>/dev/null; then
    dot_hook_warn "    warning: cannot read the staged Codex config; preserving the live one"
    rm -f "$dst_json" "$src_json" "$merged_json" "$out"
    return 1
  fi

  if ! "$yq_bin" eval --input-format toml --output-format json '.' \
    "$src" >"$src_json" ||
    ! jq -n --sort-keys --indent 2 \
      --arg agent codex \
      --slurpfile d "$dst_json" \
      --slurpfile s "$src_json" \
      -f "$reconciler" >"$merged_json" ||
    [[ ! -s "$merged_json" ]] || ! jq empty "$merged_json" 2>/dev/null ||
    ! python3 "$(_codex_toml_renderer)" render-json "$merged_json" >"$out"; then
    dot_hook_warn "    warning: Codex AgentGuard reconciliation failed; preserving target"
    rm -f "$dst_json" "$src_json" "$merged_json" "$out"
    return 1
  fi

  rm -f "$dst_json" "$src_json" "$merged_json"
  if [[ ! -L "$dst" ]] && cmp -s "$out" "$dst" 2>/dev/null; then
    rm -f "$out"
    return 0
  fi
  if ! mv "$out" "$dst"; then
    rm -f "$out"
    return 1
  fi
}

# Refresh the hook trust hashes in config $1. Codex keys them by the path it
# loads, so pass that as $2 when $1 is a staged copy.
_trust_codex_dotfile_hooks() {
  local dst="$1" live="${2:-$1}"
  local out
  command -v python3 >/dev/null 2>&1 || return 1
  [[ -s "$dst" ]] || return 1

  # The trust helper lives beside the hook source, which matters in tests and
  # bootstrap flows that source the real hook while HOME points at a fixture.
  # shellcheck disable=SC2154 # codex.sh sets it before it sources this file.
  local helper=$_dot_codex_trust_helper

  if [[ ! -f "$helper" ]]; then
    dot_hook_warn "    warning: Codex hook trust helper not found; skipping"
    return 1
  fi

  dot_sibling_tmp_for "$dst" || return 1
  out="$REPLY"
  if ! python3 "$helper" "$dst" "$live" >"$out"; then
    dot_hook_warn "    warning: Codex hook trust refresh failed; skipping"
    rm -f "$out"
    return 1
  fi

  mv "$out" "$dst" || {
    rm -f "$out"
    return 1
  }
}

_inject_codex_home_trust() {
  # Inject [projects."$HOME"] trust_level = "trusted" after the TOML layers are
  # merged. The source TOML can't use shell variables in table headers, so this
  # step writes the actual home path at merge time rather than baking a username
  # into the dotfiles. Works for both /home/<user> (Linux) and /Users/<user>
  # (macOS) without any per-machine config.
  local dst="$1"
  [[ -s "$dst" ]] || return 0

  local yq_bin tmp toml out
  yq_bin=$(_codex_yq) || return 0
  command -v python3 >/dev/null 2>&1 || return 0

  toml=$(mktemp) || return 0
  tmp=$(mktemp) || {
    rm -f "$toml"
    return 0
  }
  dot_sibling_tmp_for "$dst" || {
    rm -f "$toml" "$tmp"
    return 0
  }
  out="$REPLY"

  printf '[projects."%s"]\ntrust_level = "trusted"\n' "$HOME" >"$toml"

  if "$yq_bin" eval-all --input-format toml --output-format json \
    'select(fileIndex == 0) * select(fileIndex == 1)' \
    "$dst" "$toml" >"$tmp" &&
    python3 "$(_codex_toml_renderer)" render-json "$tmp" >"$out"; then
    mv "$out" "$dst"
  else
    dot_hook_warn "    warning: Codex home trust injection failed; skipping"
    rm -f "$out"
  fi

  rm -f "$toml" "$tmp"
}

# Remove settings that earlier versions of these layers wrote to the live file:
# merging keeps whatever a layer no longer mentions.
#   - inline profiles, which became files of their own
#   - the hosted GitHub MCP server, which needed a token in Codex's environment,
#     with any options the user added to it. One that the user pointed
#     elsewhere, or gave another token, stays.
_codex_prune_retired_settings() {
  local dst=$1 yq_bin json out read_bytes
  # Rewriting the live file can drop a setting Codex saves meanwhile, so do it
  # only for a file that may have a retired key, in any spelling.
  [[ -s $dst ]] && grep -qE 'profile|CODEX_GITHUB_PERSONAL_ACCESS_TOKEN' "$dst" || return 0
  read_bytes=$(cksum <"$dst") || return 1
  yq_bin=$(_codex_yq) || return 1
  "$yq_bin" eval --input-format toml '.' "$dst" >/dev/null 2>&1 || return 0
  json=$(mktemp) || return 1
  if ! "$yq_bin" eval --input-format toml --output-format json \
    'del(.profiles) | del(.profile) |
      del(.mcp_servers.github | select(
        .url == "https://api.githubcopilot.com/mcp/" and
        .bearer_token_env_var == "CODEX_GITHUB_PERSONAL_ACCESS_TOKEN"))' \
    "$dst" >"$json"; then
    rm -f "$json"
    return 1
  fi
  dot_sibling_tmp_for "$dst" || {
    rm -f "$json"
    return 1
  }
  out=$REPLY
  if ! python3 "$(_codex_toml_renderer)" render-json "$json" >"$out"; then
    rm -f "$json" "$out"
    return 1
  fi
  rm -f "$json"
  # Nothing to remove (the name also occurs in a server that stays), or Codex
  # saved its config meanwhile; the next update prunes it then.
  if cmp -s "$out" "$dst" || [[ $(cksum <"$dst") != "$read_bytes" ]]; then
    rm -f "$out"
    return 0
  fi
  mv -f "$out" "$dst" || {
    rm -f "$out"
    return 1
  }
}

# What the layers set on their own. Args: $1 = AgentGuard fragment,
#   $2 = reconciler, then the dotfiles layers, then the path to write.
_codex_build_managed_main() {
  local agentguard_src=$1 agentguard_reconciler=$2 destination=${!#} source
  : >"$destination" || return 1
  _merge_codex_agentguard_config \
    "$agentguard_src" "$destination" "$agentguard_reconciler" || return 1
  for source in "${@:3:$#-3}"; do
    _merge_codex_config "$source" "$destination" || return 1
  done
  _inject_codex_home_trust "$destination"
}

# Rebuild the managed part of a staged main config.
# Args: $1 = live path it will replace, $2 = AgentGuard fragment,
#   $3 = reconciler, then the dotfiles layers, then the staged path.
_codex_build_live_main() {
  local live=$1 agentguard_src=$2 agentguard_reconciler=$3 target=${!#} source
  _merge_codex_agentguard_config \
    "$agentguard_src" "$target" "$agentguard_reconciler" || return 1
  for source in "${@:4:$#-4}"; do
    _merge_codex_config "$source" "$target" || return 1
  done
  _inject_codex_home_trust "$target"
  _trust_codex_dotfile_hooks "$target" "$live"
}

_codex_merge_profile_layers() {
  local profile=$1 destination=$2 source sources
  # A list that is cut off or empty must fail: a merge without layers would take
  # the managed settings out of the profile.
  sources=$(_codex_profile_sources "$profile") && [[ -n $sources ]] || return 1
  while IFS= read -r source; do
    _merge_codex_config "$source" "$destination" || return 1
  done <<<"$sources"
}

_codex_build_managed_profile() {
  : >"$2" || return 1
  _codex_merge_profile_layers "$1" "$2"
}

# Merge one config in a transaction of its own, and append its committed bytes
# to the caller's `committed`.
# DEV_PROFILE_STATE_MANAGED_BUILDER of the caller builds the managed document.
# Args: $1 = path, rest = the command that rebuilds the config
_codex_converge() {
  local destination=$1 managed_dir status=0
  shift
  _dev_profile_state_tempdir || return 1
  managed_dir=$REPLY
  dev_profile_state_converge codex toml "$destination" "$managed_dir/managed.toml" \
    "$@" || status=1
  if ((status != 0)); then
    _dev_profile_state_tempdir_remove "$managed_dir" || true
    return 1
  fi
  committed+=("$DEV_PROFILE_STATE_COMMITTED_SUM $destination")
  _dev_profile_state_tempdir_remove "$managed_dir"
}

dot_codex_config_merge() {
  local dst="$HOME/.codex/config.toml"
  local agentguard_src="" agentguard_reconciler=""

  # Retirement is independent of the current provider and source signature.
  # Run it before both provider preflight and the cache fast path so stale
  # policy cannot survive an otherwise skipped or partially unavailable update.
  _codex_prune_retired_profiles || return 1
  _codex_prune_retired_settings "$dst" || return 1

  agentguard_src=$(_codex_agentguard_source 2>/dev/null) || agentguard_src=""
  agentguard_reconciler=$(_codex_agentguard_reconciler 2>/dev/null) ||
    agentguard_reconciler=""
  if [[ ! -r "$agentguard_src" || ! -r "$agentguard_reconciler" ]]; then
    dot_hook_warn "    warning: AgentGuard codex integration unavailable — preserving $dst"
    return 1
  fi

  # The Codex merge is intentionally heavier than most hooks: yq preserves
  # local CLI-owned state while Python serializes TOML in a shape Codex parses
  # correctly and refreshes hook trust hashes. So the cache has a line for the
  # main config and for each profile: a checksum of the merge code and source
  # layers, and one of the config itself. Codex saves its main config often;
  # that changes the last one and brings back the full merge, of this config
  # only. A line without a safe receipt does not count either.
  local cache code name path line stale=0
  # The main config has the empty name, which no profile can have.
  local -a names=('') inputs=() lines=()
  cache=$(_codex_config_cache_file)
  while IFS= read -r name; do
    names+=("$name")
  done < <(_codex_profiles)
  code=$(_codex_code_fingerprint) || code=''
  local recorded=$'\n'
  [[ ! -f $cache ]] || recorded=$'\n'$(cat "$cache" 2>/dev/null)$'\n' || recorded=$'\n'
  for name in "${names[@]}"; do
    path=$HOME/.codex/$name.config.toml
    [[ -n $name ]] || path=$dst
    REPLY=''
    line=''
    [[ -z $code ]] || _codex_inputs_record "$name" "$code" || REPLY=''
    inputs+=("$REPLY")
    [[ -z $REPLY ]] || ! _codex_cache_line "$name" "$REPLY" "$path" || line=$REPLY
    if [[ -n $line && $recorded == *$'\n'"$line"$'\n'* ]] &&
      dev_profile_state_tracked codex toml "$path"; then
      lines+=("$line")
    else
      lines+=('')
      stale=$((stale + 1))
    fi
  done
  ((stale > 0)) || return 0

  dot_hook_log "  Codex"

  # List the layers after the record above: one that appears in between is then
  # merged without being recorded, and the next update merges again.
  local -a config_sources=()
  local source sources
  sources=$(_codex_config_sources) || return 1
  while IFS= read -r source; do
    [[ -z $source || $source == "$agentguard_src" ]] || config_sources+=("$source")
  done <<<"$sources"

  # The live file is published once, with the commands and their trust hashes
  # together: Codex silently skips a hook whose hash does not match, so a
  # session that read the new commands with the old hashes would run unguarded.
  local index entry
  local -a committed=()
  # shellcheck disable=SC2034 # Read by dev_profile_state_commit via scope.
  local DEV_PROFILE_STATE_RECORD_COMMITTED_SUM=1
  # shellcheck disable=SC2034 # Read by dev_profile_state_begin via scope.
  local -a DEV_PROFILE_STATE_MANAGED_BUILDER=()
  for index in "${!names[@]}"; do
    [[ -z ${lines[index]} ]] || continue
    name=${names[index]}
    if [[ -z $name ]]; then
      path=$dst
      DEV_PROFILE_STATE_MANAGED_BUILDER=(_codex_build_managed_main "$agentguard_src" "$agentguard_reconciler"
        ${config_sources[@]+"${config_sources[@]}"})
      _codex_converge "$dst" _codex_build_live_main "$dst" "$agentguard_src" \
        "$agentguard_reconciler" ${config_sources[@]+"${config_sources[@]}"} || return 1
    else
      # Render each named profile into its own ~/.codex/<name>.config.toml.
      # config.toml had stale [profiles.*] tables and the old selector stripped by
      # _merge_codex_config; each named profile lives in a standalone file loaded
      # via --profile NAME. The same multiply-merge preserves CLI-owned
      # per-profile state (selected model, [features] toggles).
      path=$HOME/.codex/$name.config.toml
      # shellcheck disable=SC2034 # As above.
      DEV_PROFILE_STATE_MANAGED_BUILDER=(_codex_build_managed_profile "$name")
      _codex_converge "$path" _codex_merge_profile_layers "$name" || return 1
    fi
    # The merge read its layers and code somewhere between the two records.
    # Unless they agree, nobody knows which version is in the result, and the
    # next update merges again.
    if [[ -n ${inputs[index]} ]] &&
      _codex_inputs_record "$name" "$(_codex_code_fingerprint)" &&
      [[ $REPLY == "${inputs[index]}" ]] &&
      _codex_cache_line "$name" "${inputs[index]}" "$path"; then
      lines[index]=$REPLY
    fi
  done

  # Never let the cache vouch for a config this merge did not write: Codex may
  # have saved an older one since, and later updates would then skip it.
  _codex_write_config_cache "$cache" "${lines[@]}" || true
  for entry in "${committed[@]}"; do
    [[ $(git hash-object --no-filters -- "${entry#* }") == "${entry%% *}" ]] ||
      rm -f -- "$cache"
  done
}
