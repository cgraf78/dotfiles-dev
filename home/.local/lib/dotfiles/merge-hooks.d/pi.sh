# shellcheck shell=bash
dot_hook_source merge-hooks.d/lib/compat.sh || return
dot_hook_source merge-hooks.d/lib/agentguard.sh || return

# Install AgentGuard's provider-owned extension for the Pi coding agent.
merge() {
  _dot_tool_any_command pi || return 0
  # A running Pi refuses to reload while this file is missing or broken, so it is
  # only ever replaced in one step.
  _merge_hook_agentguard_adapter Pi pi \
    "$HOME/.pi/agent/extensions/dotfiles-agentguard.js"
}
