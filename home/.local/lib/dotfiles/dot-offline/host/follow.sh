# shellcheck shell=bash
# dot-offline/host/follow.sh - show the log of a running update until it ends.
#
# Runs after common.sh with the run id, the PID and start time of the update,
# and the number of log bytes that the other side already has.

log=$(offline_state)/log.$1
pid=$2 start=$3 seen=$4 size=0 alive=yes
# A login shell can print a greeting; the log starts behind this line.
echo '-- dot-offline log --'
while :; do
  # Look at the process first: what it wrote before its end is then in the log.
  [[ $(start_of "$pid") == "$start" ]] || alive=no
  size=$(stat -c %s -- "$log" 2>/dev/null) || size=$seen
  if ((size > seen)); then
    # When more was written since, `tail` ends early, and that is no failure.
    { tail -c "+$((seen + 1))" -- "$log" || true; } | head -c "$((size - seen))"
    seen=$size
  fi
  [[ $alive == yes ]] || break
  sleep 0.5
done
