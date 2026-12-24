# shellcheck shell=bash
# Shared fixture for the development merge-hook suites. It lives apart from
# the suites so each one sources only the setup, not another suite's body.

# shellcheck source=helpers.sh
. "${BASH_SOURCE[0]%/*}/helpers.sh" || exit 1

# Build the isolated home shared by the development merge-hook suites and
# load the public Dot hook API into it. The VS Code blocks run as their own
# suites (vscode-merges*.sh, vscode-signature-merges.sh) so `dot test` can
# overlap them with the rest.
_dev_merges_setup() {
  set +e +u
  local owner_root
  owner_root=$(_dev_repo_root)
  REAL_HOME=$owner_root/home
  TEST_HOME=$(_tmpdir)
  DOT_TEST_SOURCE_HOME=$REAL_HOME
  export REAL_HOME TEST_HOME DOT_TEST_SOURCE_HOME
  mkdir -p "$TEST_HOME"
  HOME=$TEST_HOME
  DOT_QUIET=0
  export HOME DOT_QUIET
  unset XDG_CONFIG_HOME XDG_STATE_HOME XDG_CACHE_HOME
  mkdir -p "$TEST_HOME/.config"
  cp -R "$REAL_HOME/.config/dot" "$TEST_HOME/.config/dot"
  DOT_TEST_SLEY_ROOT=$TEST_HOME/provider-sley
  mkdir -p "$DOT_TEST_SLEY_ROOT/share/sley/vscode/sley-tools-0.0.1"
  cat >"$DOT_TEST_SLEY_ROOT/share/sley/vscode/sley-tools-0.0.1/package.json" <<'JSON'
{"name":"sley-tools","displayName":"Sley Tools","publisher":"cgraf","version":"0.0.1","engines":{"vscode":"^1.80.0"},"main":"./extension.js"}
JSON
  printf '%s\n' 'module.exports = { activate() {}, deactivate() {} };' \
    >"$DOT_TEST_SLEY_ROOT/share/sley/vscode/sley-tools-0.0.1/extension.js"
  export DOT_TEST_SLEY_ROOT
  merge_support_bin=$(_mock_bin)
  # Hooks compare files with `cmp -s`, which the capability fixture PATH does
  # not provide. Link a system cmp when one exists so hooks see real semantics
  # without a wrapper shell start per comparison (merges compare often);
  # otherwise emulate its contract (0 same, 1 different, 2 error), following
  # symlinks and ignoring file modes the way cmp does.
  local system_cmp
  for system_cmp in /usr/bin/cmp /bin/cmp; do
    [[ -x $system_cmp ]] && break
    system_cmp=
  done
  if [[ -n $system_cmp ]]; then
    ln -s "$system_cmp" "$merge_support_bin/cmp"
  else
    cat >"$merge_support_bin/cmp" <<'CMP'
#!/usr/bin/env bash
[[ ${1:-} != -s ]] || shift
[[ ${1:-} != -- ]] || shift
[[ -f $1 && -r $1 && -f $2 && -r $2 ]] || exit 2
left=$(git hash-object --stdin <"$1") || exit 2
right=$(git hash-object --stdin <"$2") || exit 2
[[ $left == "$right" ]]
CMP
    chmod +x "$merge_support_bin/cmp"
  fi
  PATH="$merge_support_bin:$PATH"
  export PATH
  # shellcheck source=load-merge-api.sh
  . "$REAL_HOME/.local/lib/dotfiles/tests/dev/load-merge-api.sh" || {
    _fail 'Development merge tests load the public Dot hook API'
    return 1
  }
}

# Print a mock bin directory whose tools first record the live config, so a
# test can prove which states a reader could have seen while a merge ran.
#
# Every state between two commands is recorded as a checksum line in $2. When
# file $3 is given and exists, the first command consumes it and applies its
# content to the live config, as another program saving its settings would.
# Args: $1 = live config, $2 = log file, $3 = optional pending outside write
_live_config_probe_bin() {
  local live=$1 log=$2 outside=${3:-} bin tool real
  bin=$(_mock_bin)
  : >"$log"
  for tool in jq python3 yq mv cp mktemp chmod; do
    real=$(type -P "$tool") || continue
    cat >"$bin/$tool" <<PROBE
#!/bin/sh
cksum <"$live" >>"$log" 2>/dev/null || echo missing >>"$log"
if [ -n "$outside" ] && [ -f "$outside" ] && [ "$tool" = jq ]; then
  for pending in "\${XDG_STATE_HOME:-\$HOME/.local/state}"/dot/overlays/dev/merge-receipts-v1/*.pending.json; do
    [ ! -f "\$pending" ] || [ ! -f "$outside" ] || {
      cat "$outside" >"$live"
      rm -f "$outside"
    }
  done
fi
exec "$real" "\$@"
PROBE
    chmod +x "$bin/$tool"
  done
  printf '%s\n' "$bin"
}

# Assert that a probed merge showed only the content before and after it.
# Args: $1 = label, $2 = log, $3 = checksum before, $4 = live config
_assert_live_config_two_states() {
  local after between
  after=$(cksum <"$4")
  between=$(sort -u "$2" | grep -vxF -e "$3" -e "$after")
  _assert_eq "$1" "" "$between"
}
