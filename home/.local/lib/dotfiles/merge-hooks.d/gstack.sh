# shellcheck shell=bash
dot_hook_source merge-hooks.d/lib/compat.sh || return
dot_hook_source merge-hooks.d/lib/agent-presence.sh || return

# Reconcile gstack's agent registrations on every dot update.
#
# The shdeps hook covers checkout changes; this second activation point covers
# policy edits and agents installed after the last gstack update. All reusable
# behavior belongs to the provider, leaving this consumer intentionally thin.

# Set REPLY to whether ~/.claude/skills is needed: yes when an agent that reads
# it is on this host, no when all of them are gone, and keep when this run cannot
# tell. An unreadable list also means keep, because it may name the only reader.
_gstack_claude_needed() {
  local file text reader needed=no found=0
  # The agent helpers set REPLY too, so it is assigned only when returning.
  _dot_agent_load || {
    REPLY=keep
    return 0
  }
  for file in "$HOME/.config/dot/merge-hooks.d/gstack/claude-readers.d"/*.txt; do
    if ! text=$(cat -- "$file" 2>/dev/null); then
      needed=keep
      continue
    fi
    while read -r reader; do
      [[ -n "$reader" && "$reader" != '#'* ]] || continue
      found=1
      if _dot_agent_presence "$reader"; then
        REPLY=yes
        return 0
      fi
      _dot_agent_gone "$reader" || needed=keep
    done <<<"$text"
  done
  ((found)) || needed=keep
  REPLY="$needed"
}

# Set REPLY to the agents that are gone from this host. The provider keeps the
# skills of an agent that it merely does not find, because an update by cron or
# over plain ssh can have a shorter PATH than a terminal.
_gstack_gone_agents() {
  local agent gone=''
  if _dot_agent_load; then
    for agent in codex grok muse opencode pi; do
      ! _dot_agent_gone "$agent" || gone+="${gone:+ }$agent"
    done
  fi
  REPLY="$gone"
}

merge() {
  _dot_tool_any_command gstack-register || return 0
  local provider gone
  provider=$(command -v gstack-register) || return 0

  _gstack_gone_agents
  gone="$REPLY"
  _gstack_claude_needed
  GSTACK_REGISTER_CLAUDE="$REPLY" GSTACK_REGISTER_GONE="$gone" "$provider" sync
}
