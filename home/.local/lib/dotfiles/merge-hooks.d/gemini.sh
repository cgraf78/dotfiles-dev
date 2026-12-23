# shellcheck shell=bash
dot_hook_source merge-hooks.d/lib/compat.sh || return
dot_hook_source merge-hooks.d/lib/agentguard.sh || return
dot_hook_source merge-hooks.d/lib/profile-state.sh || return

# Remove what earlier versions of this hook merged into ~/.gemini/settings.json.
#
# The Gemini CLI is no longer a supported agent. Its AgentGuard hooks would stay
# in the settings for good, because nothing else owns them, so every update
# removes them if they are there, whether or not the command is. Everything else
# in the file is the user's. Delete this hook, its README, and the `gemini`
# policy in lib/profile-state.* once every host has run it.

_remove_gemini_hooks() {
  local dst="$1" generation reconciler tmp mode found=0
  # First, because it also puts back a file that an update killed halfway
  # through its rewrite has moved aside.
  generation=$(dot_file_generation "$dst") || return 1
  [[ -f "$dst" ]] || return 0
  # AgentGuard's filter owns the exact test; this one only avoids starting jq on
  # every later update.
  grep -q 'AGENTGUARD_NAME=gemini ' "$dst" 2>/dev/null || found=$?
  ((found != 1)) || return 0
  ((found == 0)) || return 1
  dot_json_available || return 1
  reconciler=$(dot_agentguard_integration_file _shared reconcile-hooks.jq 2>/dev/null) || return 1
  if ! jq -se 'length == 1 and (.[0].hooks // {} | type == "object")' "$dst" >/dev/null 2>&1; then
    # The CLI accepts comments and jq does not. Trying again would never help,
    # so this must not fail every update.
    dot_hook_warn "    warning: $dst is not plain JSON; remove its AGENTGUARD_NAME=gemini hooks by hand"
    return 0
  fi
  mode=$(stat -c '%a' "$dst" 2>/dev/null || stat -f '%Lp' "$dst") || return 1
  dot_sibling_tmp_for "$dst" || return 1
  tmp="$REPLY"
  # An empty provider fragment makes the filter remove every AgentGuard command
  # and add none.
  if ! jq -n --indent 2 --arg agent gemini \
    --slurpfile d "$dst" --slurpfile s <(printf '{"hooks":{}}\n') \
    -f "$reconciler" >"$tmp" || ! chmod "$mode" "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  # The text can also stand where the filter keeps it, such as in a list of
  # disabled hooks. That is the user's; do not rewrite the file for ever.
  if jq -e -n --slurpfile a "$dst" --slurpfile b "$tmp" '$a == $b' >/dev/null; then
    rm -f "$tmp"
    return 0
  fi
  dot_hook_log "  Gemini CLI: removing its retired AgentGuard hooks"
  # This fails when the file changed meanwhile, and the next update tries again.
  dot_commit_tmp_if_generation "$tmp" "$dst" "$generation" || {
    rm -f "$tmp"
    return 1
  }
}

merge() {
  local dst="$HOME/.gemini/settings.json"
  # The receipt goes first. All it could do now is put the hooks back, and an
  # interrupted transaction must be settled before the file changes. A link is
  # the user's own arrangement (this hook only ever wrote files), but its old
  # receipt would still fail a later retirement of the whole profile.
  if ! dev_profile_state_forget gemini "$dst" ||
    { [[ -d "${dst%/*}" && ! -L "$dst" ]] && ! _remove_gemini_hooks "$dst"; }; then
    dot_hook_warn "    warning: could not remove the retired AgentGuard hooks from $dst"
    return 1
  fi
}
