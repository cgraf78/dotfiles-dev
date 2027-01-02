# shellcheck shell=bash
# Reversible ownership receipts for dev-generated structured configuration.

_dev_profile_state_root() {
  local state_home=${XDG_STATE_HOME:-$HOME/.local/state}
  printf '%s\n' "$state_home/dot/overlays/dev/merge-receipts-v1"
}

_dev_profile_state_engine() {
  _dev_profile_state_engine_path || return 1
  printf '%s\n' "$REPLY"
}

# Resolve the engine path into REPLY without a subshell, once per shell and
# extension root. dot_hook_file validates the file and each parent directory
# with several stat calls, and one merge runs many transactions. The validated
# directories are writable only by their owner, so a path cannot become
# untrusted during a run; a different DOT_EXTENSIONS_DIR resolves again.
_dev_profile_state_engine_path() {
  local source=${BASH_SOURCE[0]} directory target here
  if [[ -n ${_DEV_PROFILE_STATE_ENGINE:-} ]]; then
    REPLY=$_DEV_PROFILE_STATE_ENGINE
    return
  fi
  if declare -F dot_hook_file >/dev/null 2>&1; then
    if [[ -n ${_dev_profile_state_engine_cached:-} &&
      ${_dev_profile_state_engine_cached_root-} == "${DOT_EXTENSIONS_DIR:-}" ]]; then
      REPLY=$_dev_profile_state_engine_cached
      return
    fi
    dot_hook_file merge-hooks.d/lib/profile-state.py || return 1
    _dev_profile_state_engine_cached=$REPLY
    _dev_profile_state_engine_cached_root=${DOT_EXTENSIONS_DIR:-}
    return
  fi
  while [[ -L $source ]]; do
    directory=$(cd -P -- "${source%/*}" && pwd -P) || return 1
    target=$(readlink "$source") || return 1
    case $target in
      /*) source=$target ;;
      *) source=$directory/$target ;;
    esac
  done
  here=$(cd -P -- "${source%/*}" && pwd -P) || return 1
  REPLY=$here/profile-state.py
}

_dev_profile_state_toml_renderer() {
  local source=${BASH_SOURCE[0]} directory target here
  if [[ -n ${_DEV_PROFILE_STATE_TOML_RENDERER:-} ]]; then
    printf '%s\n' "$_DEV_PROFILE_STATE_TOML_RENDERER"
    return
  fi
  if declare -F dot_hook_file >/dev/null 2>&1; then
    dot_hook_file merge-hooks.d/lib/codex/toml-render.py || return 1
    printf '%s\n' "$REPLY"
    return
  fi
  while [[ -L $source ]]; do
    directory=$(cd -P -- "${source%/*}" && pwd -P) || return 1
    target=$(readlink "$source") || return 1
    case $target in
      /*) source=$target ;;
      *) source=$directory/$target ;;
    esac
  done
  here=$(cd -P -- "${source%/*}" && pwd -P) || return 1
  printf '%s/codex/toml-render.py\n' "$here"
}

# Byte-compare two files: 0 equal, 1 different, >1 comparison error. Callers
# treat any other status as a failed comparison, which matches `cmp -s`
# (GNU, BSD, and BusyBox return 2 on error). cmp costs one small process
# instead of a Python interpreter start, which adds up because every tracked
# merge compares several files. Hosts without cmp (minimal containers, the
# capability CI fixture bin) keep the portable Python engine. `--` keeps a
# path beginning with `-` from being read as an option or as stdin.
_dev_profile_state_files_equal() {
  local engine
  if command -v cmp >/dev/null 2>&1; then
    cmp -s -- "$1" "$2"
    return
  fi
  _dev_profile_state_engine_path || return 2
  engine=$REPLY
  python3 "$engine" equal --left "$1" --right "$2"
}

_dev_profile_state_path_allowed() {
  local policy=$1 destination=$2
  [[ $destination == /* && $destination != *$'\n'* && $destination != *$'\r'* ]] ||
    return 1
  case $policy in
    test-object) [[ ${DOT_TEST:-0} == 1 && $destination == "$HOME/"* ]] ;;
    claude) [[ $destination == "$HOME/.claude/settings.json" ]] ;;
    muse) [[ $destination == "$HOME/.config/muse/settings.json" ]] ;;
    gh) [[ $destination == "$HOME/.config/gh/config.yml" ]] ;;
    codex) [[ $destination == "$HOME/.codex/config.toml" ||
      $destination == "$HOME/.codex/"*.config.toml ]] ;;
    vscode-settings)
      [[ $destination == "$HOME/.config/"*/User/settings.json ||
        $destination == "$HOME/Library/Application Support/"*/User/settings.json ||
        $destination == "$HOME/."*-server/data/Machine/settings.json ||
        $destination == "$HOME/.vscode-remote/data/Machine/settings.json" ||
        (${DOT_TEST:-0} == 1 && $destination == "$HOME/"*/User/settings.json) ||
        $destination == /mnt/[a-zA-Z]/Users/*/AppData/Roaming/*/User/settings.json ]]
      ;;
    vscode-keybindings)
      [[ $destination == "$HOME/.config/"*/User/keybindings.json ||
        $destination == "$HOME/Library/Application Support/"*/User/keybindings.json ||
        (${DOT_TEST:-0} == 1 && $destination == "$HOME/"*/User/keybindings.json) ||
        $destination == /mnt/[a-zA-Z]/Users/*/AppData/Roaming/*/User/keybindings.json ]]
      ;;
    vscode-extensions)
      [[ $destination == "$HOME/."*/extensions/extensions.json ]]
      ;;
    *) return 1 ;;
  esac
}

_dev_profile_state_policy_format_valid() {
  local policy=$1 format=$2
  case $policy:$format in
    test-object:json | claude:json | muse:json | \
      vscode-settings:jsonc | vscode-keybindings:jsonc | \
      vscode-extensions:json | gh:yaml | codex:toml)
      return 0
      ;;
    *) return 1 ;;
  esac
}

_dev_profile_state_publisher_valid() {
  local policy=$1 publisher=$2
  case $publisher in
    atomic) return 0 ;;
    verified-in-place)
      [[ $policy == vscode-settings || $policy == vscode-keybindings ||
        $policy == vscode-extensions ]]
      ;;
    *) return 1 ;;
  esac
}

# Decide the engine's capture without starting Python when the live document
# still equals the last applied one, the common unedited case. capture() then
# reduces to its first two rules: `current` when before == applied under
# Python equality (true == 1, false == 0, 1 == 1.0), otherwise `before`. All
# three files are `jq -S` output, so byte equality is JSON equality, and one
# jq emulates that comparison for JSON values within double precision. Sets
# REPLY to the file capture would return; fails to leave the decision to the
# engine when cmp is missing, the documents differ, or the check cannot run.
_dev_profile_state_fast_capture() {
  local before=$1 applied=$2 current=$3 result
  command -v cmp >/dev/null 2>&1 && cmp -s -- "$current" "$applied" || return 1
  result=$(jq -r -n --slurpfile b "$before" --slurpfile a "$applied" '
    def loose:
      if type == "boolean" then (if . then 1 else 0 end)
      elif type == "array" then map(loose)
      elif type == "object" then map_values(loose)
      else .
      end;
    if ($b | length) != 1 or ($a | length) != 1 then "engine"
    elif ($b[0] | loose) == ($a[0] | loose) then "current"
    else "before"
    end
  ') || return 1
  case $result in
    current) REPLY=$current ;;
    before) REPLY=$before ;;
    *) return 1 ;;
  esac
}

# Set REPLY to the JSON type a policy's documents must have.
_dev_profile_state_document_type() {
  case $1 in
    vscode-keybindings | vscode-extensions) REPLY=array ;;
    *) REPLY=object ;;
  esac
}

_dev_profile_state_document_valid() {
  local policy=$1 document=$2
  _dev_profile_state_document_type "$policy"
  jq -e --arg type "$REPLY" 'type == $type' "$document" >/dev/null
}

