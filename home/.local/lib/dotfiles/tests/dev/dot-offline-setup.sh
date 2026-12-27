#!/usr/bin/env bash
# Shared parts of the dot-offline suites: a host without internet, and stand-ins
# for everything around it.
#
# The host is a scratch home on this machine. Stand-ins for ssh, gh, dot and
# shdeps make a run need no network and no other program of these dotfiles; the
# host scripts, Git and the checks in between are the real ones. Each suite has a
# host and stand-ins of its own. Source after dev/helpers.sh.

# shellcheck disable=SC2034 # The suites read these.

root=$(_dev_repo_root)/home/.local
command_path=$root/bin/dot-offline
host_scripts=$root/lib/dotfiles/dot-offline/host

# The host's side needs Linux. Other systems only send.
missing_tool=
for tool in flock setsid sha256sum tar timeout; do
  PATH=$DOT_TEST_SYSTEM_PATH command -v "$tool" >/dev/null 2>&1 || missing_tool=$tool
done
# BusyBox has them, but without the options that the update needs.
[[ $(PATH=$DOT_TEST_SYSTEM_PATH ps --version 2>&1) == *procps* ]] || missing_tool=${missing_tool:-procps}
[[ $(PATH=$DOT_TEST_SYSTEM_PATH sha256sum --version 2>&1) == *coreutils* ]] || missing_tool=${missing_tool:-coreutils}
if [[ $(uname -s) != Linux || -n $missing_tool ]] || _test_on_termux; then
  missing_tool="a host to update needs Linux with util-linux${missing_tool:+ (no $missing_tool)}"
  # A suite that has tested something by now is no skipped one.
  ((PASS + FAIL)) || _test_skip_suite "$missing_tool"
  echo "SKIP: $missing_tool"
  _test_summary
fi

# The programs of the system for this side too: `test/run` offers fewer.
export PATH=$DOT_TEST_SYSTEM_PATH

fixture=$(_tmpdir)
stubs=$fixture/stubs
github=$fixture/github
sender=$fixture/sender
host=$fixture/host
ssh_log=$fixture/ssh.log
server=
hosts_file=$sender/.config/dot-offline/hosts
mkdir -p "$stubs" "$github" "${hosts_file%/*}" "$fixture/release"
git_as_test=(git -c user.name=test -c user.email=test@example.invalid -c init.defaultBranch=main)
# A fetch can leave Git tidying up in the background, in a folder that this test
# deletes. Both sides below get this setting too.
git config --file "$GIT_CONFIG_GLOBAL" maintenance.auto false
machine=$(uname -m)

# The command under a name in the test's own folder, by which end_all finds it.
ln -s "$command_path" "$fixture/dot-offline"
command_path=$fixture/dot-offline

# Nothing of a test may outlive it: no stand-in for a server, no update that goes
# on by itself after its connection was cut, and above all not the command: without
# the stand-ins it would find the real ssh. So this waits for the end of them all.
end_all() {
  local signal pids tries
  # shellcheck disable=SC2046 # One word for each process.
  kill $(jobs -p) 2>/dev/null
  for signal in TERM KILL; do
    for ((tries = 0; tries < 50; tries++)); do
      pids=$(pgrep -f -- "$fixture/" 2>/dev/null | grep -vx "$$")
      [[ -n $pids ]] || return 0
      # shellcheck disable=SC2086 # One word for each process.
      kill -"$signal" $pids 2>/dev/null
      sleep 0.1
    done
  done
}
trap 'set -- "$?"; end_all; _cleanup_on_exit "$1"' EXIT

# ------------------------------------------------------------------ stand-ins

# ssh: one host called `box`, whose home is a scratch folder. The file `break`
# names the step during which the connection ends.
cat >"$stubs/ssh" <<EOF
#!/usr/bin/env bash
control='' mode=run
printf '%s\n' "\$*" >>"$ssh_log"
while ((\$#)); do
  case \$1 in
    -o) [[ \$2 != ControlPath=* ]] || control=\${2#ControlPath=}; shift 2 ;;
    -O) mode=leave; shift 2 ;;
    -Nf) mode=login; shift ;;
    -G) echo "hostname \$3"; exit ;;
    -*) shift ;;
    *) break ;;
  esac
