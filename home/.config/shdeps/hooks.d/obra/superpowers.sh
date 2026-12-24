# shellcheck shell=bash
# Keep the skills of Muse and Pi coupled to the upstream checkout lifecycle. The
# provider owns the skill enumeration and every write; this hook owns only the
# decision to reconcile immediately after shdeps changes superpowers.
#
# The provider lives below the overlay's hook library root rather than on PATH
# because it is plumbing, not a user command. An isolated shdeps run without
# the overlay linked stays a quiet no-op.
_superpowers_sync="${SUPERPOWERS_SYNC:-$HOME/.local/lib/dotfiles/merge-hooks.d/lib/superpowers-sync}"

post() {
  [[ -x $_superpowers_sync ]] || return 0
  "$_superpowers_sync" sync
}

uninstall() {
  [[ -x $_superpowers_sync ]] || return 0
  "$_superpowers_sync" uninstall
}
