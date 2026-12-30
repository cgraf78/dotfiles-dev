# shellcheck shell=bash
dot_hook_source merge-hooks.d/lib/compat.sh || return
dot_hook_source merge-hooks.d/lib/agentguard.sh || return
dot_hook_source merge-hooks.d/lib/pi-keybindings.sh || return

# Install AgentGuard's provider-owned extension for the Pi coding agent, and add
# a few keys to Pi's own key settings. One does not wait for the other.
merge() {
  _dot_tool_any_command pi || return 0
  local status=0
  # A running Pi refuses to reload while this file is missing or broken, so it is
  # only ever replaced in one step.
  _merge_hook_agentguard_adapter Pi pi \
    "$HOME/.pi/agent/extensions/dotfiles-agentguard.js" || status=1
  if dot_json_available; then
    pi_keybindings_add || status=1
  fi
  return "$status"
}
