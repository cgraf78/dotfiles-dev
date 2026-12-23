# shellcheck shell=bash
dot_hook_source merge-hooks.d/lib/compat.sh || return
dot_hook_source merge-hooks.d/lib/agentguard.sh || return

# shellcheck shell=bash
# Keep the copy that AgentGuard's guards run from current and complete.
#
# The shdeps hook publishes a new copy whenever shdeps updates AgentGuard. This
# second activation point covers what shdeps does not see as a change: a copy
# that was damaged or never made. `dot update` is the repair that a refused
# tool call names, so it has to repair that too.

merge() {
  _dot_tool_any_command agent-hook-pre-bash || return 0
  local publisher
  publisher=$(dot_agentguard_live_copy 2>/dev/null) || return 0
  bash "$publisher" status >/dev/null 2>&1 && return 0

  dot_hook_log "  AgentGuard"
  if ! bash "$publisher" publish >/dev/null; then
    dot_hook_warn "    warning: cannot copy AgentGuard for its guards — they keep a complete earlier copy, or run from the checkout"
    return 1
  fi
}