done
name=\$1; shift
[[ \$name == box* ]] || { echo "ssh: unknown host \$name" >&2; exit 255; }
case \$mode in
  login) : >"\$control"; exit ;;
  leave) rm -f "\$control"; exit ;;
esac
run=($(printf '%q ' "${DOT_TEST_ENV_CLEAN[@]}")HOME="$host" USER=me LOGNAME=me LANG=C TMPDIR="$fixture/tmp" PATH="$host/.local/bin:$DOT_TEST_SYSTEM_PATH"
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false bash -c "\$*")
# What happens on the host between the plan and the start.
if [[ -s $fixture/meanwhile && \$* == *"tar -xf"* ]]; then
  . "$fixture/meanwhile"
fi
if [[ -s $fixture/break ]]; then
  if [[ \$* == *"tar -xf"* ]]; then
    step=send
  else
    input=\$(cat)
    step=\$(sed -n 's/^# dot-offline.host.\([a-z]*\)\.sh .*/\1/p' <<<"\$input" | tail -n 1)
  fi
  if [[ \$step == "\$(<"$fixture/break")" ]]; then
    : >"$fixture/break"
    case \$step in
      send) head -c 4096 | "\${run[@]}" ;;
      look) ;;
      *) "\${run[@]}" <<<"\$input" | head -c 60 ;;
    esac
    exit 255
  fi
  [[ \$step == send ]] || exec "\${run[@]}" <<<"\$input"
fi
exec "\${run[@]}"
EOF

# gh: releases below $github/<owner>/<repo>; a repository with a file
# `unsigned` has no statement of its build.
cat >"$stubs/gh" <<EOF
#!/usr/bin/env python3
import json, re, sys
from pathlib import Path
root, words = Path("$github"), sys.argv[1:]
if words[:2] == ["attestation", "verify"]:
    sys.exit((root / words[4] / "unsigned").exists())
repo, asset, tag = re.fullmatch(
    r"repos/([^/]+/[^/]+)/releases(?:[?].*|/assets/(.*)|/tags/(.*))", words[-1]
).groups()
if asset:
    sys.stdout.buffer.write((root / repo / asset).read_bytes())
elif tag:
    releases = json.loads((root / repo / "releases.json").read_text())
    print(json.dumps(next(release for release in releases if release["tag_name"] == tag)))
else:
    try:
        print((root / repo / "releases.json").read_text())
    except FileNotFoundError:
        sys.exit("gh: Not Found (HTTP 404)")
EOF
# shellcheck disable=SC2016 # Expanded by the stand-in.
printf '#!/bin/sh\n[ "$1" = fetch ]\n' >"$stubs/dot"
chmod +x "$stubs"/*

# publish REPO TAG FILE: a release with one file on the stand-in for GitHub.
publish() {
  mkdir -p "$github/$1"
  cp "$3" "$github/$1/"
  python3 - "$1" "$2" "$3" >"$github/$1/releases.json" <<'EOF'
import hashlib, json, sys
from pathlib import Path
repo, tag, path = sys.argv[1], sys.argv[2], Path(sys.argv[3])
data = path.read_bytes()
asset = {
    "name": path.name, "size": len(data), "digest": "sha256:" + hashlib.sha256(data).hexdigest(),
    "url": f"https://api.github.com/repos/{repo}/releases/assets/{path.name}",
}
print(json.dumps([{"tag_name": tag, "draft": False, "prerelease": False, "assets": [asset]}]))
EOF
}

# pack REPO VERSION FOLDER: publish a folder as the build for this system.
pack() {
  local archive=$fixture/release/${1#*/}-$2-linux-$machine.tar.gz
  tar -czf "$archive" -C "$3" .
  publish "$1" "$2" "$archive"
}

