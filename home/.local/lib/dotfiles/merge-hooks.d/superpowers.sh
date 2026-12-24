# shellcheck shell=bash
dot_hook_source merge-hooks.d/lib/compat.sh || return
dot_hook_source merge-hooks.d/lib/agent-presence.sh || return

# Reconcile obra/superpowers skills with Muse and Pi on every dot update.
#
# The shdeps hook covers checkout changes; this second activation point covers
# drift and agents installed or removed since the last upstream update. All
# reusable behavior belongs to the provider, leaving this consumer
# intentionally thin.

# Keep the executable provider below the validated extension root, resolved
# from this hook's location so the wiring survives verification checkouts.
_dot_superpowers_hook_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || return
_dot_superpowers_sync="${SUPERPOWERS_SYNC:-$_dot_superpowers_hook_dir/lib/superpowers-sync}"

# Set REPLY to whether Pi is on this host: yes, no when it is gone for good, and
# keep when this run cannot tell.
_dot_superpowers_pi() {
  # The agent helpers set REPLY too, so it is assigned only when returning.
  _dot_agent_load || {
    REPLY=keep
    return 0
  }
  if _dot_agent_presence pi; then
    REPLY=yes
  elif _dot_agent_gone pi; then
    REPLY=no
  else
    REPLY=keep
  fi
}

merge() {
  # No agent guard here: links must also go away on a host that lost Pi, and
  # the provider checks each agent.
  [[ -x $_dot_superpowers_sync ]] || return 0

  _dot_superpowers_pi
  SUPERPOWERS_PI="$REPLY" "$_dot_superpowers_sync" sync
}
