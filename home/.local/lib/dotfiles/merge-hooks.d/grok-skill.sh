# shellcheck shell=bash
dot_hook_source merge-hooks.d/lib/agent-presence.sh || return
dot_hook_source merge-hooks.d/lib/grok-skill.sh || return

# Give Grok the Hive Memory skill only on hosts that have Grok. A plain overlay
# link would create ~/.grok everywhere, and again after the owner removed it.
merge() {
  _dot_agent_load || return 0
  if _dot_agent_presence grok; then
    grok_skill_install
  elif _dot_agent_gone grok; then
    grok_skill_remove
  fi
}