# The program dot: enough of it for an update, in the order of a real one. It
# keeps the environment it gets.
make_dot() {
  local version=$1 folder=$2 installer=$3
  mkdir -p "$folder/support"
  printf 'install_sha256=%s\n' "$installer" >"$folder/support/shdeps.lock"
  printf '#!/usr/bin/env bash\nversion=%s\n' "$version" >"$folder/dot"
  cat >>"$folder/dot" <<'EOF'
state=$HOME/.local/state/dot shdeps=$HOME/.local/share/shdeps/shdeps
case "$*" in
  --version) echo "dot $version (config 1)" ;;
  'init --status')
    [ ! -e "$HOME/refuse" ] || { cat "$HOME/refuse" >&2; exit 1; }
    if grep -qs stale "$state/init/completed" ||
      { [ ! -e "$state/init/completed" ] && grep -qs stale "$state/init/transaction/record"; }; then
      echo 'dot: client Git directory no longer matches initialization identity' >&2
      echo 'dot: ~/.dotfiles was replaced or recreated since dot init' >&2
      exit 1
    fi ;;
  'init --yes --branch main https://github.com/cgraf78/dotfiles')
    [ ! -e "$HOME/no-adopt" ] || exit 1
    echo fresh >"$state/init/completed" ;;
  doctor) [ ! -e "$HOME/sick" ] ;;
  update | 'update -f')
    env | grep -E '^(TMUX_TMPDIR|DOTFILES_KEEP_SESSIONS|SHDEPS_RELEASE_DIR|DOT_SHDEPS_PRUNE)=' >"$HOME/seen-env"
    if [ -e "$HOME/locked" ]; then . "$HOME/locked"; rm "$HOME/locked"; exit 75; fi
    printf 'steer \033[2J the terminal\n'
    if [ -e "$HOME/hang" ]; then echo hanging; while [ -e "$HOME/hang" ]; do sleep 0.1; done; fi
    outcome=ok
    : >"$state/failure"
    git --git-dir="$HOME/.dotfiles" --work-tree="$HOME" pull -q --ff-only ||
      { outcome=fail; printf 'item\trepos\tbase\tpull failed\n' >>"$state/failure"; }
    git -C "$HOME/.dotfiles-extra" pull -q --ff-only || outcome=fail
    if ! "$shdeps" update >"$state/tools"; then
      [ $outcome = fail ] || outcome=degraded
      cat "$state/tools" >>"$state/failure"
    fi
    now=$(date +%s)
    { echo "$now $outcome manual"; cat "$state/failure"; } >"$state/update.last-failure"
    echo "$now $outcome manual$([ $outcome != degraded ] || echo ' tools')" >"$state/update.last-run"
    [ $outcome = ok ] ;;
  *) echo "unexpected: $*" >&2; exit 2 ;;
esac
EOF
  chmod +x "$folder/dot"
}

