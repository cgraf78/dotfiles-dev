# shellcheck shell=bash
# dot-offline/host/apply.sh - update this host from the files of one run.
#
# Runs after common.sh, detached from the connection that started it, with the
# run folder as its argument. The folder holds `plan` (what to do, one fact per
# line, fields separated by tabs, written by dot_offline/proposal.py), the
# release folder `releases/` and the Git bundles `bundles/`. All of it was
# checked against its checksums before this script started.
#
# Its output goes to `log.<run id>` in the state folder, and at the end it leaves
# its outcome there as `result`, written in one step. Whoever started it, or the
# next run, reads both; the connection may be gone by then.

run=$1
status=failed
finished=no
problems=()
# What an earlier run found wrong, for as long as no complete run came after it.
earlier=()
set_aside=()
plan_mode='' plan_snapshot='' plan_force='' plan_prune='' plan_shdeps=''
plan_repos=() plan_checkouts=() plan_releases=() plan_stale=() plan_servers=()

say() { printf '==> %s\n' "$*"; }
problem() {
  problems+=("$*")
  printf 'problem: %s\n' "$*"
}

# Stop before anything on this host has changed.
stop() {
  problem "$*"
  status=stopped
  exit 3
}

read_plan() {
  local kind rest
  while IFS=$'\t' read -r kind rest; do
    case $kind in
      mode) plan_mode=$rest ;;
      snapshot) plan_snapshot=$rest ;;
      force) plan_force=yes ;;
      prune) plan_prune=$rest ;;
      shdeps) plan_shdeps=$rest ;;
      repo) plan_repos+=("$rest") ;;
      checkout) plan_checkouts+=("$rest") ;;
      release) plan_releases+=("$rest") ;;
      stale) plan_stale+=("$rest") ;;
      server) plan_servers+=("$rest") ;;
      *) stop "this host cannot read '$kind' in the plan" ;;
    esac
  done <"$run/plan"
}

# ------------------------------------------------------------------- outcome

