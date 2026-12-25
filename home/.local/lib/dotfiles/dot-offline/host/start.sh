# shellcheck shell=bash
# dot-offline/host/start.sh - check what arrived and start the update.
#
# Runs after common.sh with the run id and the checksum of the file `SUMS`.
# The update gets a session of its own and no stream of this connection, so it
# goes on when the connection ends. Prints `started <pid> <start>`.

run=$(offline_cache)/run.$1
log=$(offline_state)/log.$1

cd -- "$run" || exit
[[ $(sha256_of SUMS) == "$2" ]] || {
  echo 'the list of checksums arrived damaged' >&2
  exit 1
}
sha256sum --check --quiet --strict SUMS >&2 || {
  echo 'some files arrived damaged; nothing was changed' >&2
  exit 1
}
# Nothing may be there that the list does not name.
[[ $(find . -type f ! -path ./SUMS | wc -l) == "$(wc -l <SUMS)" && -z $(find . ! -type f ! -type d) ]] || {
  echo 'more files arrived than were sent; nothing was changed' >&2
  exit 1
}
(umask 077 && mkdir -p -- "$(offline_state)" && : >"$log")
# Not a login shell again: this one is, and hands its environment on.
setsid bash "$run/apply.sh" "$run" </dev/null >"$log" 2>&1 &
pid=$!
# `setsid` may only become the script's shell after a moment; its PID and start
# time stay the same.
printf '\nstarted\t%s\t%s\n' "$pid" "$(start_of "$pid" || echo 0)"
disown "$pid"