# The program shdeps: installs every release of the folder that it is given.
make_shdeps() {
  local version=$1 folder=$2
  mkdir -p "$folder"
  printf 'installer\n' >"$folder/install.sh"
  printf '{\n  "tag": "%s"\n}\n' "$version" >"$folder/.shdeps-install.json"
  printf '#!/usr/bin/env bash\nversion=%s\n' "$version" >"$folder/shdeps"
  cat >>"$folder/shdeps" <<'EOF'
share=$HOME/.local/share lock=$HOME/.config/shdeps/hooks.d/neovim-build.lock
unpack() {
  rm -rf "$2.new"
  mkdir -p "$2.new" && tar -xzf "$1" -C "$2.new" && rm -rf "$2" && mv "$2.new" "$2"
}
case $1 in
  version) echo "shdeps $version" ;;
  list)
    [ ! -e "$HOME/silent" ] || exit 1
    # This one answers only as long as nothing is being updated.
    if [ -e "$HOME/silent-later" ] && [ -n "${SHDEPS_RELEASE_DIR:-}" ]; then exit 1; fi
    # The real one notes what it finds out.
    notes=${SHDEPS_STATE_DIR:-$HOME/.local/state/shdeps}
    mkdir -p "$notes" && : >"$notes/note"
    printf 'NAME METHOD STATUS DETAILS\n---- ------ ------ -------\n'
    echo 'jq pkg missing'
    echo 'own/filtered github:repo skipped filtered out here'
    for repo in cgraf78/dot own/tool; do
      if [ -x "$share/$repo/${repo#*/}" ]; then
        echo "$repo github:release installed $("$share/$repo/${repo#*/}" --version | cut -d' ' -f2)"
      else
        echo "$repo github:release missing"
      fi
    done
    # Its hook only asks whether it is there.
    if [ -x "$share/own/editor/tool" ]; then
      echo "own/editor custom installed $("$share/own/editor/tool" --version | cut -d' ' -f2)"
    else
      echo 'own/editor custom missing'
    fi
    # A hook that installs one version calls any other one missing, except while
    # an update has no file for it.
    if [ -x "$share/neovim/neovim/tool" ]; then
      found=$("$share/neovim/neovim/tool" --version | cut -d' ' -f2) wanted=
      [ ! -e "$lock" ] || wanted=$(cut -d' ' -f1 "$lock" | head -n 1)
      if [ "${wanted:-$found}" = "$found" ] ||
        { [ -n "${SHDEPS_RELEASE_DIR:-}" ] && [ ! -e "$SHDEPS_RELEASE_DIR/neovim/neovim/$wanted" ]; }; then
        echo "neovim/neovim custom installed $found"
      else
        echo 'neovim/neovim custom missing'
      fi
    fi
    echo "own/tree github:repo $([ -e "$share/own/tree/.git" ] && echo installed || echo missing)" ;;
  self-update)
    [ ! -e "$HOME/keep-shdeps" ] || exit 1
    unpack "$(echo "$SHDEPS_RELEASE_DIR"/cgraf78/shdeps/*/shdeps-*.tar.gz)" "$SHDEPS_DIR" ;;
  update)
    (cd "$SHDEPS_RELEASE_DIR" && sha256sum --check --quiet SHA256SUMS) || exit 1
    for repo in cgraf78/dot own/tool; do
      for archive in "$SHDEPS_RELEASE_DIR/$repo"/*/*.tar.gz; do
        [ -f "$archive" ] && [ ! -e "$HOME/refuse-${repo#*/}" ] && unpack "$archive" "$share/$repo"
      done
    done
    if [ ! -x "$share/own/editor/tool" ]; then
      unpack "$(echo "$SHDEPS_RELEASE_DIR"/own/editor/*/*.tar.gz)" "$share/own/editor" ||
        printf 'item\ttools\town/editor\tcustom install failed\n'
    fi
    if [ -f "$lock" ]; then
      read -r _ repo tag <"$lock"
      for archive in "$SHDEPS_RELEASE_DIR/$repo/$tag"/nvim-linux-*.tar.gz; do
        [ -f "$archive" ] && [ ! -e "$HOME/refuse-neovim" ] && unpack "$archive" "$share/neovim/neovim"
      done
    fi
    # As the setup of Neovim does while no editor is open.
    rm -f "$share/neovim/versions/next"
    if [ -e "$share/own/tree/.git" ]; then
      git -C "$share/own/tree" pull -q --ff-only
    else
      git clone -q https://github.com/own/tree "$share/own/tree"
    fi || printf 'item\ttools\town/tree\tfailed\n'
    if [ -L "$HOME/.local/bin/tree" ] && [ ! -e "$HOME/keep-links" ]; then
      ln -sfn "$share/own/tree/bin/tree" "$HOME/.local/bin/tree"
    fi
    if [ -e "$HOME/no-setup" ]; then
      mkdir -p "$HOME/.local/state/shdeps/.pending-posts/own" && : >"$HOME/.local/state/shdeps/.pending-posts/own/tool"
    fi
    printf 'item\ttools\tjq\tneeds a package manager\n'
    exit 1 ;;