write_result() {
  local failed=$1 line to
  {
    printf 'run\t%s\n' "${run##*/run.}"
    printf 'time\t%s\n' "$(date +%s)"
    printf 'status\t%s\n' "$status"
    for line in ${problems[@]+"${problems[@]}"}; do
      printf 'problem\t%s\n' "$(field "$line")"
    done
    for line in ${set_aside[@]+"${set_aside[@]}"}; do
      to=${line#*$'\t'}
      # What went back to its place is not kept anywhere.
      [[ ! -e $to && ! -L $to ]] || printf 'kept\t%s is now %s\n' "$(field "${line%%$'\t'*}")" "$(field "$to")"
    done
    # A run that did nothing says nothing about them.
    if [[ $status == stopped ]]; then
      for line in ${earlier[@]+"${earlier[@]}"}; do
        printf 'earlier\t%s\n' "$line"
      done
    fi
    # The side that made the plan knows which of these it expected.
    [[ -z $failed ]] || printf '%s\n' "$failed"
  } | keep result
}

read_earlier() {
  local result
  result=$(offline_state)/result
  [[ -r $result ]] || return 0
  mapfile -t earlier < <(awk -F'\t' '
    $1 == "status" { status = $2 }
    ($1 == "problem" && status == "failed") || ($1 == "earlier" && status == "stopped") { print $2 }' "$result")
}

# Replace a file in the state folder with the input, complete or not at all: a
# full disk must not leave half of it.
keep() {
  local dir temp
  dir=$(offline_state)
  mkdir -p -- "$dir" || return
  temp=$(mktemp "$dir/.$1.XXXXXX") || return
  if cat >"$temp" && mv -f -- "$temp" "$dir/$1"; then
    return 0
  fi
  rm -f -- "$temp"
  return 1
}

# On every way out. Whatever happens in here, the outcome gets written, and
# only this run's own folder is removed.
leave() {
  local code=$? failed
  trap '' HUP INT TERM PIPE
  set +e
  restore_records
  if [[ $finished == no && $status == failed && ${#problems[@]} == 0 ]]; then
    problems+=("the update ended early (exit $code)")
  fi
  failed=$(cat -- "$run/failed" 2>/dev/null)
  # First, because on a full disk this makes the room for the result.
  [[ $run == "$(offline_cache)"/run.* ]] && rm -rf -- "$run"
  write_result "$failed"
  rm -f -- "$(offline_cache)/current"
}

# ------------------------------------------------- what must not have changed

same_servers() {
  local server line known
  while IFS= read -r server; do
    known=no
    for line in ${plan_servers[@]+"${plan_servers[@]}"}; do
      [[ ${line//$'\t'/ } != "$server" ]] || known=yes
    done
    [[ $known == yes ]] || stop "a ${server%% *} server was started after the plan was made; run dot-offline again"
  done < <(servers)
}

same_repos() {
  local entry name old bundle dir changed
  for entry in "${plan_repos[@]}"; do
    IFS=$'\t' read -r name old bundle _ <<<"$entry"
    dir=$(repo_path "$name")
    [[ $(rgit "$dir" rev-parse --verify --quiet HEAD) == "$old" ]] ||
      stop "the $name repository moved after the plan was made; run dot-offline again"
    changed=$(changes_in "$name") || stop "Git cannot read the $name repository"
    [[ -z $changed ]] || stop "the $name repository has new edits; run dot-offline again"
    [[ $bundle == - ]] || rgit "$dir" bundle verify --quiet "$run/bundles/$bundle" ||
      stop "the files for the $name repository do not fit this host"
  done
}

same_records() {
  local now field_number
  local -a was=() is=()
  [[ $plan_mode != update ]] || return 0
  now=$(adopt_snapshot)
  [[ $now != "$plan_snapshot" ]] || return 0
  IFS='|' read -ra was <<<"$plan_snapshot"
  IFS='|' read -ra is <<<"$now"
  for field_number in "${!is[@]}"; do
    [[ ${was[field_number]:-} == "${is[field_number]}" ]] ||
      printf '  %s (before: %s)\n' "${is[field_number]}" "${was[field_number]:-?}"
  done
  stop "dot's init records changed after the plan was made; run dot-offline again"
}

same_hooks() {
  local entry path blob
  for entry in ${plan_stale[@]+"${plan_stale[@]}"}; do
    IFS=$'\t' read -r path blob <<<"$entry"
    if ! [[ -f $HOME/$path && ! -L $HOME/$path && $(git hash-object -- "$HOME/$path") == "$blob" ]] ||
      git --git-dir="$HOME/.dotfiles" --work-tree="$HOME" ls-files --error-unmatch -- "$path" >/dev/null 2>&1; then
      stop "$path changed after the plan was made; run dot-offline again"
    fi
  done
}

# ---------------------------------------------------------------- new programs

# Unpack the release of a repository from the release folder. The folder can
# hold more than one build for this system; the first one that starts is taken.
unpack() {
  local repo=$1 program=$2 target=$3 check=$4 archive
  for archive in "$run/releases/$repo"/*/*.tar.gz; do
    [[ -f $archive ]] || continue
    rm -rf -- "${target:?}"
    mkdir -p -- "$target"
    tar --no-same-owner -xzf "$archive" -C "$target" || continue
    if "$target/$program" "$check" >/dev/null 2>&1 </dev/null; then
      return 0
    fi
  done
  return 1
}

update_shdeps() {
  local root
  root=$(install_dir)/shdeps
  [[ $plan_shdeps == yes ]] || return 0
  say 'Updating shdeps'
  unpack cgraf78/shdeps shdeps "$run/new-shdeps" version || stop 'the new shdeps does not start here'
  if ! SHDEPS_DIR=$root "$run/new-shdeps/shdeps" self-update </dev/null 9>&-; then
    stop 'shdeps could not be updated; its old version stays'
  fi
}

# ------------------------------------------------------------------ git origins

# A repository that is current gets this as its origin, so that nothing waits for
# a network that is not there: an empty one that borrows the objects and has the
# one branch that GitHub would show. With the repository itself in its place, a
# fetch would take the user's other branches for branches of the origin.
stand_in() {
  local dir=$1 branch=$2 commit=$3 target=$4 shallow
  git init --quiet --bare "$target" || return
  mkdir -p -- "$target/objects/info" || return
  rgit "$dir" rev-parse --path-format=absolute --git-path objects >"$target/objects/info/alternates" || return
  shallow=$(rgit "$dir" rev-parse --path-format=absolute --git-path shallow) || return
  [[ ! -e $shallow ]] || cp -- "$shallow" "$target/shallow" || return
  git --git-dir="$target" update-ref "refs/heads/$branch" "$commit" || return
  git --git-dir="$target" symbolic-ref HEAD "refs/heads/$branch"
}

# Send Git to the bundles instead of the origins. Set through the environment,
# so that no config file changes.
redirect() {
  local source=$1 url=$2 plain=${2%/} form
  plain=${plain%.git}
  case $plain in
    https://github.com/*) plain=${plain#https://github.com/} ;;
    git@github.com:*) plain=${plain#git@github.com:} ;;
    ssh://git@github.com/*) plain=${plain#ssh://git@github.com/} ;;
    *) plain= ;;
  esac
  local -a forms=("$url")
  if [[ -n $plain ]]; then
    # shdeps tries the other way to reach GitHub when one fails.
    for form in "https://github.com/$plain" "git@github.com:$plain" "ssh://git@github.com/$plain"; do
      forms+=("$form" "$form.git")
    done
  fi
  for form in "${forms[@]}"; do
    git_setting "url.$source.insteadOf" "$form"
  done
}

git_setting() {
  local count=${GIT_CONFIG_COUNT:-0}
  export "GIT_CONFIG_KEY_$count=$1" "GIT_CONFIG_VALUE_$count=$2" GIT_CONFIG_COUNT=$((count + 1))
}

redirect_all() {
  local entry name bundle dir source url commit branch
  # The files have one branch each. The others of an origin are not gone.
  for name in fetch remote.origin; do
    git_setting "$name.prune" false
    git_setting "$name.pruneTags" false
  done
  for entry in "${plan_repos[@]}"; do
    IFS=$'\t' read -r name _ bundle commit <<<"$entry"
    dir=$(repo_path "$name")
    source=$run/bundles/$bundle
    if [[ $bundle == - ]]; then
      source=$run/current/$name
      stand_in "$dir" main "$commit" "$source" || stop "the $name repository could not be prepared"
    fi
    redirect "$source" "$(git --git-dir="$(rgit "$dir" rev-parse --absolute-git-dir)" config --get remote.origin.url)"
  done
  for entry in ${plan_checkouts[@]+"${plan_checkouts[@]}"}; do
    IFS=$'\t' read -r name bundle url <<<"$entry"
    dir=$(install_dir)/$name
    if [[ $bundle == - ]]; then
      # What its origin had last. Nobody asked GitHub about some of these.
      branch=$(git -C "$dir" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) ||
        branch=$(git -C "$dir" symbolic-ref --quiet --short HEAD) || branch=main
      branch=${branch#origin/}
      commit=$(git -C "$dir" rev-parse --verify --quiet "refs/remotes/origin/$branch") ||
        commit=$(git -C "$dir" rev-parse --verify --quiet HEAD) || continue
      source=$run/current/dep.${name//\//+}
      stand_in "$dir" "$branch" "$commit" "$source" || continue
    else
      source=$run/bundles/$bundle
      if [[ -e $dir/.git ]] && ! git -C "$dir" bundle verify --quiet "$source" 2>/dev/null; then
        problem "$name: its files do not fit the checkout here; it stays as it is"
        continue
      fi
    fi
    redirect "$source" "$url"
  done
}

# ------------------------------------------------------------ dot's init records

record_backup='' transaction_backup=''

# put_aside FROM NAME [VARIABLE]: move something out of the way. VARIABLE gets
# its new place before anything moves, so that whatever ends this script after
# that can put it back.
put_aside() {
  local from=$1 to
  to=$(offline_state)/$2.$(date +%Y%m%dT%H%M%S).$$
  (umask 077 && mkdir -p -- "$(offline_state)") || return
  [[ -z ${3:-} ]] || printf -v "$3" %s "$to"
  set_aside+=("$from"$'\t'"$to")
  mv -T -- "$from" "$to"
}

# dot refuses every command because a failed `dot init` left a transaction for
# a client that was replaced since. With it out of the way, dot accepts the
# client; if not, it goes back.
reinit() {
  local transaction verdict
  transaction=$(dot_state)/init/transaction
  say "Moving dot's stale init transaction aside"
  put_aside "$transaction" init-transaction transaction_backup || stop 'the init transaction could not be moved'
  verdict=$(dot_gate)
  if [[ $verdict != ok ]]; then
    restore_records
    stop "dot does not accept ~/.dotfiles without the init transaction ($verdict); it is back in place"
  fi
  transaction_backup=
}

# dot's documented way to accept a replaced client after a completed init:
# without the completed record, `dot init` adopts what is there.
adopt() {
  local completed transaction verdict origin branch
  completed=$(dot_state)/init/completed
  transaction=$(dot_state)/init/transaction
  IFS=$'\t' read -r origin branch _ _ < <(adopt_inputs)
  say "Moving dot's record of the replaced client aside"
  put_aside "$completed" init-completed record_backup || stop 'the init record could not be moved'
  if [[ -e $transaction || -L $transaction ]]; then
    if ! put_aside "$transaction" init-transaction transaction_backup; then
      restore_records
      stop 'the init transaction could not be moved'
    fi
  fi
  verdict=$(dot_gate)
  if [[ $verdict != ok ]]; then
    restore_records
    stop "dot does not accept ~/.dotfiles without its old record ($verdict); the record is back in place"
  fi
  say 'dot init: adopting ~/.dotfiles'
  run_dot init --yes --branch "$branch" "$origin" || true
  if [[ $(dot_gate) == ok && (-e $completed || -e $transaction) ]]; then
    # A new record exists now, so the old ones are only a keepsake.
    record_backup='' transaction_backup=''
  else
    local left
    for left in "$completed" "$transaction"; do
      [[ ! -e $left && ! -L $left ]] || put_aside "$left" "adopt-left-${left##*/}" || true
    done
    restore_records
    problem 'dot could not adopt ~/.dotfiles; its old record is back in place'
    exit 1
  fi
}

# Put back what adopt or reinit moved, unless dot has written a record since.
restore_records() {
  local completed transaction
  completed=$(dot_state)/init/completed
  transaction=$(dot_state)/init/transaction
  if [[ -n $transaction_backup && -e $transaction_backup && ! -e $transaction && ! -L $transaction ]]; then
    mv -T -- "$transaction_backup" "$transaction" && transaction_backup=
  fi
  if [[ -n $record_backup && -e $record_backup && ! -e $completed && ! -L $completed ]]; then
    mv -T -- "$record_backup" "$completed" && record_backup=
  fi
  if [[ -e $transaction_backup || -e $record_backup ]]; then
    echo "old init records stay in $(offline_state)"
  fi
}

# ----------------------------------------------------------------------- update

# Another update may hold dot's lock (exit 75): wait for it, ten minutes at most.
run_dot() {
  local code end=$((SECONDS + ${DOT_OFFLINE_LOCK_WAIT:-600}))
  while :; do
    code=0
    # A server can have been started while this waited.
    [[ -z $(servers) ]] || export DOT_SHDEPS_PRUNE=never
    "$RUN_DOT" "$@" </dev/null 9>&- || code=$?
    if ((code != 75 || SECONDS >= end)); then
      return "$code"
    fi
    echo 'another dot update is running here; trying again in 10 seconds'
    sleep 10
  done
}

# Remove what a pull leaves behind that was cut off, for example by a full disk;
# dot would skip the repository because of it, now and every time after.
clear_leftovers() {
  local entry dir
  for entry in "${plan_repos[@]}"; do
    dir=$(repo_path "${entry%%$'\t'*}")
    [[ $(unfinished "$dir") == leftover ]] || continue
    dir=$(rgit "$dir" rev-parse --absolute-git-dir)
    echo "removing what an interrupted pull left in $dir"
    rm -rf -- "${dir:?}/rebase-merge" "${dir:?}/index.lock"
  done
}

move_stale_hooks() {
  local entry path
  for entry in ${plan_stale[@]+"${plan_stale[@]}"}; do
    IFS=$'\t' read -r path _ <<<"$entry"
    put_aside "$HOME/$path" "${path##*/}" || stop "$path could not be moved"
  done
}

# Succeeds when dot went through all of its stages.
judge_update() {
  local code=$1 started=$2 when='' outcome='' stages='' kind stage item detail failure
  read -r when outcome _ stages <"$(dot_state)/update.last-run" 2>/dev/null || true
  if ! [[ $when =~ ^[0-9]+$ ]] || ((when < started)); then
    problem "dot update did not run (exit $code)"
    return 1
  fi
  [[ $outcome != ok ]] || return 0
  failure=$(dot_state)/update.last-failure
  while IFS=$'\t' read -r kind stage item detail; do
    case $kind in
      item) printf 'failed\t%s\t%s\t%s\n' "$stage" "$item" "$detail" >>"$run/failed" ;;
      more) printf 'more\t%s\t%s\n' "$stage" "$item" >>"$run/failed" ;;
    esac
  done < <(tail -n +2 -- "$failure" 2>/dev/null)
  [[ -s $run/failed ]] || problem "dot update ended with '$outcome' in ${stages:-an unknown step} (exit $code)"
  [[ $outcome == degraded ]]
}

# ----------------------------------------------------------------------- checks

check_servers() {
  local server kind pid start child
  while read -r kind pid start; do
    [[ $(start_of "$pid") == "$start" ]] || problem "the $kind server $pid no longer runs"
  done < <(cut -d' ' -f1-3 "$run/servers-before")
  while read -r server child start; do
    [[ $(start_of "$child") == "$start" ]] ||
      problem "a pane of server $server ended during the update (process $child)"
  done <"$run/panes-before"
}

note_servers() {
  local kind pid start line
  servers >"$run/servers-before"
  : >"$run/panes-before"
  while read -r kind pid start; do
    while read -r line; do
      printf '%s %s\n' "$pid" "$line"
    done < <(panes "$pid") >>"$run/panes-before"
  done <"$run/servers-before"
}

check_repos() {
  local entry name new
  for entry in "${plan_repos[@]}"; do
    IFS=$'\t' read -r name _ _ new <<<"$entry"
    [[ $(rgit "$(repo_path "$name")" rev-parse --verify --quiet HEAD) == "$new" ]] ||
      problem "the $name repository is not at the new commit"
  done
}

# within SECONDS COMMAND...: run a check and put what it says into $said. Through
# a file, because a program that it leaves behind would keep a pipe open, and
# this script would wait for that one instead.
within() {
  local limit=$1 code=0
  shift
  timeout -k 10 "$limit" "$@" </dev/null >"$run/said" 2>&1 9>&- || code=$?
  said=$(<"$run/said")
  return "$code"
}

check_doctor() {
  local said
  say 'dot doctor'
  if ! within 300 "$(command -v dot)" doctor; then
    printf '%s\n' "$said"
    problem 'dot doctor reports problems'
  else
    # The last line may only close a frame.
    printf '%s\n' "$said" | grep '[[:alnum:]]' | tail -n 1 || true
  fi
}

# New shells as a login would start them, but without a terminal and opted out
# of joining a session. `+Z`: without a terminal zsh has no line editor, and
# some integrations complain about that.
check_logins() {
  local shell said
  local -a clean=(env -i HOME="$HOME" USER="$(id -un)" LOGNAME="$(id -un)" LANG="${LANG:-C}"
    XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}" PATH=/usr/local/bin:/usr/bin:/bin TERM=dumb NO_MUX=1 NO_TMUX=1 TMUX_TMPDIR=/dev/null)
  say 'New login shells'
  for shell in bash zsh; do
    command -v "$shell" >/dev/null 2>&1 || continue
    local -a call=(bash -lc true)
    [[ $shell == bash ]] || call=(zsh +Z -lic exit)
    if within "${DOT_OFFLINE_LOGIN_LIMIT:-120}" "${clean[@]}" "${call[@]}"; then
      echo "$shell: ok"
    else
      problem "a new $shell login shell fails"
    fi
    [[ -z $said ]] || printf '%s\n' "$said" | sed 's/^/  | /'
  done
}

# Remember which release each program got, together with the version that shdeps
# shows for it, because version texts do not always resemble the release's name.
# A release that changed nothing gets a count, so that one that does not start
# here is not sent again and again, but one bad moment does not hold it back.
note_releases() {
  local noted='' entry name tag before after old_tag old_failures failures
  # shdeps stopped before it came to the programs, so there is nothing to learn.
  if grep -q -e "^failed"$'\t'"tools"$'\t'"shdeps"$'\t' -e "^failed"$'\t'"provider"$'\t' "$run/failed" 2>/dev/null; then
    return 0
  fi
  if [[ -r $(offline_state)/releases ]]; then
    noted=$(<"$(offline_state)/releases")
  fi
  for entry in ${plan_releases[@]+"${plan_releases[@]}"}; do
    IFS=$'\t' read -r name tag <<<"$entry"
    before=$(version_in "$run/versions-before" "$name")
    after=$(version_in "$run/versions-after" "$name")
    failures=0
    if [[ $before == "$after" ]]; then
      old_tag='' old_failures=''
      # No here-documents: some versions of Bash put them into a file.
      IFS=$'\t' read -r old_tag old_failures < <(printf '%s\n' "$noted" |
        awk -F'\t' -v name="$name" '$1 == name { tag = $2; count = $5 } END { print tag "\t" count }') || true
      [[ $old_tag == "$tag" && $old_failures =~ ^[0-9]+$ ]] || old_failures=0
      failures=$((old_failures + 1))
    fi
    noted=$(printf '%s\n' "$noted" | awk -F'\t' -v name="$name" 'NF && $1 != name') || return
    noted+=$'\n'$name$'\t'$tag$'\t'$before$'\t'$after$'\t'$failures
  done
  printf '%s\n' "$noted" | sed '/^$/d' | sort | keep releases
}

version_in() { field "$(awk -v name="$2" '$1 == name { $1 = $2 = $3 = ""; sub(/^ +/, ""); print; exit }' "$1")"; }

# ------------------------------------------------------------------------- main

apply() {
  local started code=0 log usual_umask listed=yes
  usual_umask=$(umask)
  umask 077
  # Not in the run folder, which is gone before the last program starts.
  cd -- "$HOME" || exit
  # Held for as long as this process lives, however it ends. The programs
  # started below do not get it, so nothing that outlives us can hold it.
  exec 9>>"$(offline_cache)/lock"
  # Another look at this host holds it for a moment.
  if ! flock -w 10 9; then
    echo 'another dot-offline run is at work on this host'
    rm -rf -- "$run"
    exit 3
  fi
  read_earlier
  trap leave EXIT
  trap 'exit 130' HUP INT TERM
  printf '%s\n' "${run##*/run.}" >"$(offline_cache)/current"
  # Nobody else is at work, so other run folders are leftovers.
  local folder
  for folder in "$(offline_cache)"/run.*; do
    [[ $folder == "$run" || ! -d $folder ]] || rm -rf -- "$folder"
  done
  for log in "$(offline_state)"/log.*; do
    [[ $log == "$(offline_state)/log.${run##*/run.}" ]] || rm -f -- "$log"
  done
  read_plan

  # No program of this run may reach the user's sessions.
  unset TMUX TMUX_PANE
  export TMUX_TMPDIR=/dev/null DOTFILES_KEEP_SESSIONS=1
  export SHDEPS_RELEASE_DIR=$run/releases SHDEPS_REMOTE_TTL=0
  # Programs that nothing declares any more can still be in use in a session.
  [[ -z $plan_prune ]] || export DOT_SHDEPS_PRUNE=$plan_prune
  if [[ -e $run/own-tmp ]]; then
    export TMPDIR=$run/tmp
    mkdir -p -- "$TMPDIR"
  fi

  say 'Checking that nothing changed since the plan'
  same_servers
  same_repos
  same_records
  same_hooks
  unpack cgraf78/dot dot "$run/new-dot" --version || stop 'the new dot does not start here'
  RUN_DOT=$run/new-dot/dot
  note_servers
  list_programs >"$run/versions-before" || listed=no
  umask "$usual_umask"

  # From here on things change. If this process gets no chance to say how it
  # ended, this is what the next run finds.
  problems=('the update was cut off')
  write_result '' || stop 'the outcome of an update could not be stored here; is the disk full?'
  problems=()

  [[ $plan_mode != reinit ]] || reinit
  if [[ $plan_mode != adopt && $(dot_gate) != ok ]]; then
    gate_message
    stop 'the new dot does not accept ~/.dotfiles'
  fi
  redirect_all
  clear_leftovers
  update_shdeps
  started=$(date +%s)
  move_stale_hooks
  [[ $plan_mode != adopt ]] || adopt
  say 'dot update'
  run_dot update ${plan_force:+-f} || code=$?
  RUN_DOT=''
  clear_leftovers
  list_programs >"$run/versions-after" || listed=no
  # Only after a complete update does an old version mean anything, and only
  # with both lists does a missing one.
  if judge_update "$code" "$started" && [[ $listed == yes ]]; then
    note_releases || problem 'the versions could not be noted'
  fi
  check_repos
  check_doctor
  check_logins
  check_servers
  ((${#problems[@]})) || status=ok
  finished=yes
  say "Done: $status"
}

apply
