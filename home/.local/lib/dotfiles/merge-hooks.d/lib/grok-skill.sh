# shellcheck shell=bash
# Place and remove the Hive Memory skill for Grok.
#
# The grok-skill merge hook and dev profile deactivation both use this file. The
# link target is a fixed path below ~/.config, so a link proves on its own that
# it is ours, also after the overlay that provided the target is gone.

_grok_skill_source() {
  REPLY="$HOME/.config/dot/merge-hooks.d/grok-skill/hive-memory-attach/SKILL.md"
}

_grok_skill_is_ours() {
  _grok_skill_source
  [[ -L "$1" && "$(readlink -- "$1")" == "$REPLY" ]]
}

grok_skill_install() {
  local destination="$HOME/.grok/skills/hive-memory-attach/SKILL.md"
  _grok_skill_source
  [[ -r "$REPLY" ]] || return 1
  # Our link is current, and any other file is the user's own skill.
  [[ ! -e "$destination" && ! -L "$destination" ]] || return 0
  mkdir -p -- "${destination%/*}" && ln -s -- "$REPLY" "$destination"
}

# Remove our link, then each directory above it that is empty. Without the
# skill's own directory there is nothing of ours, so ~/.grok stays as it is.
grok_skill_remove() {
  local directory="$HOME/.grok/skills/hive-memory-attach"
  if _grok_skill_is_ours "$directory/SKILL.md"; then
    rm -f -- "$directory/SKILL.md" || return 1
  fi
  while [[ "$directory" != "$HOME" ]]; do
    rmdir -- "$directory" 2>/dev/null || return 0
    directory=${directory%/*}
  done
}