esac
EOF
  chmod +x "$folder/shdeps"
}

make_tool() {
  mkdir -p "$2"
  printf '#!/bin/sh\necho "tool %s"\n' "$1" >"$2/tool"
  chmod +x "$2/tool"
}

# ------------------------------------------------------------------ both sides

# The repositories as GitHub has them, first as old as the host.
upstream=$fixture/upstream
repos=(cgraf78/dotfiles cgraf78/dotfiles-extra own/tree)
commit() {
  "${git_as_test[@]}" -C "$1" add -A
  "${git_as_test[@]}" -C "$1" commit -qm "$2"
}
for repo in "${repos[@]}"; do
  "${git_as_test[@]}" init -q "$upstream/$repo"
  printf 'old\n' >"$upstream/$repo/content-${repo##*/}"
done
mkdir -p "$upstream/cgraf78/dotfiles/.config/shdeps/hooks.d/own"
cat >"$upstream/cgraf78/dotfiles/.config/shdeps/10.conf" <<'EOF'
cgraf78/dot github:release dot
own/tool    github:release tool
own/tree    github:repo
own/editor  custom
jq          pkg
EOF
# shellcheck disable=SC2016 # Only read, never run.
echo 'install() { shdeps_github_release_install own/editor tool own/editor "$link"; }' \
  >"$upstream/cgraf78/dotfiles/.config/shdeps/hooks.d/own/editor.sh"
for repo in "${repos[@]}"; do commit "$upstream/$repo" old; done
installer=$(printf 'installer\n' | sha256sum | cut -d' ' -f1)

build_host() {
  local home=$fixture/host-master base
  base=(git --git-dir="$home/.dotfiles")
  mkdir -p "$home/.local/bin" "$home/.local/state/dot" "$home/.local/share/own"
  git clone -q --bare "$upstream/cgraf78/dotfiles" "$home/.dotfiles"
  git clone -q "$upstream/cgraf78/dotfiles-extra" "$home/.dotfiles-extra"
  git clone -q --depth 1 "file://$upstream/own/tree" "$home/.local/share/own/tree"
  "${base[@]}" config core.bare false
  "${base[@]}" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
  "${base[@]}" fetch -q origin
  "${base[@]}" branch -q --set-upstream-to=origin/main main
  "${base[@]}" --work-tree="$home" checkout -q -f
  "${base[@]}" config core.worktree "$host"
  "${base[@]}" config remote.origin.url https://github.com/cgraf78/dotfiles
  git -C "$home/.dotfiles-extra" config remote.origin.url git@github.com:cgraf78/dotfiles-extra.git
  git -C "$home/.local/share/own/tree" config remote.origin.url https://github.com/own/tree
  make_dot 1.0 "$home/.local/share/cgraf78/dot" "$installer"
  make_shdeps 1.0 "$home/.local/share/shdeps"
  make_tool 1.0 "$home/.local/share/own/tool"
  make_tool 1.0 "$home/.local/share/own/editor"
  ln -s "$host/.local/share/cgraf78/dot/dot" "$home/.local/bin/dot"
  printf 'x\textra\n' >"$home/.local/state/dot/overlay-links"
  printf '100 ok manual\n' >"$home/.local/state/dot/update.last-run"
}
build_host
cp "$GIT_CONFIG_GLOBAL" "$sender/.gitconfig"

# The host's own process list: all of this machine, except for servers and
# editors of whoever runs this test.
cat >"$fixture/host-master/.local/bin/ps" <<EOF
#!/bin/sh
PATH=$DOT_TEST_SYSTEM_PATH ps "\$@" | grep -v -e 'tmux: server' -e herdr -e nvim
case "\$*" in *comm=*) cat "$fixture/servers" ;; esac
EOF
chmod +x "$fixture/host-master/.local/bin/ps"
# shellcheck disable=SC2016 # For the host's shell.
echo 'PATH=$HOME/.local/bin:$PATH' >"$fixture/host-master/.bash_profile"