_dev_profile_state_tempdir() {
  local parent=${TMPDIR:-/tmp} directory
  case $parent in
    /*) ;;
    *) return 1 ;;
  esac
  [[ -d $parent && ! -L $parent ]] || return 1
  directory=$(mktemp -d "$parent/dev-profile-state.XXXXXX") || return 1
  chmod 0700 "$directory" || {
    rmdir "$directory" 2>/dev/null || true
    return 1
  }
  REPLY=$directory
}

_dev_profile_state_tempdir_remove() {
  local directory=${1:-} parent=${TMPDIR:-/tmp}
  case $directory in
    "$parent"/dev-profile-state.*) ;;
    *) return 1 ;;
  esac
  [[ -d $directory && ! -L $directory && -O $directory ]] || return 1
  rm -rf -- "$directory"
}

# Keep a text beside the config it was in, once per distinct text. Sets REPLY to
# the copy. mktemp makes it private: these files can hold credentials.
# Args: $1 = file with the text, $2 = live path of the config, $3 = suffix.
_dev_profile_state_keep_text() {
  local text=$1 destination=$2 suffix=$3 copy
  for copy in "$destination.$suffix".*; do
    [[ -f $copy && ! -L $copy ]] || continue
    if _dev_profile_state_files_equal "$text" "$copy"; then
      REPLY=$copy
      return 0
    fi
  done
  REPLY=$(mktemp "$destination.$suffix.XXXXXX") || return 1
  if ! cat "$text" >"$REPLY"; then
    rm -f -- "$REPLY"
    return 1
  fi
}

# Keep the text of a config that cannot be read before a rebuild replaces it:
# it is often a half-finished save with the user's latest changes.
# Args: $1 = copy of the damaged file, $2 = its live path.
_dev_profile_state_keep_damaged() {
  _dev_profile_state_keep_text "$1" "$2" damaged || return 1
  dot_hook_warn "    warning: $2 is damaged; its text is kept in $REPLY, rebuilding"
}

# Print FORMAT for each PATH. macOS always has BSD `stat` at this path; naming
# it saves the GNU spelling that fails first there.
# Args: $1 = GNU format, $2 = BSD format, rest = options and paths
_dev_profile_state_stat() {
  local gnu=$1 bsd=$2
  shift 2
  if [[ $OSTYPE == darwin* ]]; then
    /usr/bin/stat -f "$bsd" "$@" 2>/dev/null && return
  fi
  stat -c "$gnu" "$@" 2>/dev/null || stat -f "$bsd" "$@" 2>/dev/null
}

_dev_profile_state_private_directory() {
  local directory=$1 mode
  [[ -d $directory && ! -L $directory && -O $directory ]] || return 1
  mode=$(_dev_profile_state_stat '%a' '%Lp' "$directory") || return 1
  [[ -n $mode && $mode != *[!0-7]* ]] || return 1
  (((8#$mode & 077) == 0))
}

_dev_profile_state_receipt_safe() {
  _dev_profile_state_private_file_safe "$1"
}

_dev_profile_state_private_file_safe() {
  local file=$1 metadata mode links size
  [[ -f $file && ! -L $file && -O $file && -r $file ]] || return 1
  metadata=$(_dev_profile_state_stat '%a %h %s' '%Lp %l %z' "$file") || return 1
  read -r mode links size <<<"$metadata"
  [[ -n $mode && $mode != *[!0-7]* && $links == 1 && $size =~ ^[0-9]+$ ]] || return 1
  (((8#$mode & 077) == 0 && size <= 8388608))
}

_dev_profile_state_key() {
  printf '%s\n%s\n' "$1" "$2" | git hash-object --stdin
}

_dev_profile_state_single_writer() {
  [[ ${DOT_TEST:-0} == 1 || -n ${DOT_UPDATE_LOCK_TOKEN:-} ]]
}

# Normalize a document to sorted JSON. With a policy as $4, also fail unless
# it has that policy's document type, in the same jq pass as the
# normalization; a mismatch leaves unusable output, like a parse failure.
_dev_profile_state_json() {
  local format=$1 source=$2 output=$3 policy=${4:-} yq_bin
  local -a normalize=(jq -S .)
  if [[ -n $policy ]]; then
    _dev_profile_state_document_type "$policy"
    # shellcheck disable=SC2016 # $type is a jq variable.
    normalize=(jq -S -e --arg type "$REPLY"
      'if type == $type then . else false end')
  fi
  case $format in
    json) "${normalize[@]}" "$source" >"$output" ;;
    jsonc)
      LC_ALL=C awk '
        NR == 1 { sub(/^\357\273\277/, "", $0) }
        { sub(/\r$/, "", $0) }
        !/^[[:space:]]*\/\//
      ' "$source" | "${normalize[@]}" >"$output"
      ;;
    yaml | toml)
      yq_bin=$(_merge_hook_mikefarah_yq) || return 1
      "$yq_bin" eval --input-format "$format" --output-format json '.' \
        "$source" | "${normalize[@]}" >"$output"
      ;;
    *) return 2 ;;
  esac
}

_dev_profile_state_render() {
  local format=$1 source=$2 destination=$3 temporary yq_bin renderer
  mkdir -p "${destination%/*}" || return 1
  temporary=$(mktemp "${destination}.tmp.XXXXXX") || return 1
  chmod 0600 "$temporary" || {
    rm -f "$temporary"
    return 1
  }
  case $format in
    json | jsonc)
      jq --indent 2 --sort-keys . "$source" >"$temporary" || {
        rm -f "$temporary"
        return 1
      }
      ;;
    yaml)
      yq_bin=$(_merge_hook_mikefarah_yq) || {
        rm -f "$temporary"
        return 1
      }
      "$yq_bin" eval --input-format json --output-format yaml '.' \
        "$source" >"$temporary" || {
          rm -f "$temporary"
          return 1
        }
      ;;
    toml)
      renderer=$(_dev_profile_state_toml_renderer) || {
        rm -f "$temporary"
        return 1
      }
      python3 "$renderer" render-json "$source" >"$temporary" || {
        rm -f "$temporary"
        return 1
      }
      ;;
    *)
      rm -f "$temporary"
      return 2
      ;;
  esac
  REPLY=$temporary
}

_dev_profile_state_install() {
  local publisher=$1 source=$2 destination=$3 engine
  case $publisher in
    atomic) mv -f "$source" "$destination" ;;
    verified-in-place)
      _dev_profile_state_engine_path || return 1
      engine=$REPLY
      python3 "$engine" publish-in-place \
        --source "$source" --destination "$destination" || return 1
      rm -f -- "$source"
      ;;
    *) return 2 ;;
  esac
}

_dev_profile_state_publish() {
  local format=$1 source=$2 destination=$3 publisher=${4:-atomic} temporary
  _dev_profile_state_render "$format" "$source" "$destination" || return 1
  temporary=$REPLY
  _dev_profile_state_install "$publisher" "$temporary" "$destination" || {
    rm -f "$temporary"
    return 1
  }
}

_dev_profile_state_empty_document() {
  case $1 in
    vscode-keybindings | vscode-extensions) printf '[]\n' ;;
    *) printf '{}\n' ;;
  esac
}

_dev_profile_state_document_empty() {
  case $1 in
    vscode-keybindings | vscode-extensions)
      jq -e 'type == "array" and length == 0' "$2" >/dev/null
      ;;
    *) jq -e 'type == "object" and length == 0' "$2" >/dev/null ;;
  esac
}

# Validate one recorded extension link. The link itself must sit directly in
# an `extensions` directory; its target only has to be absolute. Retirement
# removes the link solely when it still reads back that exact target and never
# touches the target, while shdeps reports provider roots canonically, so a
# provider reached through a symlink (a moved ~/git or ~/.local) can resolve
# outside HOME.
_dev_profile_state_link_allowed() {
  local path=$1 target=$2 parent name
  [[ $path == /* && $target == /* ]] || return 1
  [[ $path != *$'\n'* && $path != *$'\r'* && $path != *$'\t'* ]] || return 1
  [[ $target != *$'\n'* && $target != *$'\r'* && $target != *$'\t'* ]] || return 1
  parent=${path%/*}
  name=${path##*/}
  [[ ${parent##*/} == extensions && -n $name && $name != . && $name != .. ]]
}

_dev_profile_state_links_valid() {
  local policy=$1 destination=$2 source=$3 path target parent count
  # Validate and count in one pass; most policies record no links, so the
  # listing below is skipped entirely for them.
  count=$(jq -r '
    if type == "array"
      and ((map(.path) | unique | length) == length)
      and all(.[];
        type == "object"
        and ((.path | type) == "string")
        and ((.path | length) > 0)
        and ((.path | test("[[:cntrl:]]")) | not)
        and ((.target | type) == "string")
        and ((.target | length) > 0)
        and ((.target | test("[[:cntrl:]]")) | not)
      )
    then length
    else "invalid"
    end
  ' "$source") || return 1
  [[ $count =~ ^[0-9]+$ ]] || return 1
  ((count > 0)) || return 0
  [[ $policy == vscode-extensions ]] || return 1
  parent=${destination%/*}
  while IFS=$'\t' read -r path target; do
    _dev_profile_state_link_allowed "$path" "$target" || return 1
    [[ $path == "$HOME/"* && ${path%/*} == "$parent" ]] || return 1
  done < <(jq -r '.[] | [.path, .target] | @tsv' "$source")
}

_dev_profile_state_restore_file() {
  local source=$1 destination=$2 mode=$3 publisher=${4:-atomic} temporary
  mkdir -p "${destination%/*}" || return 1
  temporary=$(mktemp "${destination}.tmp.XXXXXX") || return 1
  chmod 0600 "$temporary" || {
    rm -f "$temporary"
    return 1
  }
  if ! cp "$source" "$temporary" || ! chmod "$mode" "$temporary" ||
    ! _dev_profile_state_install "$publisher" "$temporary" "$destination"; then
    rm -f "$temporary"
    return 1
  fi
}

_dev_profile_state_pending_recover() {
  local root=$1 key=$2 policy=$3 format=$4 destination=$5 publisher=$6
  local pending=$root/$key.pending.json original=$root/$key.original
  local original_exists original_mode transaction transaction_dir published keep_live=0
  [[ -e $pending || -L $pending ]] || return 0
  _dev_profile_state_receipt_safe "$pending" || return 1
  _dev_profile_state_publisher_valid "$policy" "$publisher" || return 1
  jq -e --arg policy "$policy" --arg format "$format" \
    --arg path "$destination" --arg publisher "$publisher" '
      type == "object" and .version == 1 and .phase == "updating"
      and .policy == $policy and .format == $format and .path == $path
      and .publisher == $publisher
      and (.original_exists | type == "boolean")
      and (.original_mode | type == "string")
      and (.transaction | type == "string" and length > 0)
      and (.transaction_dir | type == "string" and length > 0)
    ' "$pending" >/dev/null || return 1
  original_exists=$(jq -r .original_exists "$pending") || return 1
  original_mode=$(jq -r .original_mode "$pending") || return 1
  transaction=$(jq -r .transaction "$pending") || return 1
  transaction_dir=$(jq -r .transaction_dir "$pending") || return 1
  if jq -e '.live_untouched == true' "$pending" >/dev/null; then
    # The update stopped before it published anything, so there is nothing to
    # roll back, and the program may have saved its config since.
    [[ $transaction_dir != "${TMPDIR:-/tmp}/dev-profile-state.$transaction" ]] ||
      _dev_profile_state_tempdir_remove "$transaction_dir" || true
    rm -f -- "$pending" && rm -f -- "$original"
    return
  fi
  # Dot gives each hook run a TMPDIR of its own, so after a kill this names a
  # folder of that earlier run. Never remove anything outside today's TMPDIR, but
  # do recover: refusing would block every later update of this config.
  [[ $transaction_dir == "${TMPDIR:-/tmp}/dev-profile-state.$transaction" ]] ||
    transaction_dir=''
  if [[ -f $root/$key.json && ! -L $root/$key.json ]] &&
    _dev_profile_state_receipt_safe "$root/$key.json" &&
    jq -e --arg transaction "$transaction" --arg policy "$policy" \
      --arg format "$format" --arg path "$destination" \
      --arg publisher "$publisher" '
        .version == 1 and .transaction == $transaction
        and .policy == $policy and .format == $format and .path == $path
        and .publisher == $publisher
      ' "$root/$key.json" >/dev/null; then
    if [[ -e $transaction_dir || -L $transaction_dir ]]; then
      _dev_profile_state_tempdir_remove "$transaction_dir" || return 1
    fi
    rm -f -- "$pending" "$original"
    return 0
  fi
  # A link in place of the config is the user's. Leave it; the update itself
  # refuses it later and says so by failing.
  [[ ! -L $destination ]] || keep_live=1
  # The live file may hold neither the text before the update nor the published
  # one: then the program saved its config since, and that must not be lost.
  published=$(jq -r '.published // empty' "$pending") || return 1
  if ((keep_live == 0)) && [[ -s $destination ]] &&
    { [[ $original_exists != true ]] ||
      ! _dev_profile_state_files_equal "$original" "$destination"; } &&
    [[ -z $published ||
      $(git hash-object --no-filters -- "$destination") != "$published" ]]; then
    if [[ $publisher == atomic && -n $published ]]; then
      keep_live=1
    elif [[ ${_DEV_PROFILE_STATE_ACTIVE:-0} != 1 ]]; then
      # It can also be half a file when the publisher writes in place, and not
      # every record says what was published. Go back to the last good text, but
      # keep this one. An update that aborts itself knows it as its own work.
      _dev_profile_state_keep_text "$destination" "$destination" replaced || return 1
      dot_hook_warn "    warning: an update of $destination was interrupted; the earlier text is back, and what was there is kept in $REPLY"
    fi
  fi
  if ((keep_live)); then
    :
  elif [[ $original_exists == true ]]; then
    [[ $original_mode =~ ^[0-7]{3,4}$ ]] || return 1
    _dev_profile_state_private_file_safe "$original" || return 1
    _dev_profile_state_restore_file \
      "$original" "$destination" "$original_mode" "$publisher" || return 1
  else
    [[ $original_mode == '' && ! -e $original && ! -L $original ]] || return 1
    rm -f -- "$destination" || return 1
  fi
  if [[ -e $transaction_dir || -L $transaction_dir ]]; then
    _dev_profile_state_tempdir_remove "$transaction_dir" || return 1
  fi
  rm -f -- "$pending" "$original"
}

_dev_profile_state_pending_write() {
  local pending=$1 policy=$2 format=$3 destination=$4
  local publisher=$5 original_exists=$6 original_mode=$7 transaction=$8
  local transaction_dir=$9 live_untouched=${10} temporary
  temporary=$(mktemp "${pending}.tmp.XXXXXX") || return 1
  chmod 0600 "$temporary" || {
    rm -f "$temporary"
    return 1
  }
  if ! jq -n --sort-keys \
    --arg policy "$policy" --arg format "$format" --arg path "$destination" \
    --arg publisher "$publisher" --arg original_mode "$original_mode" \
    --arg transaction "$transaction" --arg transaction_dir "$transaction_dir" \
    --argjson original_exists "$original_exists" \
    --argjson live_untouched "$live_untouched" \
    '{version: 1, phase: "updating", live_untouched: $live_untouched, policy: $policy, format: $format,
      path: $path, publisher: $publisher, transaction: $transaction,
      transaction_dir: $transaction_dir,
      original_exists: $original_exists,
      original_mode: $original_mode}' >"$temporary" ||
    ! mv -f "$temporary" "$pending"; then
    rm -f "$temporary"
    return 1
  fi
}

_dev_profile_state_receipt_load() {
  local receipt=$1 policy=$2 format=$3 destination=$4 publisher=$5
  local before=$6 applied=$7 links=$8
  _dev_profile_state_policy_format_valid "$policy" "$format" || return 1
  _dev_profile_state_publisher_valid "$policy" "$publisher" || return 1
  _dev_profile_state_receipt_safe "$receipt" || return 1
  # One pass validates the envelope and both document types and reports
  # before_exists; each transaction loads receipts, so separate jq starts for
  # every check dominated this step.
  local before_exists
  _dev_profile_state_document_type "$policy"
  before_exists=$(jq -r --arg policy "$policy" --arg format "$format" \
    --arg path "$destination" --arg publisher "$publisher" --arg type "$REPLY" '
    if type == "object" and .version == 1 and .policy == $policy
      and .format == $format and .path == $path
      and .publisher == $publisher
      and (.before_exists | type == "boolean")
      and has("before") and has("applied") and has("links")
      and (.before | type == $type) and (.applied | type == $type)
    then .before_exists
    else "invalid"
    end
  ' "$receipt") || return 1
  [[ $before_exists == true || $before_exists == false ]] || return 1
  jq -S .before "$receipt" >"$before" || return 1
  jq -S .applied "$receipt" >"$applied" || return 1
  jq -S .links "$receipt" >"$links" || return 1
  _dev_profile_state_links_valid "$policy" "$destination" "$links" || return 1
  REPLY=$before_exists
}

# Print a content fingerprint of the ownership state behind each
# `<policy><TAB><destination>` argument: its receipt blob id and path. Hooks fold this into no-op signatures so a
# receipt rewritten, adopted, or removed outside the hook forces a full
# transaction.
#
# Fails whenever recovery is outstanding (a pending transaction anywhere in
# the root, an interrupted retirement, or a leftover saved original) or the
# root or a receipt fails the safety checks transactions enforce: only a full
# transaction repairs or reports those, so a caller must never skip one. This is a read-only probe and takes
# no single-writer lease.
dev_profile_state_fingerprint() {
  local root pending pair key_dir key artifact index=0 status=0
  local -a key_files=() keys=() artifacts=()
  root=$(_dev_profile_state_root) || return 1
  # Apply the same safety predicates a transaction would, so state it would
  # reject can never match a recorded signature.
  if [[ -e $root || -L $root ]]; then
    _dev_profile_state_private_directory "$root" || return 1
  fi
  [[ ! -e $root/.retiring && ! -L $root/.retiring ]] || return 1
  for pending in "$root"/*.pending.json; do
    [[ ! -e $pending && ! -L $pending ]] || return 1
  done
  (($# > 0)) || return 0

  # Derive every key with one Git process. Hashing a file holding the same
  # bytes that _dev_profile_state_key pipes to `hash-object --stdin` yields
  # the identical blob id; per-pair launches would cost the fast path most of
  # what it saves on hosts with a heavyweight Git wrapper.
  _dev_profile_state_tempdir || return 1
  key_dir=$REPLY
  for pair in "$@"; do
    [[ $pair == *$'\t'* ]] || status=1
    printf '%s\n%s\n' "${pair%%$'\t'*}" "${pair#*$'\t'}" \
      >"$key_dir/$index" || status=1
    key_files+=("$key_dir/$index")
    index=$((index + 1))
  done
  if ((status == 0)); then
    while IFS= read -r key; do
      keys+=("$key")
    done < <(git hash-object --no-filters -- "${key_files[@]}")
  fi
  _dev_profile_state_tempdir_remove "$key_dir" || status=1
  ((status == 0 && ${#keys[@]} == $#)) || return 1

  for key in "${keys[@]}"; do
    [[ $key =~ ^[0-9a-f]{40,64}$ ]] || return 1
    # A saved original outlives only an interrupted transaction, which begin
    # refuses; it is never part of converged state.
    artifact=$root/$key.original
    [[ ! -e $artifact && ! -L $artifact ]] || return 1
    artifact=$root/$key.json
    if [[ -e $artifact || -L $artifact ]]; then
      _dev_profile_state_receipt_safe "$artifact" || return 1
      artifacts+=("$artifact")
    else
      printf 'absent\t%s\n' "$artifact"
    fi
  done
  ((${#artifacts[@]} > 0)) || return 0
  index=0
  while IFS= read -r key; do
    ((index < ${#artifacts[@]})) || return 1
    printf '%s\t%s\n' "$key" "${artifacts[index]}"
    index=$((index + 1))
  done < <(git hash-object --no-filters -- "${artifacts[@]}")
  ((index == ${#artifacts[@]}))
}

dev_profile_state_tracked() {
  local policy=$1 format=$2 destination=$3 publisher=${4:-atomic}
  local root key receipt pending
  [[ $# -ge 3 && $# -le 4 ]] || return 2
  _dev_profile_state_single_writer || return 1
  _dev_profile_state_policy_format_valid "$policy" "$format" || return 1
  _dev_profile_state_publisher_valid "$policy" "$publisher" || return 1
  _dev_profile_state_path_allowed "$policy" "$destination" || return 1
  root=$(_dev_profile_state_root) || return 1
  _dev_profile_state_private_directory "$root" || return 1
  _dev_profile_state_retirement_recover "$root" || return 1
  key=$(_dev_profile_state_key "$policy" "$destination") || return 1
  receipt=$root/$key.json
  pending=$root/$key.pending.json
  [[ ! -e $pending && ! -L $pending ]] || return 1
  _dev_profile_state_receipt_safe "$receipt" || return 1
  jq -e --arg policy "$policy" --arg format "$format" \
    --arg path "$destination" --arg publisher "$publisher" '
      type == "object" and .version == 1 and .policy == $policy
      and .format == $format and .path == $path
      and .publisher == $publisher
      and (.before_exists | type == "boolean")
      and has("before") and has("applied") and has("links")
    ' "$receipt" >/dev/null
}

# MANAGED describes what the managed layers set on their own. Only a config
# without a receipt needs it, to tell those settings from the user's. A caller
# that has to build the document sets the array
# DEV_PROFILE_STATE_MANAGED_BUILDER to a command, which then gets the path of
# MANAGED as its last argument and runs only when the document is needed.
dev_profile_state_begin() {
  # The optional sixth argument selects deferred mode: begin stages the
  # baseline in a temp file without touching the live destination, and the
  # caller publishes its staged final document with
  # dev_profile_state_publish_final before commit. Deferred mode keeps
  # file watchers (VS Code's restart prompt) from ever seeing the
  # managed-stripped intermediate state.
  local policy=$1 format=$2 destination=$3 managed=$4 publisher=${5:-atomic} mode=${6:-immediate}
  local root key receipt pending original_state engine current before applied
  local baseline original managed_json receipt_links transaction_dir transaction temporary
  local original_mode='' current_valid=1
  [[ $# -ge 4 && $# -le 6 ]] || return 2
  _dev_profile_state_single_writer || return 1
  [[ ${_DEV_PROFILE_STATE_ACTIVE:-0} != 1 ]] || return 1
  _dev_profile_state_policy_format_valid "$policy" "$format" || return 2
  _dev_profile_state_publisher_valid "$policy" "$publisher" || return 2
  case $mode in
    immediate) ;;
    deferred) ;;
    *) return 2 ;;
  esac
  _dev_profile_state_path_allowed "$policy" "$destination" || return 1
  command -v jq >/dev/null 2>&1 && command -v git >/dev/null 2>&1 &&
    command -v python3 >/dev/null 2>&1 || return 1
  _dev_profile_state_engine_path || return 1
  engine=$REPLY
  [[ -r $engine ]] || return 1
  root=$(_dev_profile_state_root) || return 1
  if [[ ! -d $root ]]; then
    (umask 077 && mkdir -p "$root") || return 1
  fi
  _dev_profile_state_private_directory "$root" || return 1
  _dev_profile_state_retirement_recover "$root" || return 1
  key=$(_dev_profile_state_key "$policy" "$destination") || return 1
  receipt=$root/$key.json
  pending=$root/$key.pending.json
  original_state=$root/$key.original
  _dev_profile_state_pending_recover \
    "$root" "$key" "$policy" "$format" "$destination" "$publisher" || return 1
  # Without a pending record this is a leftover: the update stopped before it
  # wrote the record, or after it removed it. Refusing it would block every
  # later update of this config.
  rm -f -- "$original_state" || return 1

  _dev_profile_state_tempdir || return 1
  transaction_dir=$REPLY
  transaction=${transaction_dir##*.}
  managed_json=$transaction_dir/managed.json
  current=$transaction_dir/current.json
  before=$transaction_dir/before.json
  applied=$transaction_dir/applied.json
  receipt_links=$transaction_dir/receipt-links.json
  baseline=$transaction_dir/baseline.json
  original=$transaction_dir/original
  # This looks at the receipt after the recovery above, which can remove it.
  if [[ -z ${DEV_PROFILE_STATE_MANAGED_BUILDER[*]-} ]]; then
    _dev_profile_state_json "$format" "$managed" "$managed_json" "$policy" || {
      _dev_profile_state_tempdir_remove "$transaction_dir" || true
      return 1
    }
  elif [[ ! -e $receipt && ! -L $receipt ]]; then
    if ! "${DEV_PROFILE_STATE_MANAGED_BUILDER[@]}" "$managed" ||
      ! _dev_profile_state_json "$format" "$managed" "$managed_json" "$policy"; then
      _dev_profile_state_tempdir_remove "$transaction_dir" || true
      return 1
    fi
  fi

  _DEV_PROFILE_STATE_ORIGINAL_EXISTS=0
  if [[ -e $destination || -L $destination ]]; then
    [[ -f $destination && ! -L $destination ]] || {
      _dev_profile_state_tempdir_remove "$transaction_dir" || true
      return 1
    }
    original_mode=$(_dev_profile_state_stat '%a' '%Lp' "$destination") || {
      _dev_profile_state_tempdir_remove "$transaction_dir" || true
      return 1
    }
    [[ $original_mode =~ ^[0-7]{3,4}$ ]] || {
      _dev_profile_state_tempdir_remove "$transaction_dir" || true
      return 1
    }
    cp "$destination" "$original" || {
      _dev_profile_state_tempdir_remove "$transaction_dir" || true
      return 1
    }
    _DEV_PROFILE_STATE_ORIGINAL_EXISTS=1
    if [[ ! -s $original ]]; then
      # A program that died while saving leaves an empty file. That is damage,
      # not a choice: rebuild it, with the user's settings from the receipt.
      # Refusing it would leave the program without its managed settings.
      current_valid=0
    elif ! _dev_profile_state_json "$format" "$original" "$current" "$policy"; then
      current_valid=0
    fi
  else
    _dev_profile_state_empty_document "$policy" >"$current"
  fi

  # Only Codex is rebuilt, and only after its damaged text is safe. The other
  # programs keep their file until the user repairs it.
  if ((current_valid == 0)) && [[ -s $original ]] &&
    { [[ $policy != codex ]] ||
      ! _dev_profile_state_keep_damaged "$original" "$destination"; }; then
    _dev_profile_state_tempdir_remove "$transaction_dir" || true
    return 1
  fi

  _DEV_PROFILE_STATE_BEFORE_EXISTS=$_DEV_PROFILE_STATE_ORIGINAL_EXISTS
  if [[ -e $receipt || -L $receipt ]]; then
    _dev_profile_state_receipt_load \
      "$receipt" "$policy" "$format" "$destination" "$publisher" \
      "$before" "$applied" "$receipt_links" ||
      {
        _dev_profile_state_tempdir_remove "$transaction_dir" || true
        return 1
      }
    _DEV_PROFILE_STATE_BEFORE_EXISTS=$REPLY
    if [[ $_DEV_PROFILE_STATE_ORIGINAL_EXISTS -eq 0 ]]; then
      _dev_profile_state_empty_document "$policy" >"$baseline"
      _DEV_PROFILE_STATE_BEFORE_EXISTS=false
    elif ((current_valid == 0)); then
      cp "$before" "$baseline" || {
        _dev_profile_state_tempdir_remove "$transaction_dir" || true
        return 1
      }
    elif _dev_profile_state_fast_capture "$before" "$applied" "$current"; then
      cp "$REPLY" "$baseline" || {
        _dev_profile_state_tempdir_remove "$transaction_dir" || true
        return 1
      }
    else
      python3 "$engine" capture --policy "$policy" --before "$before" \
        --applied "$applied" --current "$current" --output "$baseline" ||
        {
          _dev_profile_state_tempdir_remove "$transaction_dir" || true
          return 1
        }
    fi
  else
    if ((current_valid == 0)); then
      _dev_profile_state_empty_document "$policy" >"$baseline"
    else
      python3 "$engine" adopt --policy "$policy" --managed "$managed_json" \
        --current "$current" --output "$baseline" || {
          _dev_profile_state_tempdir_remove "$transaction_dir" || true
          return 1
        }
    fi
    cp "$baseline" "$before" || {
      _dev_profile_state_tempdir_remove "$transaction_dir" || true
      return 1
    }
    if ((current_valid == 0)); then
      _DEV_PROFILE_STATE_BEFORE_EXISTS=false
    elif [[ $_DEV_PROFILE_STATE_ORIGINAL_EXISTS -eq 1 ]] &&
      _dev_profile_state_document_empty "$policy" "$current"; then
      _DEV_PROFILE_STATE_BEFORE_EXISTS=true
    elif _dev_profile_state_document_empty "$policy" "$baseline"; then
      _DEV_PROFILE_STATE_BEFORE_EXISTS=false
    else
      _DEV_PROFILE_STATE_BEFORE_EXISTS=true
    fi
  fi
  # The receipt remembers that there was no config at the first update. Once
  # the user has settings of their own, there is one to keep.
  _dev_profile_state_document_empty "$policy" "$baseline" ||
    _DEV_PROFILE_STATE_BEFORE_EXISTS=true

  if [[ $_DEV_PROFILE_STATE_ORIGINAL_EXISTS -eq 1 ]]; then
    temporary=$(mktemp "${original_state}.tmp.XXXXXX") || {
      _dev_profile_state_tempdir_remove "$transaction_dir" || true
      return 1
    }
    chmod 0600 "$temporary" || {
      rm -f "$temporary"
      _dev_profile_state_tempdir_remove "$transaction_dir" || true
      return 1
    }
    # BusyBox cp replaces the mode of an existing destination with the source
    # mode. Reassert privacy after copying so recovery accepts the staged state
    # consistently across GNU and BusyBox implementations.
    if ! cp "$original" "$temporary" || ! chmod 0600 "$temporary" ||
      ! mv -f "$temporary" "$original_state"; then
      rm -f "$temporary"
      _dev_profile_state_tempdir_remove "$transaction_dir" || true
      return 1
    fi
  fi
  if ! _dev_profile_state_pending_write "$pending" "$policy" "$format" \
    "$destination" "$publisher" \
    "$([[ $_DEV_PROFILE_STATE_ORIGINAL_EXISTS -eq 1 ]] && printf true || printf false)" \
    "$original_mode" "$transaction" "$transaction_dir" \
    "$([[ $mode == deferred ]] && printf true || printf false)"; then
    rm -f -- "$original_state"
    _dev_profile_state_tempdir_remove "$transaction_dir" || true
    return 1
  fi

  # Deferred mode leaves the live destination alone: the caller builds the
  # final document off-live from the staged baseline and publishes it once
  # with dev_profile_state_publish_final, so observers never see the
  # managed-stripped baseline or a deleted file.
  if [[ $mode == immediate ]]; then
    if [[ $_DEV_PROFILE_STATE_BEFORE_EXISTS == true ]]; then
      if ! _dev_profile_state_publish \
        "$format" "$baseline" "$destination" "$publisher"; then
        _dev_profile_state_pending_recover \
          "$root" "$key" "$policy" "$format" "$destination" "$publisher" || true
        _dev_profile_state_tempdir_remove "$transaction_dir" || true
        return 1
      fi
    else
      if ! rm -f -- "$destination"; then
        _dev_profile_state_pending_recover \
          "$root" "$key" "$policy" "$format" "$destination" "$publisher" || true
        _dev_profile_state_tempdir_remove "$transaction_dir" || true
        return 1
      fi
    fi
  fi
  REPLY=$baseline
  _DEV_PROFILE_STATE_POLICY=$policy
  _DEV_PROFILE_STATE_FORMAT=$format
  _DEV_PROFILE_STATE_DESTINATION=$destination
  _DEV_PROFILE_STATE_PUBLISHER=$publisher
  _DEV_PROFILE_STATE_RECEIPT=$receipt
  _DEV_PROFILE_STATE_PENDING=$pending
  _DEV_PROFILE_STATE_ORIGINAL_STATE=$original_state
  _DEV_PROFILE_STATE_BEFORE=$before
  _DEV_PROFILE_STATE_BASELINE=$baseline
  _DEV_PROFILE_STATE_TRANSACTION_DIR=$transaction_dir
  _DEV_PROFILE_STATE_TRANSACTION=$transaction
  _DEV_PROFILE_STATE_LIVE_TOUCHED=1
  [[ $mode == immediate ]] || _DEV_PROFILE_STATE_LIVE_TOUCHED=0
  _DEV_PROFILE_STATE_ACTIVE=1
}

dev_profile_state_abort() {
  [[ ${_DEV_PROFILE_STATE_ACTIVE:-0} == 1 ]] || return 0
  local root key
  root=${_DEV_PROFILE_STATE_RECEIPT%/*}
  key=${_DEV_PROFILE_STATE_RECEIPT##*/}
  key=${key%.json}
  if [[ $_DEV_PROFILE_STATE_LIVE_TOUCHED == 0 ]]; then
    # Nothing was published, so there is nothing to roll back. Restoring the
    # saved original here would undo a change another program made since.
    rm -f -- "$_DEV_PROFILE_STATE_PENDING" || return 1
    rm -f -- "$_DEV_PROFILE_STATE_ORIGINAL_STATE" || return 1
    _dev_profile_state_tempdir_remove "$_DEV_PROFILE_STATE_TRANSACTION_DIR" || true
    _DEV_PROFILE_STATE_ACTIVE=0
    return 0
  fi
  _dev_profile_state_pending_recover "$root" "$key" \
    "$_DEV_PROFILE_STATE_POLICY" "$_DEV_PROFILE_STATE_FORMAT" \
    "$_DEV_PROFILE_STATE_DESTINATION" "$_DEV_PROFILE_STATE_PUBLISHER" || return 1
  _DEV_PROFILE_STATE_ACTIVE=0
}

# When the caller sets DEV_PROFILE_STATE_RECORD_COMMITTED_SUM=1, a successful
# commit leaves DEV_PROFILE_STATE_COMMITTED_SUM holding the Git blob id of the
# exact destination bytes the receipt's `applied` view was derived from.
# Callers that cache convergence record this instead of re-reading the
# destination later, so an external write that lands after the commit can
# never be certified as converged state. Other callers pay nothing extra.
dev_profile_state_commit() {
  DEV_PROFILE_STATE_COMMITTED_SUM=
  [[ ${_DEV_PROFILE_STATE_ACTIVE:-0} == 1 ]] || return 1
  local links=${1:-} applied=$_DEV_PROFILE_STATE_TRANSACTION_DIR/applied.json
  local empty_links=$_DEV_PROFILE_STATE_TRANSACTION_DIR/links.json receipt_tmp
  local committed=$_DEV_PROFILE_STATE_DESTINATION committed_sum=
  local published=$_DEV_PROFILE_STATE_TRANSACTION_DIR/published
  [[ $# -le 1 ]] || return 2
  if [[ -z $links ]]; then
    printf '[]\n' >"$empty_links"
    links=$empty_links
  fi
  _dev_profile_state_links_valid \
    "$_DEV_PROFILE_STATE_POLICY" "$_DEV_PROFILE_STATE_DESTINATION" "$links" ||
    return 1
  if [[ -f $published ]]; then
    # Record what this transaction published, not what is live by now: a
    # setting the program saved since would otherwise count as managed, and
    # the next update would remove it.
    committed=$published
    [[ ${DEV_PROFILE_STATE_RECORD_COMMITTED_SUM:-0} != 1 ]] ||
      committed_sum=$(git hash-object --no-filters -- "$committed") || return 1
  elif [[ ${DEV_PROFILE_STATE_RECORD_COMMITTED_SUM:-0} == 1 ]]; then
    # Snapshot once so the receipt and the reported id describe the same
    # bytes even if another writer replaces the destination meanwhile.
    committed=$_DEV_PROFILE_STATE_TRANSACTION_DIR/committed
    cp -- "$_DEV_PROFILE_STATE_DESTINATION" "$committed" || return 1
    committed_sum=$(git hash-object --no-filters -- "$committed") || return 1
  fi
  _dev_profile_state_json "$_DEV_PROFILE_STATE_FORMAT" \
    "$committed" "$applied" || return 1
  _dev_profile_state_document_valid "$_DEV_PROFILE_STATE_POLICY" "$applied" ||
    return 1
  receipt_tmp=$(mktemp "${_DEV_PROFILE_STATE_PENDING}.tmp.XXXXXX") || return 1
  chmod 0600 "$receipt_tmp" || {
    rm -f "$receipt_tmp"
    return 1
  }
  if ! jq -n --sort-keys \
    --arg policy "$_DEV_PROFILE_STATE_POLICY" \
    --arg format "$_DEV_PROFILE_STATE_FORMAT" \
    --arg path "$_DEV_PROFILE_STATE_DESTINATION" \
    --arg publisher "$_DEV_PROFILE_STATE_PUBLISHER" \
    --arg transaction "$_DEV_PROFILE_STATE_TRANSACTION" \
    --argjson before_exists "$_DEV_PROFILE_STATE_BEFORE_EXISTS" \
    --slurpfile before "$_DEV_PROFILE_STATE_BASELINE" \
    --slurpfile applied "$applied" \
    --slurpfile links "$links" \
    '{version: 1, transaction: $transaction,
      policy: $policy, format: $format, path: $path, publisher: $publisher,
      before_exists: $before_exists, before: $before[0], applied: $applied[0],
      links: $links[0]}' \
    >"$receipt_tmp"; then
    rm -f "$receipt_tmp"
    return 1
  fi
  if ! mv -f "$receipt_tmp" "$_DEV_PROFILE_STATE_RECEIPT"; then
    rm -f "$receipt_tmp"
    return 1
  fi
  rm -f -- "$_DEV_PROFILE_STATE_PENDING" "$_DEV_PROFILE_STATE_ORIGINAL_STATE"
  _dev_profile_state_tempdir_remove "$_DEV_PROFILE_STATE_TRANSACTION_DIR" || true
  _DEV_PROFILE_STATE_ACTIVE=0
  # shellcheck disable=SC2034 # Public result read by callers after commit.
  DEV_PROFILE_STATE_COMMITTED_SUM=$committed_sum
}

# Publish a caller-staged final document to the live destination of the
# active transaction, writing only when the bytes differ. Deferred-mode
# callers stage their merged result off-live (seeded from the begin REPLY
# baseline) and call this before commit, so observers see at most one
# atomic update instead of the managed-stripped intermediate state. The
# staged source must be in the destination's own format; it may be consumed.
# Returns 3, with the live file untouched, when another program changed the
# destination after begin read it: publishing would drop that change.
dev_profile_state_publish_final() {
  [[ $# -eq 1 ]] || return 2
  [[ ${_DEV_PROFILE_STATE_ACTIVE:-0} == 1 ]] || return 1
  local source=$1 destination=$_DEV_PROFILE_STATE_DESTINATION equal_rc
  local original=$_DEV_PROFILE_STATE_ORIGINAL_STATE staged
  local document=$_DEV_PROFILE_STATE_TRANSACTION_DIR/final.json
  local published=$_DEV_PROFILE_STATE_TRANSACTION_DIR/published published_sum=''
  [[ -f $source && ! -L $source ]] || return 1
  [[ $source -ef $destination ]] && return 1
  case $_DEV_PROFILE_STATE_FORMAT in
    json | jsonc)
      _dev_profile_state_document_valid "$_DEV_PROFILE_STATE_POLICY" "$source" ||
        return 1
      ;;
    toml | yaml)
      _dev_profile_state_json "$_DEV_PROFILE_STATE_FORMAT" "$source" "$document" \
        "$_DEV_PROFILE_STATE_POLICY" || return 1
      ;;
    *) return 2 ;;
  esac
  cp "$source" "$published" || return 1
  if [[ -e $destination || -L $destination ]]; then
    # Re-check the destination shape: it may have changed since begin, and
    # installing over a symlink or directory would follow or nest instead
    # of replacing the live file.
    [[ -f $destination && ! -L $destination ]] || return 1
    # Refuse to publish blindly when the comparison itself errors: a failed
    # comparison fails the transaction (rollback on next begin) rather than
    # clobbering the live file.
    equal_rc=0
    _dev_profile_state_files_equal "$source" "$destination" || equal_rc=$?
    ((equal_rc == 0)) && return 0
    ((equal_rc == 1)) || return 1
  fi
  mkdir -p "${destination%/*}" || return 1
  chmod 0600 "$source" || return 1
  staged=$source
  if [[ $_DEV_PROFILE_STATE_PUBLISHER == atomic ]]; then
    # Copy next to the destination first. The source is often on another
    # filesystem, where `mv` writes in place and a reader can see a partial
    # file.
    staged=$(mktemp "${destination}.tmp.XXXXXX") || return 1
    if ! cp "$source" "$staged" || ! chmod 0600 "$staged"; then
      rm -f "$staged"
      return 1
    fi
  fi
  if [[ $_DEV_PROFILE_STATE_LIVE_TOUCHED == 0 ]]; then
    # From here on, recovery after a kill must roll the live file back. The
    # checksum tells it whether the program has saved the file since.
    if ! published_sum=$(git hash-object --no-filters -- "$published"); then
      [[ $staged == "$source" ]] || rm -f "$staged"
      return 1
    fi
    if ! jq --arg published "$published_sum" \
      '.live_untouched = false | .published = $published' \
      "$_DEV_PROFILE_STATE_PENDING" \
      >"$published.pending" || ! chmod 0600 "$published.pending" ||
      ! cp "$published.pending" "$_DEV_PROFILE_STATE_PENDING.tmp.live" ||
      ! chmod 0600 "$_DEV_PROFILE_STATE_PENDING.tmp.live" ||
      ! mv -f "$_DEV_PROFILE_STATE_PENDING.tmp.live" \
        "$_DEV_PROFILE_STATE_PENDING"; then
      rm -f "$_DEV_PROFILE_STATE_PENDING.tmp.live"
      [[ $staged == "$source" ]] || rm -f "$staged"
      return 1
    fi
    # Last look before the rename. Only a write in the instant between the two
    # can still be lost; closing that would take a lock the program honors.
    equal_rc=0
    if [[ $_DEV_PROFILE_STATE_ORIGINAL_EXISTS -eq 1 ]]; then
      [[ -f $destination ]] &&
        _dev_profile_state_files_equal "$original" "$destination" || equal_rc=$?
    elif [[ -e $destination || -L $destination ]]; then
      equal_rc=1
    fi
    if ((equal_rc != 0)); then
      rm -f "$staged"
      ((equal_rc == 1)) || return 1
      [[ ${_dev_profile_state_retries:-0} == 1 ]] ||
        dot_hook_warn "    warning: $destination changed during the update — left for the next one"
      return 3
    fi
  fi
  _DEV_PROFILE_STATE_LIVE_TOUCHED=1
  _dev_profile_state_install \
    "$_DEV_PROFILE_STATE_PUBLISHER" "$staged" "$destination" || {
      rm -f "$staged"
      return 1
    }
}

# Apply one managed JSON layer to a file that is being built, like Dot's
# `dot_json_layer`, which skips a layer that it cannot merge. Here the settings
# of a skipped layer would count as removed and disappear from the live config,
# so fail instead, and the last good config stays.
#
# Args: $1 = display label, $2 = layer, $3 = file to change, $4 = jq filter over
#   $s[0] (the layer) and $d[0] (the file).
dev_profile_state_json_layer() {
  [[ $# -eq 4 ]] || return 2
  local -a against=(--argjson d '[{}]')
  [[ ! -s $3 ]] || against=(--slurpfile d "$3")
  if ! jq -n --slurpfile s "$2" "${against[@]}" "$4" >/dev/null; then
    dot_hook_warn "    warning: cannot merge $2 into the $1; they are left as they are"
    return 1
  fi
  dot_json_layer "$@"
}

# Converge one live config in a single visible step.
#
# A running program reloads its config at any moment, and an agent that reads
# one without its guard hooks runs unguarded. So the live file must never hold
# a partial result: this stages the user's own settings beside it, lets the
# caller rebuild the managed part there, and publishes the finished document
# with one rename. If the program writes its config meanwhile, start over from
# the new content.
#
# Args: $1 = policy, $2 = format, $3 = destination, $4 = managed document,
#   rest = builder command, called with the staged path as its last argument.
#   That path does not exist when the user has no settings of their own.
# Returns: 0 when the destination is current; 1 with the destination
#   unchanged when the builder or the transaction fails.
dev_profile_state_converge() {
  local policy=$1 format=$2 destination=$3 managed=$4
  local work publish_rc baseline _dev_profile_state_retries=1
  [[ $# -ge 5 ]] || return 2
  shift 4
  for _ in 1 2 3; do
    dev_profile_state_begin \
      "$policy" "$format" "$destination" "$managed" atomic deferred || return 1
    baseline=$REPLY
    work=$_DEV_PROFILE_STATE_TRANSACTION_DIR/work
    publish_rc=0
    if ! _dev_profile_state_document_empty "$policy" "$baseline" &&
      ! _dev_profile_state_publish "$format" "$baseline" "$work"; then
      publish_rc=1
    elif ! "$@" "$work"; then
      publish_rc=1
    else
      dev_profile_state_publish_final "$work" || publish_rc=$?
    fi
    if ((publish_rc == 0)) && dev_profile_state_commit ""; then
      return 0
    fi
    dev_profile_state_abort || return 1
    ((publish_rc == 3)) || return 1
  done
  dot_hook_warn "    warning: $destination keeps changing — left as it is"
  return 1
}

# Skip a merge that cannot change anything.
#
# A transaction takes about 150 programs to prove that a config is current, and
# nearly every update finds it so. This runs MERGE, and once a run has changed
# nothing and said nothing, it records everything that run depended on. A later
# update that finds the record still true is done.
#
# Record: checksums of the live config, its receipt, every INPUT, the calling
# hook, all merge libraries, Dot's hook runtime, and the user's jq library; the
# owner, mode, and link count of the live config, which some merges reset; and
# the versions of Bash, jq, yq, and Python. So a config or receipt that somebody
# edited always gets the full merge, which repairs it.
# Not recorded: a merge that failed, warned, or changed the config, and a config
# that another program replaced meanwhile. `dot update -f` always merges.
# The record is only a cache: without it, or with a damaged one, the merge runs.
#
# Args: $1 = policy, $2 = format, $3 = destination, $4 = MERGE, a function that
#   ends with a commit for this destination, rest = its input files. An empty
#   input stands for one that could not be found; then nothing is skipped.
#   MERGE runs where errexit has no effect, so it checks each step itself. It
#   must not call `wait` without arguments, which would wait for `tee` below.
# Returns: 0 without running MERGE, or its status.
dev_profile_state_unless_current() {
  local policy=$1 format=$2 destination=$3 merge=$4 hook=${BASH_SOURCE[1]}
  local record known='' before after messages shown shown_pid silent=0 status=0
  local waited
  # shellcheck disable=SC2034 # Read by dev_profile_state_commit via scope.
  local DEV_PROFILE_STATE_RECORD_COMMITTED_SUM=1
  [[ $# -ge 4 ]] || return 2
  shift 4
  if ! _dev_profile_state_single_writer || ! command -v tee >/dev/null ||
    ! _dev_profile_state_record_path "$policy"; then
    "$merge"
    return
  fi
  record=$REPLY
  before=''
  if [[ -f $record && ! -L $record ]]; then
    # Bash itself warns about a damaged record with a null byte.
    { known=$(cat "$record") || known=''; } 2>/dev/null
  fi
  if _dev_profile_state_dependencies "$known" \
    "$policy" "$format" "$destination" "$hook" "$@"; then
    before=$REPLY
    [[ $known != "$before" || ${DOT_FORCE:-0} == 1 ]] || return 0
  fi

  # Only a silent merge may be skipped later: the message has to come again. Pass
  # messages on at once, so that they also appear when the merge is killed.
  _dev_profile_state_tempdir || return 1
  messages=$REPLY
  exec {shown}> >(exec tee -- "$messages/messages" >&2)
  shown_pid=$!
  # Without the descriptor's own number: a program that the merge leaves behind
  # would keep it.
  eval '"$merge" 2>&'"$shown $shown>&-" || status=$?
  exec {shown}>&-
  # `tee` ends at once, unless such a program still holds the merge's stderr. It
  # may run for days, so do not wait for it: the run is not known to be silent.
  for waited in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$shown_pid" 2>/dev/null || break
    # Without fractions of a second there is no waiting, and no record.
    sleep "0.$waited" 2>/dev/null || break
  done
  # Bash before 4.4 cannot ask how it ended; then nothing is recorded either.
  if ! kill -0 "$shown_pid" 2>/dev/null && wait "$shown_pid" 2>/dev/null &&
    [[ ! -s $messages/messages ]]; then
    silent=1
  fi
  after=''
  if ((status == 0 && silent)) && [[ -n $before ]] &&
    _dev_profile_state_dependencies "$before" \
      "$policy" "$format" "$destination" "$hook" "$@" &&
    [[ -n ${DEV_PROFILE_STATE_COMMITTED_SUM:-} &&
      $(git hash-object --no-filters -- "$destination") == "$DEV_PROFILE_STATE_COMMITTED_SUM" ]]; then
    after=$REPLY
  fi
  _dev_profile_state_tempdir_remove "$messages" || true
  # Each transaction writes a new receipt, so compare all but that line.
  if [[ -z $after || $(_dev_profile_state_without_receipt "$before") != "$(_dev_profile_state_without_receipt "$after")" ]]; then
    rm -f -- "$record" 2>/dev/null || true
  elif [[ ! -d $record ]] && known=$(mktemp "$record.XXXXXX" 2>/dev/null); then
    if ! printf '%s\n' "$after" >"$known" ||
      ! mv -f -- "$known" "$record"; then
      rm -f -- "$known" || true
    fi 2>/dev/null
  fi
  return "$status"
}

# Set REPLY to the record file of POLICY, in a directory that exists.
_dev_profile_state_record_path() {
  local cache=${XDG_CACHE_HOME:-}
  [[ $cache == /* ]] || cache=$HOME/.cache
  cache=$cache/dot
  [[ -d $cache ]] || mkdir -p -- "$cache" 2>/dev/null || return 1
  REPLY=$cache/merge-$1-current-v1
}

_dev_profile_state_without_receipt() {
  local line root
  root=$(_dev_profile_state_root) || return 1
  while IFS= read -r line; do
    [[ $line == *' '"$root"/* ]] || printf '%s\n' "$line"
  done <<<"$1"
}

# Set REPLY to the state that a merge depends on, or fail when it needs a full
# transaction in any case: an interrupted one is waiting, or a file is missing or
# is not the plain private file that a transaction accepts.
# Args: $1 = a record of this config, whose first line saves deriving the receipt
#   name again, or nothing; $2..$5 = policy, format, destination, and hook; rest =
#   input files.
_dev_profile_state_dependencies() {
  local known=${1%%$'\n'*} policy=$2 format=$3 destination=$4 hook=$5
  local root key receipt file sums tools identity library=${BASH_SOURCE[0]%/*}
  local -a files=() hashes=()
  shift 5
  identity=$policy$'\t'$format$'\t'$destination
  # Dot refuses an engine that others can write; the merge has to report that.
  _dev_profile_state_engine_path || return 1
  root=$(_dev_profile_state_root) || return 1
  _dev_profile_state_private_directory "$root" || return 1
  [[ ! -e $root/.retiring && ! -L $root/.retiring ]] || return 1
  key=${known#"$identity"$'\t'}
  key=${key%%$'\t'*}
  [[ $key =~ ^[0-9a-f]{40,64}$ ]] ||
    key=$(_dev_profile_state_key "$policy" "$destination") || return 1
  receipt=$root/$key.json
  for file in "$root/$key.pending.json" "$root/$key.original"; do
    [[ ! -e $file && ! -L $file ]] || return 1
  done
  _dev_profile_state_receipt_safe "$receipt" || return 1
  [[ ! -L $destination ]] || return 1
  files=("$destination" "$receipt" "$hook" "$@" "$library"/*.sh "$library"/*.py)
  for file in ${DOT_SOURCE_ROOT:+"$DOT_SOURCE_ROOT"/lib/dot/public/*.sh} \
    ${DOT_SOURCE_ROOT:+"$DOT_SOURCE_ROOT"/lib/dot/public/hook-runtime-v1/*.sh}; do
    [[ ! -f $file ]] || files+=("$file")
  done
  for file in "${files[@]}"; do
    [[ -f $file && -r $file ]] || return 1
  done
  # jq loads this library by itself, from a file or from a directory.
  [[ ! -d $HOME/.jq ]] || return 1
  [[ ! -e $HOME/.jq && ! -L $HOME/.jq ]] || files+=("$HOME/.jq")
  sums=$(git hash-object --no-filters -- "${files[@]}" 2>/dev/null) || return 1
  mapfile -t hashes <<<"$sums"
  ((${#hashes[@]} == ${#files[@]})) || return 1
  sums=''
  for file in "${!files[@]}"; do
    sums+="${hashes[file]} ${files[file]}"$'\n'
  done
  files=()
  tools=$BASH_VERSION$'\n'
  # _merge_hook_mikefarah_yq falls back to the yq below HOME.
  for file in jq yq python3 "$HOME/.local/bin/yq"; do
    file=$(command -v "$file" 2>/dev/null) || continue
    [[ $file == /* ]] || return 1
    files+=("$file")
    # A shim stays the same file when the version behind it changes.
    tools+=$file' '$("$file" --version 2>&1)$'\n' || return 1
  done
  ((${#files[@]} > 0)) || return 1
  tools+=$(_dev_profile_state_stat '%n %a %h %s %Y' '%N %Lp %l %z %m' \
    -L "${files[@]}") || return 1
  file=$(_dev_profile_state_stat '%u %a %h' '%u %Lp %l' "$destination") || return 1
  REPLY=$identity$'\t'$key$'\t'$file$'\n'$sums$tools
}

_dev_profile_state_recover_all_pending() {
  local root=$1 pending base key policy format destination publisher
  local nullglob_was_set=0
  local -a pending_files=()
  shopt -q nullglob && nullglob_was_set=1
  shopt -s nullglob
  pending_files=("$root"/*.pending.json)
  ((nullglob_was_set == 1)) || shopt -u nullglob
  for pending in "${pending_files[@]}"; do
    base=${pending##*/}
    [[ $base =~ ^([0-9a-f]{40})\.pending\.json$ ]] || return 1
    key=${BASH_REMATCH[1]}
    _dev_profile_state_receipt_safe "$pending" || return 1
    policy=$(jq -r .policy "$pending") || return 1
    format=$(jq -r .format "$pending") || return 1
    destination=$(jq -r .path "$pending") || return 1
    publisher=$(jq -r .publisher "$pending") || return 1
    _dev_profile_state_policy_format_valid "$policy" "$format" || return 1
    _dev_profile_state_publisher_valid "$policy" "$publisher" || return 1
    _dev_profile_state_path_allowed "$policy" "$destination" || return 1
    [[ $key == "$(_dev_profile_state_key "$policy" "$destination")" ]] ||
      return 1
    _dev_profile_state_pending_recover \
      "$root" "$key" "$policy" "$format" "$destination" "$publisher" || return 1
  done
}

_dev_profile_state_retirement_dir_clear() {
  local directory=$1 entry links
  local nullglob_was_set=0
  local -a entries=()
  [[ -e $directory || -L $directory ]] || return 0
  _dev_profile_state_private_directory "$directory" || return 1
  shopt -q nullglob && nullglob_was_set=1
  shopt -s nullglob
  entries=("$directory"/*)
  ((nullglob_was_set == 1)) || shopt -u nullglob
  for entry in "${entries[@]}"; do
    [[ -f $entry && ! -L $entry && -O $entry ]] || return 1
    links=$(stat -c '%h' "$entry" 2>/dev/null || stat -f '%l' "$entry") ||
      return 1
    [[ $links == 1 ]] || return 1
    rm -f -- "$entry" || return 1
  done
  rmdir "$directory"
}

_dev_profile_state_retirement_manifest_update() {
  local manifest=$1 phase=$2 temporary
  temporary=$(mktemp "${manifest}.tmp.XXXXXX") || return 1
  chmod 0600 "$temporary" || {
    rm -f -- "$temporary"
    return 1
  }
  if ! jq --arg phase "$phase" '.phase = $phase' "$manifest" >"$temporary" ||
    ! mv -f -- "$temporary" "$manifest"; then
    rm -f -- "$temporary"
    return 1
  fi
}

_dev_profile_state_retirement_link_paths_valid() {
  local path=$1 target=$2 quarantine=$3 parent quarantine_dir
  _dev_profile_state_link_allowed "$path" "$target" || return 1
  [[ $path == "$HOME/"* ]] || return 1
  parent=${path%/*}
  quarantine_dir=${quarantine%/*}
  [[ ${quarantine_dir%/*} == "$parent" ]] || return 1
  [[ ${quarantine_dir##*/} == .dot-profile-retire.* ]]
}

_dev_profile_state_retirement_recover() {
  local root=$1 manifest phase
  local directory=$root/.retiring
  local policy path publisher operation mode backup expected target quarantine receipt
  local status=0
  [[ -e $directory || -L $directory ]] || return 0
  _dev_profile_state_private_directory "$directory" || return 1
  manifest=$directory/manifest.json
  if [[ ! -e $manifest && ! -L $manifest ]]; then
    _dev_profile_state_retirement_dir_clear "$directory"
    return
  fi
  _dev_profile_state_private_file_safe "$manifest" || return 1
  jq -e '
    type == "object" and .version == 1
    and (.phase == "publishing" or .phase == "committed")
    and (.configs | type == "array")
    and (.links | type == "array")
    and (.receipts | type == "array")
  ' "$manifest" >/dev/null || return 1
  phase=$(jq -r .phase "$manifest") || return 1

  if [[ $phase == publishing ]]; then
    while IFS=$'\t' read -r policy path publisher operation mode backup expected; do
      _dev_profile_state_path_allowed "$policy" "$path" || return 1
      _dev_profile_state_publisher_valid "$policy" "$publisher" || return 1
      case $operation in
        none) continue ;;
        delete | replace) ;;
        *) return 1 ;;
      esac
      [[ $mode =~ ^[0-7]{3,4}$ ]] || return 1
      _dev_profile_state_private_file_safe "$backup" || return 1
      if [[ -f $path && ! -L $path ]] &&
        _dev_profile_state_files_equal "$path" "$backup"; then
        continue
      fi
      if [[ $operation == replace ]]; then
        _dev_profile_state_private_file_safe "$expected" || return 1
        [[ -f $path && ! -L $path ]] &&
          _dev_profile_state_files_equal "$path" "$expected" ||
          return 1
      else
        [[ ! -e $path && ! -L $path ]] || return 1
      fi
      _dev_profile_state_restore_file "$backup" "$path" "$mode" "$publisher" ||
        return 1
    done < <(jq -r '.configs | reverse[] |
      [.policy, .path, .publisher, .operation, .mode, .backup, .expected] | @tsv' \
      "$manifest")

    while IFS=$'\t' read -r path target quarantine; do
      _dev_profile_state_retirement_link_paths_valid \
        "$path" "$target" "$quarantine" || return 1
      if [[ -e $quarantine || -L $quarantine ]]; then
        [[ ! -e $path && ! -L $path ]] || return 1
        mv -- "$quarantine" "$path" || return 1
        rmdir "${quarantine%/*}" || return 1
      elif [[ -L $path && $(readlink "$path") == "$target" ]]; then
        continue
      elif [[ ! -e $path && ! -L $path ]]; then
        return 1
      else
        return 1
      fi
    done < <(jq -r '.links[] | [.path, .target, .quarantine] | @tsv' "$manifest")
    _dev_profile_state_retirement_dir_clear "$directory"
    return
  fi

  # A committed journal means live configuration is already retired. Only
  # finish deleting quarantined managed links and the now-inert receipts.
  while IFS=$'\t' read -r path target quarantine; do
    _dev_profile_state_retirement_link_paths_valid \
      "$path" "$target" "$quarantine" || return 1
    if [[ -e $quarantine || -L $quarantine ]]; then
      [[ -L $quarantine && $(readlink "$quarantine") == "$target" ]] || return 1
      rm -f -- "$quarantine" || status=1
      rmdir "${quarantine%/*}" 2>/dev/null || status=1
    fi
  done < <(jq -r '.links[] | [.path, .target, .quarantine] | @tsv' "$manifest")
  while IFS= read -r receipt; do
    [[ ${receipt%/*} == "$root" &&
      ${receipt##*/} =~ ^[0-9a-f]{40}\.json$ ]] || return 1
    if [[ -e $receipt || -L $receipt ]]; then
      _dev_profile_state_receipt_safe "$receipt" || return 1
      rm -f -- "$receipt" || status=1
    fi
  done < <(jq -r '.receipts[]' "$manifest")
  ((status == 0)) || return 1
  _dev_profile_state_retirement_dir_clear "$directory"
}

dev_profile_state_retire_all() {
  local root receipt policy format destination publisher before applied links current output key
  local before_exists expected backup mode index rollback_index nullglob_was_set=0
  local link_path link_target link_index quarantine quarantine_dir retired_dir
  local configs_log links_log receipts_log manifest manifest_tmp
  local publish_status=0 rollback_status=0
  local -a receipts=() policies=() destinations=() expected_files=() backups=()
  local -a operations=() publishers=() modes=() changed=()
  local -a link_paths=() link_targets=() link_operations=() link_quarantines=()
  local -A seen_destinations=() seen_links=()
  _dev_profile_state_single_writer || return 1
  root=$(_dev_profile_state_root) || return 1
  [[ -e $root || -L $root ]] || return 0
  _dev_profile_state_private_directory "$root" || return 1
  _dev_profile_state_retirement_recover "$root" || return 1
  _dev_profile_state_recover_all_pending "$root" || return 1
  shopt -q nullglob && nullglob_was_set=1
  shopt -s nullglob
  receipts=("$root"/*.json)
  ((nullglob_was_set == 1)) || shopt -u nullglob
  ((${#receipts[@]} > 0)) || return 0

  retired_dir=$root/.retiring
  (umask 077 && mkdir "$retired_dir") || return 1
  configs_log=$retired_dir/configs.jsonl
  links_log=$retired_dir/links.jsonl
  receipts_log=$retired_dir/receipts.jsonl
  manifest=$retired_dir/manifest.json
  : >"$configs_log"
  : >"$links_log"
  : >"$receipts_log"
  chmod 0600 "$configs_log" "$links_log" "$receipts_log" || {
    _dev_profile_state_retirement_dir_clear "$retired_dir" || true
    return 1
  }

  # Compute and render every replacement before changing any destination. A
  # downgrade can touch several independent applications, so a late conflict
  # or renderer failure must leave the entire active profile intact.
  for receipt in "${receipts[@]}"; do
    [[ ${receipt##*/} =~ ^[0-9a-f]{40}\.json$ ]] || {
      publish_status=1
      break
    }
    _dev_profile_state_receipt_safe "$receipt" || publish_status=1
    ((publish_status == 0)) || break
    policy=$(jq -r .policy "$receipt") || publish_status=1
    format=$(jq -r .format "$receipt") || publish_status=1
    destination=$(jq -r .path "$receipt") || publish_status=1
    publisher=$(jq -r .publisher "$receipt") || publish_status=1
    ((publish_status == 0)) || break
    case $format in json | jsonc | yaml | toml) ;; *)
      publish_status=1
      break
      ;;
    esac
    _dev_profile_state_publisher_valid "$policy" "$publisher" || {
      publish_status=1
      break
    }
    _dev_profile_state_path_allowed "$policy" "$destination" || {
      publish_status=1
      break
    }
    key=$(_dev_profile_state_key "$policy" "$destination") || {
      publish_status=1
      break
    }
    [[ $receipt == "$root/$key.json" ]] || {
      publish_status=1
      break
    }
    [[ -z ${seen_destinations[$destination]+x} ]] || {
      publish_status=1
      break
    }
    seen_destinations[$destination]=1
    policies+=("$policy")
    destinations+=("$destination")
    publishers+=("$publisher")
    changed+=(0)
    index=$((${#destinations[@]} - 1))
    before=$retired_dir/config-$index.before
    applied=$retired_dir/config-$index.applied-receipt
    links=$retired_dir/config-$index.links
    _dev_profile_state_receipt_load \
      "$receipt" "$policy" "$format" "$destination" "$publisher" \
      "$before" "$applied" "$links" ||
      publish_status=1
    ((publish_status == 0)) || break
    before_exists=$REPLY
    while IFS=$'\t' read -r link_path link_target; do
      [[ -z ${seen_links[$link_path]+x} ]] || {
        publish_status=1
        break
      }
      seen_links[$link_path]=1
      link_paths+=("$link_path")
      link_targets+=("$link_target")
      if [[ -L $link_path && $(readlink "$link_path") == "$link_target" ]]; then
        link_operations+=(delete)
        quarantine_dir=${link_path%/*}/.dot-profile-retire.$key-${#link_paths[@]}
        [[ ! -e $quarantine_dir && ! -L $quarantine_dir ]] || {
          publish_status=1
          break
        }
        link_quarantines+=("$quarantine_dir/${link_path##*/}")
      else
        link_operations+=(none)
        link_quarantines+=("")
      fi
    done < <(jq -r '.[] | [.path, .target] | @tsv' "$links")
    ((publish_status == 0)) || break
    if [[ ! -e $destination && ! -L $destination ]]; then
      operations+=(none)
      expected_files+=("")
      backups+=("")
      modes+=("")
      continue
    fi
    [[ -f $destination && ! -L $destination ]] || {
      publish_status=1
      break
    }
    current=$retired_dir/config-$index.current
    output=$retired_dir/config-$index.output
    _dev_profile_state_json "$format" "$destination" "$current" ||
      publish_status=1
    ((publish_status == 0)) || break
    python3 "$(_dev_profile_state_engine)" reverse --policy "$policy" \
      --before "$before" --applied "$applied" --current "$current" \
      --output "$output" || publish_status=1
    ((publish_status == 0)) || break
    mode=$(stat -c '%a' "$destination" 2>/dev/null ||
      stat -f '%Lp' "$destination") || {
        publish_status=1
        break
      }
    [[ $mode =~ ^[0-7]{3,4}$ ]] || {
      publish_status=1
      break
    }
    backup=$retired_dir/config-$index.backup
    backups+=("$backup")
    if ! cp -- "$destination" "$backup" || ! chmod 0600 "$backup"; then
      publish_status=1
      break
    fi
    modes+=("$mode")
    if [[ $before_exists == false ]] &&
      _dev_profile_state_document_empty "$policy" "$output"; then
      operations+=(delete)
      expected_files+=("")
    else
      expected=$retired_dir/config-$index.expected
      _dev_profile_state_render "$format" "$output" "$expected" || {
        publish_status=1
        break
      }
      operations+=(replace)
      expected_files+=("$REPLY")
    fi
  done

  if ((publish_status != 0)); then
    _dev_profile_state_retirement_dir_clear "$retired_dir" || true
    return 1
  fi

  for index in "${!destinations[@]}"; do
    jq -cn \
      --arg policy "${policies[index]}" \
      --arg path "${destinations[index]}" \
      --arg publisher "${publishers[index]}" \
      --arg operation "${operations[index]}" \
      --arg mode "${modes[index]}" \
      --arg backup "${backups[index]}" \
      --arg expected "${expected_files[index]}" \
      '{policy: $policy, path: $path, publisher: $publisher,
        operation: $operation, mode: $mode, backup: $backup,
        expected: $expected}' >>"$configs_log" || publish_status=1
  done
  for link_index in "${!link_paths[@]}"; do
    [[ ${link_operations[link_index]} == delete ]] || continue
    jq -cn --arg path "${link_paths[link_index]}" \
      --arg target "${link_targets[link_index]}" \
      --arg quarantine "${link_quarantines[link_index]}" \
      '{path: $path, target: $target, quarantine: $quarantine}' \
      >>"$links_log" || publish_status=1
  done
  for receipt in "${receipts[@]}"; do
    jq -cn --arg path "$receipt" '$path' >>"$receipts_log" || publish_status=1
  done
  manifest_tmp=$retired_dir/manifest.tmp
  if ! jq -n --sort-keys --slurpfile configs "$configs_log" \
    --slurpfile links "$links_log" --slurpfile receipts "$receipts_log" \
    '{version: 1, phase: "publishing", configs: $configs,
      links: $links, receipts: $receipts}' >"$manifest_tmp" ||
    ! chmod 0600 "$manifest_tmp" || ! mv -f -- "$manifest_tmp" "$manifest"; then
    publish_status=1
  fi
  if ((publish_status != 0)); then
    _dev_profile_state_retirement_dir_clear "$retired_dir" || true
    return 1
  fi

  for index in "${!destinations[@]}"; do
    case ${operations[index]} in
      none) ;;
      delete)
        if rm -f -- "${destinations[index]}"; then
          changed[index]=1
        else
          publish_status=1
        fi
        ;;
      replace)
        if _dev_profile_state_restore_file "${expected_files[index]}" \
          "${destinations[index]}" "${modes[index]}" \
          "${publishers[index]}"; then
          changed[index]=1
        else
          publish_status=1
        fi
        ;;
    esac
    ((publish_status == 0)) || break
  done

  if ((publish_status == 0)); then
    for link_index in "${!link_paths[@]}"; do
      [[ ${link_operations[link_index]} == delete ]] || continue
      link_path=${link_paths[link_index]}
      link_target=${link_targets[link_index]}
      quarantine=${link_quarantines[link_index]}
      quarantine_dir=${quarantine%/*}
      mkdir "$quarantine_dir" || {
        publish_status=1
        break
      }
      # Rename first, then inspect the exact directory entry moved. This avoids
      # a check-then-unlink race that could otherwise delete a replacement file.
      if ! mv -- "$link_path" "$quarantine" 2>/dev/null; then
        rmdir "$quarantine_dir" 2>/dev/null || true
        if [[ ! -e $link_path && ! -L $link_path ]]; then
          continue
        fi
        publish_status=1
        break
      fi
      link_quarantines[link_index]=$quarantine
      if [[ ! -L $quarantine || $(readlink "$quarantine") != "$link_target" ]]; then
        if [[ ! -e $link_path && ! -L $link_path ]] &&
          mv -- "$quarantine" "$link_path"; then
          link_quarantines[link_index]=
          rmdir "$quarantine_dir" 2>/dev/null || true
          publish_status=1
          break
        fi
        publish_status=1
        break
      fi
    done
  fi

  if ((publish_status == 0)); then
    _dev_profile_state_retirement_manifest_update "$manifest" committed ||
      publish_status=1
  fi

  if ((publish_status != 0)); then
    # Restore managed links before their registry/configuration. This keeps a
    # failed downgrade from leaving a registry entry that points nowhere.
    for ((rollback_index = ${#link_paths[@]} - 1; rollback_index >= 0; rollback_index--)); do
      [[ ${link_operations[rollback_index]} == delete ]] || continue
      link_path=${link_paths[rollback_index]}
      link_target=${link_targets[rollback_index]}
      quarantine=${link_quarantines[rollback_index]}
      if [[ -n $quarantine && (-e $quarantine || -L $quarantine) ]]; then
        if [[ ! -e $link_path && ! -L $link_path ]] &&
          mv -- "$quarantine" "$link_path"; then
          link_quarantines[rollback_index]=
          rmdir "${quarantine%/*}" 2>/dev/null || rollback_status=1
        else
          rollback_status=1
        fi
      elif [[ -L $link_path && $(readlink "$link_path") == "$link_target" ]]; then
        continue
      else
        rollback_status=1
      fi
    done
    # Published replacements are atomic per file. Roll back every destination
    # already changed so callers never observe a partially retired profile.
    for ((rollback_index = ${#destinations[@]} - 1; rollback_index >= 0; rollback_index--)); do
      [[ ${changed[rollback_index]} == 1 ]] || continue
      if ! _dev_profile_state_restore_file "${backups[rollback_index]}" \
        "${destinations[rollback_index]}" "${modes[rollback_index]}" \
        "${publishers[rollback_index]}"; then
        rollback_status=1
      fi
    done
    if ((rollback_status != 0)); then
      printf 'dotfiles-dev: profile retirement rollback failed; recovery files remain beside affected destinations\n' >&2
      return 1
    fi
    _dev_profile_state_retirement_dir_clear "$retired_dir" || return 1
    return 1
  fi

  if ! _dev_profile_state_retirement_recover "$root"; then
    printf 'dotfiles-dev: profile retirement committed; receipt cleanup remains pending\n' >&2
    return 1
  fi
}
