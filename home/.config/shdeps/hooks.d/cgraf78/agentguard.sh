# shellcheck shell=bash
# Give AgentGuard's guards a complete copy of the version that shdeps just
# checked out. Git rewrites the checkout file by file, so until this runs the
# guards keep using the previous copy. AgentGuard owns the copy's layout, the
# atomic switch, and the removal of old copies.

post() {
  local root
  root=$(shdeps_dep_root cgraf78/agentguard) || return 1
  # An AgentGuard that cannot publish yet runs its guards from the checkout.
  [[ -f $root/support/live-copy ]] || return 0
  bash "$root/support/live-copy" publish || {
    shdeps_warn 'cannot copy AgentGuard for its guards; the next update tries again'
    return 1
  }
}
