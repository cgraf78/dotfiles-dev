# shellcheck shell=bash
# The keys that these dotfiles set in Pi's own keybindings.json.
#
# The pi merge hook adds them and dev profile deactivation takes them out, so
# both decide here where the file is and which entries are Dot's.

# Ctrl-Backspace deletes a word, as in the shell, tmux and Neovim. Pi's session
# list uses it to ask whether to delete the selected session when the search is
# empty. Letters typed at that question are ignored, so typing a search and
# pressing Enter deletes the session. An empty list turns that key off; Ctrl-D
# still deletes a session. A list replaces Pi's defaults for an action, so the
# second entry repeats them.
PI_KEYBINDINGS='{
  "app.session.deleteNoninvasive": [],
  "tui.editor.deleteWordBackward": ["ctrl+w", "alt+backspace", "ctrl+backspace"]
}'

# Pi's earlier names for the same actions. It still accepts them and renames them
# at its start, but drops them when the new name is there too.
_PI_KEYBINDINGS_OLD_NAMES='{
  "app.session.deleteNoninvasive": "deleteSessionNoninvasive",
  "tui.editor.deleteWordBackward": "deleteWordBackward"
}'

# Set REPLY to the file. One in a directory moved by PI_CODING_AGENT_DIR belongs
# to a single run of Pi.
pi_keybindings_path() {
  REPLY=$HOME/.pi/agent/keybindings.json
}

# Print FILE as the jq program FILTER changes it, or nothing when it changes
# nothing. Fail unless FILE holds one JSON object. FILTER finds the entries above
# in `$ours` and the earlier names in `$old`.
_pi_keybindings_edit() {
  jq --slurp --indent 2 --argjson ours "$PI_KEYBINDINGS" \
    --argjson old "$_PI_KEYBINDINGS_OLD_NAMES" '
      if length == 1 and (.[0] | type) == "object" then .[0]
      else error("not one object") end |
      . as $before | ('"$2"') | if . == $before then empty else . end
    ' "$1" 2>/dev/null
}

# Replace FILE by TEXT, unless it changed since GENERATION was taken.
_pi_keybindings_write() {
  local file=$1 text=$2 generation=$3 temporary
  dot_sibling_tmp_for "$file" || return 1
  temporary=$REPLY
  if ! printf '%s\n' "$text" >"$temporary" ||
    ! dot_commit_tmp_if_generation "$temporary" "$file" "$generation"; then
    rm -f "$temporary"
    return 1
  fi
}

# Add the entries that the file does not have. Every entry in it stays, also a
# different value for one of these actions. A file that is no JSON object stays
# as it is, and so does an empty one, which can be a save in progress.
# shellcheck disable=SC2016 # jq owns the variables in the filter.
pi_keybindings_add() {
  local file name generation text

  pi_keybindings_path
  file=$REPLY
  name=\~${file#"$HOME"}
  # Fails for a link, a folder, a pipe, and a file that cannot be read.
  if ! mkdir -p "${file%/*}" ||
    ! generation=$(dot_file_generation "$file" 2>/dev/null); then
    dot_hook_warn "    warning: $name is a link or cannot be read; left as it is, without the keys of these dotfiles"
    return 1
  fi
  if [[ ! -e $file ]]; then
    text=$PI_KEYBINDINGS
  elif ! text=$(_pi_keybindings_edit "$file" '
    ($ours | with_entries(select(.key as $key |
      $before | has($key) or has($old[$key]) | not))) + .'); then
    dot_hook_warn "    warning: $name is not one JSON object; left as it is, without the keys of these dotfiles"
    return 1
  fi
  [[ -n $text ]] || return 0
  _pi_keybindings_write "$file" "$text" "$generation" || {
    dot_hook_warn "    warning: cannot write $name, or it changed just now; left as it is until the next update"
    return 1
  }
}

# Take out the entries that still have Dot's value, and the file when nothing is
# left in it. What the hook would not have written to has nothing to take out,
# and does not keep anybody from leaving the profile.
# shellcheck disable=SC2016 # jq owns the variables in the filter.
pi_keybindings_remove() {
  local file name generation text

  pi_keybindings_path
  file=$REPLY
  name=\~${file#"$HOME"}
  # Before looking for the file: this also finishes a write that was cut off.
  generation=$(dot_file_generation "$file" 2>/dev/null) || return 0
  [[ -e $file ]] || return 0
  text=$(_pi_keybindings_edit "$file" 'with_entries(select(.key as $key |
    ($ours | has($key) | not) or $ours[$key] != .value))') || return 0
  case $text in
    '') ;;
    '{}') dot_remove_if_generation "$file" "$generation" ;;
    *) _pi_keybindings_write "$file" "$text" "$generation" ;;
  esac || {
    dot_hook_warn "    warning: cannot take the keys of these dotfiles out of $name"
    return 1
  }
}