# A fresh copy of that host.
new_host() {
  rm -rf "${host:?}" "${fixture:?}/tmp"
  cp -a "$fixture/host-master" "$host"
  mkdir -p "$fixture/tmp"
  : >"$fixture/break"
  : >"$fixture/meanwhile"
  : >"$fixture/servers"
  : >"$ssh_log"
}

for repo in "${repos[@]}"; do
  printf 'new\n' >"$upstream/$repo/content-${repo##*/}"
  commit "$upstream/$repo" new
done
make_dot 2.0 "$fixture/new/dot" "$installer"
make_shdeps 2.0 "$fixture/new/shdeps"
make_tool 2.0 "$fixture/new/tool"
pack cgraf78/dot 2.0 "$fixture/new/dot"
pack cgraf78/shdeps 2.0 "$fixture/new/shdeps"
pack own/tool 2.0 "$fixture/new/tool"
pack own/editor 2.0 "$fixture/new/tool"

git clone -q --bare "$upstream/cgraf78/dotfiles" "$sender/.dotfiles"
git clone -q "$upstream/cgraf78/dotfiles-extra" "$sender/.dotfiles-extra"
for repo in dotfiles dotfiles-extra; do
  git -C "$sender/.$repo" config remote.origin.url "https://github.com/cgraf78/$repo"
  git -C "$sender/.$repo" update-ref refs/remotes/origin/main refs/heads/main
done

# update ARGUMENT...: run the command as its user; sets $output and $code. With
# $answer set, it runs on a terminal, and that is the answer to its question.
update() {
  local -a terminal=()
  [[ -z ${answer+x} ]] || terminal=(python3 "$fixture/answer.py" "$answer")
  code=0
  output=$("${DOT_TEST_ENV_CLEAN[@]}" HOME="$sender" LANG=C.UTF-8 PATH="$stubs:$PATH" TMPDIR="$fixture" \
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://$upstream/.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/ \
    ${terminal[@]+"${terminal[@]}"} "$command_path" "$@" 2>&1 </dev/null) || code=$?
}
cat >"$fixture/answer.py" <<'EOF'
import os, pty, sys
seen, answer = b"", sys.argv[1].encode() + b"\n"
def read(fd):
    global seen, answer
    data = os.read(fd, 4096)
    seen += data
    if answer and b"[y/N]" in seen:
        os.write(fd, answer)
        answer = b""
    return data
status = pty.spawn(sys.argv[2:], read, lambda fd: b"")
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)
EOF
last_line() { printf '%s\n' "$output" | tail -n 1 | tr -d '\r'; }

# Every file and link of the host, to see any change. A login shell may write
# files into the home, and those say nothing about this tool.
new_host
"${DOT_TEST_ENV_CLEAN[@]}" HOME="$host" PATH="$DOT_TEST_SYSTEM_PATH" bash -lc true </dev/null >/dev/null 2>&1
login_files=$(diff -rq "$fixture/host-master" "$host" | sed -n "s|^Only in $host: ||p")
snapshot() {
  (cd "$host" && find . \( -type f -exec cksum {} + \) -o \( -type l -exec readlink {} + \) | sort) |
    grep -v -F -e '/nothing/' ${login_files:+-e "$login_files"}
}
version_of() { "$host/.local/share/$1" "$2" | cut -d' ' -f2; }
versions() {
  printf '%s ' "$(<"$host/content-dotfiles")" "$(<"$host/.dotfiles-extra/content-dotfiles-extra")" \
    "$(<"$host/.local/share/own/tree/content-tree")" "$(version_of cgraf78/dot/dot --version)" \
    "$(version_of shdeps/shdeps version)"
  version_of own/tool/tool --version
}
old='old old old 1.0 1.0 1.0'
new='new new new 2.0 2.0 2.0'
