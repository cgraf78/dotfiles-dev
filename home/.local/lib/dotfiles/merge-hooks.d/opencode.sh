# shellcheck shell=bash
dot_hook_source merge-hooks.d/lib/compat.sh || return
dot_hook_source merge-hooks.d/lib/agentguard.sh || return

# Install AgentGuard's provider-owned OpenCode plugin.
merge() {
  _dot_tool_any_command opencode || return 0
  # Retain the historical target filename so an update replaces the existing
  # managed plugin in place instead of briefly loading two copies. The filename
  # is an installation detail; all executable bytes come from AgentGuard.
  _merge_hook_agentguard_adapter OpenCode opencode \
    "$HOME/.config/opencode/plugins/dotfiles-agentguard.js"
}
