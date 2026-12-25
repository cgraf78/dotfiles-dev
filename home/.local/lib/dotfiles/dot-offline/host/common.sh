# shellcheck shell=bash
# dot-offline/host/common.sh - functions for the host that is updated.
#
# dot-offline sends this file in front of host/look.sh and host/apply.sh and
# runs them there with `bash -l`, so that PATH is the one that dot's hooks see.
# Nothing here changes the host.

set -euo pipefail

# The programs of this run, unpacked in its folder, or empty: then the
# installed ones answer.
RUN_DOT=''

rgit() {
  local dir=$1
  shift
  if [[ -e $dir/.git ]]; then
    git -C "$dir" "$@"
  else
    git --git-dir="$dir" "$@"
  fi
}

# Which repository a Git command works in cannot be told from outside.
git_runs() { ps -u "$(id -u)" -o comm= | awk '$1 == "git" { found = 1 } END { exit !found }'; }
younger() { [[ -n $(find "$1" -maxdepth 0 -mmin "-$2" 2>/dev/null) ]]; }

# What stands in the way of a pull: `none`, the name of an operation that its
# user has to finish, `busy` for a command at work, or `leftover`: what a pull
# that was cut off leaves behind, without any work of the user in it.
unfinished() {
  local dir name result=none
  dir=$(rgit "$1" rev-parse --absolute-git-dir) || return
  if [[ -d $dir/rebase-merge ]]; then
    # A rebase has a list of what to do, and no branch is checked out. Before
    # it writes that list it puts uncommitted edits into a commit that only the
    # file `autostash` names, so such a folder is never a mere leftover.
    if [[ -e $dir/rebase-merge/git-rebase-todo || -e $dir/rebase-merge/autostash ]] ||
      ! rgit "$1" symbolic-ref --quiet HEAD >/dev/null; then
      result=rebase
    elif younger "$dir/rebase-merge" 1 && git_runs; then
      result=busy
    else
      result=leftover
    fi
  fi
  for name in rebase-apply:rebase MERGE_HEAD:merge CHERRY_PICK_HEAD:cherry-pick REVERT_HEAD:revert BISECT_LOG:bisect; do
    [[ ! -e $dir/${name%:*} ]] || result=${name#*:}
  done
  if [[ -e $dir/index.lock && ($result == none || $result == leftover) ]]; then
    # `git commit` holds this for as long as its editor is open.
    if younger "$dir/index.lock" 10 || git_runs; then
      result=busy
    else
      result=leftover
    fi
  fi
  printf '%s\n' "$result"
}

repo_path() {
  if [[ $1 == base ]]; then
    printf '%s\n' "$HOME/.dotfiles"
  else
    printf '%s\n' "$HOME/.dotfiles-$1"
  fi
}

# The uncommitted changes of a dotfiles repository, or a failure.
changes_in() {
  local dir
  dir=$(repo_path "$1")
  if [[ $1 == base ]]; then
    git --git-dir="$dir" --work-tree="$HOME" status --porcelain --untracked-files=no
  else
    rgit "$dir" status --porcelain --untracked-files=no
  fi
}

dot_bin() {
  if [[ -n $RUN_DOT ]]; then
    printf '%s\n' "$RUN_DOT"
  else
    command -v dot 2>/dev/null || printf '%s\n' "$HOME/.local/bin/dot"
  fi
}

# Resolve the XDG state home as dot does (src/xdg.rs): only an absolute
# XDG_STATE_HOME counts; anything else falls back to ~/.local/state.
state_home() {
  if [[ ${XDG_STATE_HOME:-} == /* ]]; then
    printf '%s\n' "$XDG_STATE_HOME"
  else
    printf '%s\n' "$HOME/.local/state"
  fi
}

dot_state() {
  printf '%s/dot\n' "$(state_home)"
}

shdeps_state() {
  if [[ ${SHDEPS_STATE_DIR:-} == /* ]]; then
    printf '%s\n' "${SHDEPS_STATE_DIR%/}"
  else
    printf '%s/shdeps\n' "$(state_home)"
  fi
}

# Everything this tool keeps on the host: what a run needs while it works, and
# records that --adopt or --reinit moved aside.
offline_cache() { printf '%s/.cache/dot-offline\n' "$HOME"; }
offline_state() { printf '%s/dot-offline\n' "$(state_home)"; }

# dot's identity for a merge-hook script (merges.rs spec_key and
# spec_identity): the file name without one `.sh`, then one `.serial`, then
# an optional `<digits>-`/`<digits>_` prefix. Two scripts with one identity
# make dot's hook discovery fail, so no merge hook runs at all. hook_identity
# in dot_offline/proposal.py is the same.
hook_identity() {
  local key=${1##*/}
  key=${key%.sh}
  key=${key%.serial}
  if [[ $key =~ ^[0-9]+[-_]([a-z][a-z0-9-]*)$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  else
    printf '%s\n' "$key"
  fi
}

# Ask dot whether it accepts the client. `dot init --status` runs the same
# identity check as every other command (cli.rs selects the base first) and
# then only reads the init records; unlike `dot status`, it never
# re-checks-out files. Prints `ok`, `replaced` (dot's own verdict that the
# separate client Git directory was replaced or recreated since dot init),
# `refused` (any other identity mismatch), or `error`. The refusal has no
# distinct exit code, so dot's stable diagnostic lines are the only signal.
dot_gate() {
  local err status=0
  err=$("$(dot_bin)" init --status 2>&1 >/dev/null </dev/null) || status=$?
  if ((status == 0)); then
    echo ok
  elif [[ $err == *'client Git directory no longer matches initialization identity'* &&
    $err == *'was replaced or recreated since dot init'* ]]; then
    echo replaced
  elif [[ $err == *'no longer matches initialization identity'* ]]; then
    echo refused
  else
    echo error
  fi
}

# dot's own refusal and recovery lines, exactly as it prints them (empty when
# dot accepts the client), so the caller can show them.
gate_message() {
  "$(dot_bin)" init --status 2>&1 >/dev/null </dev/null || true
}

# Read one key from a dot init record (`key=value` lines).
record_value() {
  sed -n "s/^$2=//p" -- "$1" | head -n 1
}

# The adopt step's inputs and what they must match: `<record origin>
# <record branch> <live origin> <live branch>` from the completed record and
# ~/.dotfiles (`-` for a missing value). dot's adoption refuses a client
# whose single origin or checked-out branch differs from the requested one.
adopt_inputs() {
  local record dir=$HOME/.dotfiles origin branch live_origin live_branch
  record=$(dot_state)/init/completed
  origin=$(record_value "$record" origin 2>/dev/null || true)
  branch=$(record_value "$record" branch 2>/dev/null || true)
  live_origin=$(git --git-dir="$dir" config --get remote.origin.url 2>/dev/null || true)
  live_branch=$(git --git-dir="$dir" symbolic-ref --quiet --short HEAD 2>/dev/null || true)
  printf '%s\t%s\t%s\t%s\n' "${origin:--}" "${branch:--}" "${live_origin:--}" "${live_branch:--}"
}

# Describe `$XDG_STATE_HOME/dot/init/transaction`: `<state> <phase>
# <git_dir>` with state `none`, `record` (a directory holding a record),
# `empty` (an empty directory, which dot calls malformed), or `other`.
# dot reads the completed record first and ignores a transaction beside it,
# so a stale one (left by a later failed `dot init`) only surfaces once the
# completed record is moved aside.
txn_state() {
  local txn phase git_dir
  txn=$(dot_state)/init/transaction
  if [[ ! -e $txn && ! -L $txn ]]; then
    echo 'none - -'
  elif [[ -d $txn && ! -L $txn && -f $txn/record && ! -L $txn/record ]]; then
    phase=$(record_value "$txn/record" phase 2>/dev/null || true)
    git_dir=$(record_value "$txn/record" git_dir 2>/dev/null || true)
    printf 'record %s %s\n' "${phase:--}" "${git_dir:--}"
  elif [[ -d $txn && ! -L $txn && -z $(ls -A -- "$txn" 2>/dev/null) ]]; then
    echo 'empty - -'
  else
    echo 'other - -'
  fi
}

# Everything --adopt decides on, in one line, so the apply step can confirm
# the host is still exactly as probed and show what changed if it is not:
# dot's verdict, the completed record's phase, inode, origin and branch, the
# live ~/.dotfiles inode, origin and branch, the legacy-client check, and
# the transaction beside the record. `|` separates fields.
adopt_snapshot() {
  local record live legacy origin branch live_origin live_branch
  record=$(dot_state)/init/completed
  live=$(stat -c '%d:%i' -- "$HOME/.dotfiles" 2>/dev/null || echo missing)
  legacy=$(legacy_valid) && legacy=ok
  IFS=$'\t' read -r origin branch live_origin live_branch < <(adopt_inputs)
  printf 'gate=%s|record=%s %s:%s|origin=%s|branch=%s|live=%s|live_origin=%s|live_branch=%s|legacy=%s|transaction=%s\n' \
    "$(dot_gate)" "$(record_value "$record" phase 2>/dev/null || echo -)" \
    "$(record_value "$record" git_dev 2>/dev/null || echo -)" \
    "$(record_value "$record" git_ino 2>/dev/null || echo -)" \
    "$origin" "$branch" "$live" "$live_origin" "$live_branch" "$legacy" "$(txn_state)"
}

# Describe dot's init records: `<kind> <phase> <git_dir> <recorded dev:ino>
# <live dev:ino> <backup>`, kind none/transaction/completed. The live value
# is the device and inode of ~/.dotfiles. The decision to re-init rests on
# dot's own verdict (dot_gate); these fields gate it further and report it.
init_state() {
  local root record kind live
  root=$(dot_state)/init
  if [[ -e $root/completed ]]; then
    record=$root/completed kind=completed
  elif [[ -e $root/transaction/record ]]; then
    record=$root/transaction/record kind=transaction
  else
    echo 'none - - - - -'
    return
  fi
  live=$(stat -c '%d:%i' -- "$HOME/.dotfiles" 2>/dev/null || echo missing)
  printf '%s %s %s %s:%s %s %s\n' "$kind" \
    "$(record_value "$record" phase)" "$(record_value "$record" git_dir)" \
    "$(record_value "$record" git_dev)" "$(record_value "$record" git_ino)" \
    "$live" "$(record_value "$record" backup)"
}

# Succeed when ~/.dotfiles passes dot's legacy-client validation
# (repos_base.rs legacy_client_valid): a real Git directory that resolves to
# itself, exactly one origin URL, a branch checked out, and either bare or a
# work tree of exactly $HOME. Print the first failing rule otherwise. dot's
# own check after the move is the backstop for what this does not model.
legacy_valid() {
  local dir=$HOME/.dotfiles absolute bare worktree
  local -a urls=()
  [[ -d $dir && ! -L $dir ]] || {
    echo 'not a real directory'
    return 1
  }
  absolute=$(git --git-dir="$dir" rev-parse --absolute-git-dir 2>/dev/null) || {
    echo 'not a Git directory'
    return 1
  }
  [[ $(realpath -- "$absolute") == "$(realpath -- "$dir")" ]] || {
    echo 'resolves to another Git directory'
    return 1
  }
  mapfile -t urls < <(git --git-dir="$dir" config --get-all remote.origin.url 2>/dev/null || true)
  ((${#urls[@]} == 1)) || {
    echo "has ${#urls[@]} origin URLs"
    return 1
  }
  git --git-dir="$dir" symbolic-ref --quiet --short HEAD >/dev/null 2>&1 || {
    echo 'has no branch checked out'
    return 1
  }
  bare=$(git --git-dir="$dir" config --bool core.bare 2>/dev/null || true)
  case $bare in
    true) ;;
    false)
      worktree=$(git --git-dir="$dir" config core.worktree 2>/dev/null || true)
      [[ $worktree == "$HOME" ]] || {
        echo "core.worktree is '$worktree', not $HOME"
        return 1
      }
      ;;
    *)
      echo 'core.bare is unset'
      return 1
      ;;
  esac
}

# Shdeps payload and command directories, as dot passes them to Shdeps
# (SHDEPS_INSTALL_DIR / SHDEPS_BIN_DIR, defaults ~/.local/share and
# ~/.local/bin).
install_dir() {
  if [[ ${SHDEPS_INSTALL_DIR:-} == /* ]]; then
    printf '%s\n' "${SHDEPS_INSTALL_DIR%/}"
  else
    printf '%s\n' "$HOME/.local/share"
  fi
}

bin_dir() {
  if [[ ${SHDEPS_BIN_DIR:-} == /* ]]; then
    printf '%s\n' "${SHDEPS_BIN_DIR%/}"
  else
    printf '%s\n' "$HOME/.local/bin"
  fi
}

sha256_of() {
  sha256sum <"$1" | cut -d' ' -f1
}

# Merge-hook scripts in the base extension root that the base repository
# does not track on the host: `<path relative to HOME> <identity> <blob id>`
# per file. Such a file is usually left over from an older checkout whose
# Git directory was replaced out of band: Git never deletes it, since the
# new Git directory does not track it. The planner compares them against
# the hooks of the commit being deployed (see hook_identity).
untracked_hooks() {
  local dir=$HOME/.local/lib/dotfiles/merge-hooks.d script rel
  [[ -d $dir ]] || return 0
  for script in "$dir"/*.sh; do
    [[ -f $script ]] || continue
    rel=${script#"$HOME"/}
    git --git-dir="$HOME/.dotfiles" --work-tree="$HOME" ls-files --error-unmatch -- "$rel" >/dev/null 2>&1 &&
      continue
    printf '%s %s %s\n' "$rel" "$(hook_identity "$script")" "$(git hash-object -- "$script")"
  done
}

# One field of the look output: no tab or line break, never empty.
field() {
  local text
  text=$(tr '\t\n\r' '   ' <<<"$1")
  text=${text%"${text##*[! ]}"}
  printf '%s' "${text:--}"
}

# When a process started, in clock ticks since boot. With the PID it names one
# process for good. The name before it can hold spaces and brackets.
start_of() {
  local stat
  { stat=$(<"/proc/$1/stat"); } 2>/dev/null || return 1
  stat=${stat##*) }
  # shellcheck disable=SC2086 # Numbers and one letter, split on purpose.
  set -- $stat
  # Ended, but nobody has asked for its exit status yet.
  [[ $1 != [ZX] ]] || return 1
  printf '%s\n' "${20}"
}

# What shdeps knows about its programs: `NAME METHOD STATUS DETAILS` rows, or a
# failure. It would ask GitHub about some of them, and where nothing answers
# each question takes its time, so it gets a proxy that refuses at once. What it
# finds out it notes in its state folder, so it gets a copy of that: a look at
# the host must leave nothing behind. The subshell gives the copy its own end.
list_programs() (
  proxy=http://127.0.0.1:9
  copy=$(mktemp -d) || exit
  trap 'chmod -R u+w -- "$copy" 2>/dev/null; rm -rf -- "$copy"' EXIT
  trap 'exit 130' HUP INT TERM
  state=$(shdeps_state)
  mkdir -- "$copy/state" || exit
  # An update at work there replaces files, and one can vanish under the copy.
  tries=5
  while [[ -d $state ]] && ! cp -R -- "$state/." "$copy/state/" 2>/dev/null; do
    ((--tries)) || exit 1
    sleep 0.5
  done
  env -u no_proxy -u NO_PROXY http_proxy=$proxy https_proxy=$proxy all_proxy=$proxy \
    HTTPS_PROXY=$proxy ALL_PROXY=$proxy SHDEPS_STATE_DIR="$copy/state" \
    "$(install_dir)/shdeps/shdeps" list >"$copy/list" 2>/dev/null </dev/null || exit
  tail -n +3 -- "$copy/list"
)

# This user's tmux and Herdr servers: `<kind> <pid> <start>`. They are found in
# the process list, because asking a server needs its socket, and starting a
# client of another version is something this tool never does.
servers() {
  local kind pid start
  while read -r kind pid; do
    start=$(start_of "$pid") || continue
    printf '%s %s %s\n' "$kind" "$pid" "$start"
  done < <(ps -u "$(id -u)" -o pid=,comm=,args= 2>/dev/null | awk '
    $2 == "tmux:" && $3 == "server" { print "tmux", $1 }
    # Its clients have the same name; `server` with a command behind it is one.
    $2 == "herdr" && / server( --[^ ]+( [^- ][^ ]*)?)*$/ { print "herdr", $1 }')
}

# The first process of each pane of a server: `<pid> <start>`.
panes() {
  local pid start
  while read -r pid; do
    start=$(start_of "$pid") && printf '%s %s\n' "$pid" "$start"
  done < <(ps -o pid= --ppid "$1" 2>/dev/null)
}
