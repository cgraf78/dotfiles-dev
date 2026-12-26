# shellcheck shell=bash
# dot-offline/host/look.sh - describe this host, read-only.
#
# Runs after common.sh. Prints one fact per line, fields separated by tabs; the
# other side parses them (dot_offline/look.py). It reads files and process
# lists, and runs only commands that change nothing: `git` reads,
# `dot init --status`, `dot --version` and `shdeps list`.

# `git status` would otherwise write the refreshed index.
export GIT_OPTIONAL_LOCKS=0

fact() {
  local out=$1 value
  shift
  for value in "$@"; do
    out+=$'\t'$(field "$value")
  done
  printf '%s\n' "$out"
}

look_system() {
  local space noexec=no probe
  fact home "$HOME" "$(id -un)" "$(uname -n | cut -d. -f1)"
  fact system "$(uname -s)" "$(uname -m)" "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}" \
    "$(git version 2>/dev/null | sed -n 's/^git version \([0-9][0-9.]*\).*/\1/p')"
  space=$(df -Pk -- "$HOME" 2>/dev/null | awk 'NR == 2 { print $4 }')
  fact space "${space:-0}"
  # Programs are tried where they are unpacked.
  if probe=$(findmnt -no OPTIONS -T "${TMPDIR:-/tmp}" 2>/dev/null) && [[ ,$probe, == *,noexec,* ]]; then
    noexec=yes
  fi
  fact tmp_noexec "$noexec"
  # With this setting of logind, the end of the connection also ends the update.
  fact kills_on_logout "$(busctl --system get-property org.freedesktop.login1 \
    /org/freedesktop/login1 org.freedesktop.login1.Manager KillUserProcesses 2>/dev/null | cut -d' ' -f2)"
  fact dirs "$(install_dir)" "$(bin_dir)"
  local tool missing=''
  for tool in awk cut df find flock grep ps sed setsid sha256sum sort stat tar tail timeout; do
    command -v "$tool" >/dev/null 2>&1 || missing+=" $tool"
  done
  # The small versions of BusyBox lack options that this needs. Above all their
  # `ps` cannot tell which tmux servers run, and none would be shown.
  [[ $(ps --version 2>&1) == *procps* ]] || missing+=' procps'
  [[ $(sha256sum --version 2>&1) == *coreutils* ]] || missing+=' coreutils'
  fact missing_tools "${missing# }"
}

look_repo() {
  local name=$1 dir head branch upstream url changed dirty=no state
  dir=$(repo_path "$name")
  [[ -e $dir ]] || return 0
  head=$(rgit "$dir" rev-parse --verify --quiet HEAD 2>/dev/null) || head=
  branch=$(rgit "$dir" symbolic-ref --quiet --short HEAD) || branch=
  upstream=$(rgit "$dir" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) || upstream=
  url=$(rgit "$dir" config --get remote.origin.url 2>/dev/null) || url=
  state=$(unfinished "$dir" 2>/dev/null) || state=unreadable
  # Where Git cannot tell, there may be edits that nobody would know of.
  changed=$(changes_in "$name" 2>/dev/null) || state=unreadable
  [[ -n $head ]] || state=unreadable
  [[ -z $changed ]] || dirty=yes
  fact repo "$name" "$head" "$branch" "$upstream" "$dirty" "$url" "$state"
}

look_dot() {
  local links dir line stage item detail kind failure last legacy
  if ! command -v dot >/dev/null 2>&1 && [[ ! -x $HOME/.local/bin/dot ]]; then
    fact dot ''
    return
  fi
  fact dot "$("$(dot_bin)" --version 2>/dev/null </dev/null | awk 'NR == 1 { print $2 }')"
  links=$(dot_state)/overlay-links
  if [[ -r $links ]]; then
    fact active "$(cut -f2 -- "$links" | sort -u | tr '\n' ' ')"
  else
    fact active '?'
  fi
  look_repo base
  for dir in "$HOME"/.dotfiles-*; do
    [[ -e $dir/.git ]] && look_repo "${dir#"$HOME/.dotfiles-"}"
  done
  fact gate "$(dot_gate)"
  while IFS= read -r line; do
    [[ -z $line ]] || fact gate_line "$line"
  done < <(gate_message)
  # shellcheck disable=SC2046 # Fields without spaces, split on purpose; a Git
  # directory with a space comes out wrong, and then the plan refuses it.
  fact init $(init_state)
  local origin branch live_origin live_branch
  IFS=$'\t' read -r origin branch live_origin live_branch < <(adopt_inputs)
  fact adopt "$origin" "$branch" "$live_origin" "$live_branch"
  # shellcheck disable=SC2046
  fact transaction $(txn_state)
  fact snapshot "$(adopt_snapshot)"
  legacy=$(legacy_valid) && legacy=ok
  fact legacy "$legacy"
  while read -r stage item detail; do
    fact hook "$stage" "$item" "$detail"
  done < <(untracked_hooks)
  last=$(head -n 1 -- "$(dot_state)/update.last-run" 2>/dev/null) || last=
  local when outcome trigger stages
  read -r when outcome trigger stages <<<"$last" || true
  fact last "${when:-}" "${outcome:-none}" "${stages:-}"
  # The failure record explains the last run only when its first line names it.
  failure=$(dot_state)/update.last-failure
  if [[ -r $failure && -n $last && $(head -n 1 -- "$failure") == "$when $outcome $trigger" ]]; then
    while IFS=$'\t' read -r kind stage item detail; do
      [[ $kind == item || $kind == more ]] && fact failure "$kind" "$stage" "$item" "$detail"
    done < <(tail -n +2 -- "$failure")
  fi
}

