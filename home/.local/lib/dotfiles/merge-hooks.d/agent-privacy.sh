# shellcheck shell=bash
dot_hook_source merge-hooks.d/lib/compat.sh || return

# Keep coding agents' own folders private to this account.
#
# Session transcripts, tool output and file history hold whatever an agent saw,
# and most runtimes create them with the default umask, which should not decide
# who can read them. Closing the top folder covers everything below it, including
# files written later, so this never walks a session store.
#
# An overlay adds paths of its own, for folders of the tools it installs, in
# `agent-privacy/paths.d/*.txt`: one per line, `#` for comments. They must be below
# the home folder.

# Set REPLY_private to the agents' files and folders this account has. Fails
# when there are none.
_agent_private_paths() {
  local data=${XDG_DATA_HOME:-$HOME/.local/share} item source
  local state=${XDG_STATE_HOME:-$HOME/.local/state}
  local -a added=()
  while IFS= read -r source; do
    while IFS= read -r item || [[ -n $item ]]; do
      item=${item%$'\r'}
      case $item in '' | [[:space:]]* | '#'*) continue ;; esac
      item=$(dot_expand_home "$item")
      # A slash at the end would follow a link.
      while [[ $item == */ ]]; do item=${item%/}; done
      # Root runs this too, so a slip in a list must not close `/` or the home.
      case $item/ in
        */../* | */./* | *//*) ;;
        "$HOME"/?*) added+=("$item") && continue ;;
      esac
      dot_hook_warn "    warning: $source: not a path below the home folder: $item"
    done <"$source"
  done < <(dot_hook_family_files_matching agent-privacy/paths.d '*.txt')
  REPLY_private=()
  # `.claude.json` sits beside its folder and holds project paths and settings.
  for item in \
    "$HOME/.claude" \
    "$HOME/.claude.json" \
    "$HOME/.codex" \
    "$HOME/.grok" \
    "$HOME/.pi" \
    "$data/muse" \
    "$data/opencode" \
    "$state/agentguard" \
    ${added[@]+"${added[@]}"}; do
    # A link is left alone: its target may be a shared place with its own rules.
    [[ -e $item && ! -L $item && -O $item ]] && REPLY_private+=("$item")
  done
  ((${#REPLY_private[@]}))
}

# Whether $1 gives nothing to group and others. The digits before those may hold
# a setgid bit, which folders inherit and chmod keeps.
_agent_is_private() {
  local mode
  mode=$(stat -c '%a' "$1" 2>/dev/null || stat -f '%p' "$1" 2>/dev/null) || return 1
  [[ $mode == *00 ]]
}

# Take group and other permissions off $1 when it has any. Some mounts refuse a
# mode change, and some accept it without effect.
_agent_make_private() {
  _agent_is_private "$1" && return 0
  chmod go-rwx "$1" 2>/dev/null && _agent_is_private "$1" || return 1
  dot_hook_log "  Made private: $1"
}

# A folder that stays open is worth a warning, not a failed update.
merge() {
  _agent_private_paths || return 0
  local item
  for item in "${REPLY_private[@]}"; do
    _agent_make_private "$item" ||
      dot_hook_warn "    warning: could not make $item private; other accounts may read it"
  done
  return 0
}