look_programs() {
  local dir url head branch upstream dep name method status details failures rows
  dir=$(install_dir)/shdeps
  if [[ -x $dir/shdeps ]]; then
    fact shdeps "$(sed -n 's/.*"tag": *"\([^"]*\)".*/\1/p' "$dir/.shdeps-install.json" 2>/dev/null | head -n 1)"
    if rows=$(list_programs); then
      while read -r name method status details; do
        [[ -z $name ]] || fact dep "$name" "$method" "$status" "$details"
      done < <(printf '%s\n' "$rows")
    else
      # Without its answer every program would look as if it were missing.
      fact shdeps_silent
    fi
  else
    fact shdeps ''
  fi
  # A program whose setup after the installation did not succeed keeps a file
  # here, and dot names only the first few failures.
  dir=$(shdeps_state)/.pending-posts
  if [[ -d $dir ]]; then
    while IFS= read -r name; do
      fact pending "${name#"$dir"/}"
    done < <(find "$dir" -type f ! -name '*|*' 2>/dev/null)
  fi
  # While shdeps updates a checkout, its commands lead to a copy of the old
  # version. They still do when that update was killed.
  while IFS= read -r url; do
    [[ $url == "$(install_dir)"/* ]] || continue
    name=${url#"$(install_dir)"/}
    fact old_command "${name%%/.git/*}"
  done < <(find -H "$(bin_dir)" -maxdepth 1 -type l -lname '*/.git/shdeps-previous/*' \
    -exec readlink {} + 2>/dev/null)
  # A new Neovim waits as `next` until an update finds no editor open.
  url=$(readlink -- "$(install_dir)/neovim/versions/next" 2>/dev/null) || url=
  if [[ -n $url && -d $(install_dir)/neovim/versions/$url ]]; then
    status=$(ps -u "$(id -u)" -o stat=,comm= 2>/dev/null | awk '$2 == "nvim" && $1 !~ /^Z/ { print "runs"; exit }')
    fact next neovim/neovim "$url" "${status:-closed}"
  fi
  for dir in "$(install_dir)"/*/*/; do
    dir=${dir%/}
    [[ -e $dir/.git && ! -L $dir ]] || continue
    dep=${dir#"$(install_dir)"/}
    url=$(git -C "$dir" config --get remote.origin.url 2>/dev/null) || continue
    head=$(git -C "$dir" rev-parse --verify --quiet HEAD) || continue
    branch=$(git -C "$dir" symbolic-ref --quiet --short HEAD) || branch=
    upstream=$(git -C "$dir" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) || upstream=
    fact checkout "$dep" "$head" "$branch" "$upstream" "$url"
  done
  # What this tool noted after its last run (see note_releases in apply.sh).
  if [[ -r $(offline_state)/releases ]]; then
    while IFS=$'\t' read -r name method status details failures; do
      fact noted "$name" "$method" "$status" "$details" "$failures"
    done <"$(offline_state)/releases"
  fi
}

# What runs in the servers, so that the user can judge whether now is a good time.
look_servers() {
  local kind pid start child
  while read -r kind pid start; do
    fact server "$kind" "$pid" "$start"
    while read -r child start; do
      fact pane "$pid" "$child" "$start"
    done < <(panes "$pid")
    ps -e -o pid=,ppid=,pgid=,user:32=,etimes=,args= 2>/dev/null | awk -v root="$pid" '
      { pid = $1; parent[pid] = $2; leads[pid] = ($1 == $3); user[pid] = $4; age[pid] = $5
        $1 = $2 = $3 = $4 = $5 = ""; sub(/^ +/, ""); gsub(/\t/, " "); args[pid] = substr($0, 1, 160)
        order[++n] = pid }
      # A shell gives each job a process group, so the leader of a group is what
      # somebody started, and not a helper that lives for a moment. Of a chain
      # of leaders, only the last says something; the others are shells.
      END {
        for (i = 1; i <= n; i++) {
          if (!leads[order[i]]) continue
          for (p = parent[order[i]]; p in parent && p != root; p = parent[p])
            if (leads[p]) { outer[p] = 1; break }
        }
        for (i = 1; i <= n; i++) {
          p = order[i]
          if (!leads[p] || outer[p]) continue
          for (q = parent[p]; q in parent && q != root; q = parent[q]) ;
          if (q == root) printf "job\t%s\t%s\t%s\t%s\t%s\n", root, p, user[p], age[p], args[p]
        }
      }'
  done < <(servers)
}

look_runs() {
  local lock dir
  lock=$(offline_cache)/lock
  if [[ -e $lock ]] && ! flock -n "$lock" true 2>/dev/null; then
    fact busy "$(cat -- "$(offline_cache)/current" 2>/dev/null)"
  fi
  for dir in "$(offline_cache)"/run.*/; do
    [[ -d $dir ]] && fact leftover "${dir%/}"
  done
  local key value
  if [[ -r $(offline_state)/result ]]; then
    while IFS=$'\t' read -r key value; do
      fact result "$key" "$value"
    done <"$(offline_state)/result"
  fi
}

# A greeting of the login shell may have left a line open.
echo
look_system
look_dot
look_programs
look_servers
look_runs
fact end
