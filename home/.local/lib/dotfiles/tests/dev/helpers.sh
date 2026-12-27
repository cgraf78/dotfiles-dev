#!/usr/bin/env bash
# helpers.sh — shared test framework for dotfiles tests.
#
# Source this file from test scripts to get assertion helpers,
# temp directory management, and a summary reporter.
#
# Usage:
#   . "${BASH_SOURCE[0]%/*}/dev/helpers.sh"
#   _assert_eq "description" "expected" "actual"
#   ...
#   _test_summary  # prints results, exits 0 or 1

PASS=0
FAIL=0
CLEANUP_DIRS=()

# Mark every suite, including suites run directly, so code that can reach
# outside the mock HOME can avoid touching the real host during WSL tests.
export DOT_TEST=1

# Tests import Python helpers directly from dot-managed config directories.
# Bytecode caches there look like stale user config after test runs, so keep
# tests from writing __pycache__ beside source fixtures.
export PYTHONDONTWRITEBYTECODE=1

# Drop the startup-file hooks a live shell exports: BASH_ENV makes every
# nested non-interactive bash load the user's env.d, and ENV does the same for
# interactive sh. Fixture children run with a stub PATH or HOME, so inheriting
# them loads the live environment into code under test, and a stub for a
# command env.d itself runs (a `#!/usr/bin/env bash` uname) recurses without
# end. Tests of startup files pass BASH_ENV or ENV to the child under test.
# The suite shell itself has already loaded env.d at startup, and zsh children
# still read $HOME/.zshenv, so use a fixture HOME or `zsh -f` where it matters.
unset BASH_ENV ENV

# Whether the suite runs inside Termux on Android; mirrors the base helper of
# the same name. The PREFIX spelling is the signal base's suites use.
_test_on_termux() {
  [[ ${PREFIX:-} == *com.termux*/usr ]]
}

# `env -i` argv for fixtures that need an empty environment; mirrors the base
# helper of the same name. Termux's Google Play build cannot execute binaries
# in app data directly: libtermux-exec, loaded through LD_PRELOAD, routes
# every exec through the system linker, so a child started with a bare
# `env -i` fails each exec it makes with EACCES. Only that library is kept,
# never a caller's own LD_PRELOAD.
DOT_TEST_ENV_CLEAN=(env -i)
# LD_PRELOAD is a colon- or space-separated list; keep only its exec shim.
IFS=': ' read -r -a _dot_test_preloads <<<"${LD_PRELOAD:-}"
for _dot_test_preload in ${_dot_test_preloads[@]+"${_dot_test_preloads[@]}"}; do
  if [[ $_dot_test_preload == /*/libtermux-exec*.so ]]; then
    DOT_TEST_ENV_CLEAN+=("LD_PRELOAD=$_dot_test_preload")
    break
  fi
done
unset _dot_test_preload _dot_test_preloads

# The system userland a fixture PATH ends with; mirrors the base helper of the
# same name. Termux has no userland of its own under /usr/bin or /bin, so its
# tools live in $PREFIX/bin, and Bash searches PATH itself.
DOT_TEST_SYSTEM_PATH=/usr/bin:/bin
_test_on_termux && DOT_TEST_SYSTEM_PATH=$PREFIX/bin:$DOT_TEST_SYSTEM_PATH

# `dot test` sets DOT_TEST_STYLE=1 for child suites when styled output is
# appropriate. Individual suites keep exporting NO_COLOR for deterministic tool
# output, so this opt-in is separate from NO_COLOR and only affects our harness
# status lines.
_DOT_TEST_PRETTY=false
[[ "${DOT_TEST_STYLE:-0}" = 1 ]] && _DOT_TEST_PRETTY=true

_test_style() {
  local color="$1"
  shift
  if $_DOT_TEST_PRETTY; then
    local sgr
    case "$color" in
      green) sgr='38;2;63;185;80' ;;
      red) sgr='38;2;248;81;73' ;;
      yellow) sgr='38;2;210;153;34' ;;
      dim) sgr='38;2;139;148;158' ;;
      bold) sgr='1' ;;
      *) sgr='0' ;;
    esac
    printf '\033[%sm%s\033[0m\n' "$sgr" "$*"
  else
    echo "$*"
  fi
}

# ---------------------------------------------------------------------------
# Assertions
# ---------------------------------------------------------------------------

_pass() {
  PASS=$((PASS + 1))
  if $_DOT_TEST_PRETTY; then
    _test_style green "  ✓ $1"
  else
    echo "  PASS: $1"
  fi
}
_fail() {
  FAIL=$((FAIL + 1))
  if $_DOT_TEST_PRETTY; then
    _test_style red "  ✗ $1" >&2
  else
    echo "  FAIL: $1" >&2
  fi
}

_assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    _pass "$desc"
  else
    _fail "$desc (expected '$expected', got '$actual')"
  fi
}

# Canonicalize a path for tests that care about filesystem identity rather than
# the exact spelling returned by macOS or libuv. In particular, temporary paths
# under /var may be reported as /private/var by some tools.
_test_realpath() {
  local path="$1" target directory basename canonical_directory

  if [[ -L $path ]]; then
    target=$(readlink "$path") || return 1
    case $target in
      /*) path=$target ;;
      *) path=${path%/*}/$target ;;
    esac
  fi

  if command -v realpath >/dev/null 2>&1; then
    realpath "$path" 2>/dev/null && return
  fi
  if [[ -d $path ]]; then
    (cd -P -- "$path" 2>/dev/null && pwd -P) && return
  fi

  directory=${path%/*}
  basename=${path##*/}
  [[ $directory != "$path" ]] || directory=.
  canonical_directory=$(cd -P -- "$directory" 2>/dev/null && pwd -P) || {
    printf '%s\n' "$path"
    return
  }
  if [[ $canonical_directory == / ]]; then
    printf '/%s\n' "$basename"
  else
    printf '%s/%s\n' "$canonical_directory" "$basename"
  fi
}

# Suites that execute host-installed binaries from a worktree HOME sometimes
# need the matching host shdeps tree too. Keep this opt-in instead of exporting
# shdeps from dot test globally: several low-level tests intentionally provide
# fixture SHDEPS_DIR/SHDEPS_GIT_DEV_DIR values and must not be overridden.
_test_use_host_shdeps() {
  local dependency_home="${DOT_TEST_HOST_HOME:-$HOME}"

  [[ -n "$dependency_home" ]] || return 0
  SHDEPS_CONF_DIR="$dependency_home/.config/shdeps"
  SHDEPS_HOOKS_DIR="$dependency_home/.config/shdeps/hooks.d"
  SHDEPS_STATE_DIR="$dependency_home/.local/state/shdeps"
  SHDEPS_INSTALL_DIR="$dependency_home/.local/share"
  SHDEPS_BIN_DIR="$dependency_home/.local/bin"
  SHDEPS_GIT_DEV_DIR="$dependency_home/git"
  export SHDEPS_CONF_DIR SHDEPS_HOOKS_DIR SHDEPS_STATE_DIR
  export SHDEPS_INSTALL_DIR SHDEPS_BIN_DIR SHDEPS_GIT_DEV_DIR
  unset SHDEPS_TEST_PLATFORM SHDEPS_TEST_HOST

  unset SHDEPS_LIB SHDEPS_DIR SHDEPS_LUA_DIR
  if [[ -f "$dependency_home/git/shdeps/shdeps.sh" ]]; then
    export SHDEPS_LIB="$dependency_home/git/shdeps/shdeps.sh"
    export SHDEPS_LUA_DIR="$dependency_home/git/shdeps/lua"
  elif [[ -f "$dependency_home/.local/share/shdeps/shdeps.sh" ]]; then
    export SHDEPS_DIR="$dependency_home/.local/share/shdeps"
    export SHDEPS_LUA_DIR="$dependency_home/.local/share/shdeps/lua"
  fi
}

_test_dot_root() {
  local host_home=${DOT_TEST_HOST_HOME:-$HOME} candidate

  for candidate in \
    "${DOT_TEST_DOT_ROOT:-}" \
    "$host_home/git/dot" \
    "$host_home/.local/share/cgraf78/dot"; do
    [[ -n $candidate && -r $candidate/lib/dot/public/api-version.sh ]] || continue
    (cd -P -- "$candidate" && pwd -P)
    return
  done
  return 1
}

_dev_repo_root() {
  local tests_dir=${DOT_TEST_TESTS_DIR:-} helper_source candidate helper_dir

  helper_source=$(_test_realpath "${BASH_SOURCE[0]}")
  case $helper_source in
    */home/.local/lib/dotfiles/tests/dev/helpers.sh)
      candidate=${helper_source%/home/.local/lib/dotfiles/tests/dev/helpers.sh}
      if [[ -f $candidate/.github/dot-test-suites.txt &&
        -d $candidate/home ]]; then
        printf '%s\n' "$candidate"
        return 0
      fi
      ;;
  esac

  case $tests_dir in
    */home/.local/lib/dotfiles/tests)
      printf '%s\n' "${tests_dir%/home/.local/lib/dotfiles/tests}"
      return 0
      ;;
  esac

  helper_dir=$(CDPATH='' cd "${BASH_SOURCE[0]%/*}" && pwd -P)
  (cd "$helper_dir/../../../../../.." && pwd -P)
}

# Load the public merge-extension API for tests that exercise client policy
# functions directly. Production still executes hooks in isolated workers;
# these unit tests intentionally keep the functions in-process so they can
# probe narrow adapters and failure paths without duplicating engine code.
_test_load_dot_merge_api() {
  local source_home=${DOT_TEST_SOURCE_HOME:-$HOME} dot_root

  dot_root=$(_test_dot_root) || return 1
  DOT_SOURCE_ROOT=$dot_root
  DOT_EXTENSIONS_DIR=$source_home/.local/lib/dotfiles
  export DOT_SOURCE_ROOT DOT_EXTENSIONS_DIR

  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/xdg.sh"
  # Post-cutover the engine-internal shell libraries live only in the
  # versioned public hook runtime; extension tests load that runtime.
  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/hook-runtime-v1/log.sh"
  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/hook-runtime-v1/temp.sh"
  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/hook-runtime-v1/merge-block.sh"
  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/hook-runtime-v1/families.sh"
  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/hook-runtime-v1/merge-hooks.sh"
  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/hook-runtime-v1/repos/overlays.sh"
  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/hook-runtime-v1/extension-trust.sh"
  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/hook-runtime-v1/hook-api.sh"
}

# Load the standalone doctor extension API for focused in-process tests.
# Production still runs each extension in a fresh worker; these tests use the
# same public API and trusted source resolver without importing coordinator
# internals.
#
# Args: $1 = extension home (required). There is deliberately no HOME
# fallback: the default result file lives under this root and the loader
# truncates it, so an implicit live or source HOME would be written to.
_test_load_dot_doctor_api() {
  local extension_home=${1:-} dot_root

  if [[ -z $extension_home ]]; then
    echo "test harness: _test_load_dot_doctor_api requires an extension home" >&2
    return 2
  fi

  dot_root=$(_test_dot_root) || return 1
  DOT_SOURCE_ROOT=$dot_root
  DOT_DOCTOR_RESULT_FILE=${DOT_DOCTOR_RESULT_FILE:-$extension_home/.doctor-results.tsv}
  export DOT_SOURCE_ROOT
  export DOT_DOCTOR_RESULT_FILE
  : >"$DOT_DOCTOR_RESULT_FILE"

  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/xdg.sh"
  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/hook-runtime-v1/repos/overlays.sh"
  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/hook-runtime-v1/extension-trust.sh"
  # shellcheck source=/dev/null
  . "$dot_root/lib/dot/public/hook-runtime-v1/doctor-api.sh"
  DOT_EXTENSIONS_DIR=$extension_home/.local/lib/dotfiles
  export DOT_EXTENSIONS_DIR
  dot_doctor_source doctor.d/lib/compat.sh || return 1
}

# Editor-policy suites should exercise the managed Neovim payload directly;
# dev-launchers-test owns the public wrapper. Resolve the host payload when a
# worktree HOME is active so this accommodation stays in test code.
_test_managed_nvim_bin() {
  local dependency_home="${DOT_TEST_HOST_HOME:-$HOME}"

  REPLY="$dependency_home/.local/share/neovim/neovim/bin/nvim"
  if [[ ! -x "$REPLY" || -d "$REPLY" ]]; then
    printf 'test harness: managed Neovim not found at %s\n' "$REPLY" >&2
    return 1
  fi
}

# Print a directory to put on PATH so that `git` runs the given executable.
_test_git_bin_dir() {
  local git=$1 dir

  # macOS's /usr/bin/git is a shim that looks up the active developer tools on
  # every call, which takes longer than most Git commands of a fixture. Use the
  # binary behind it. That binary cannot find its subcommands through a link,
  # so its own directory goes on PATH, and callers must not link to it either.
  if [[ ${OSTYPE:-} == darwin* && $git == /usr/bin/git ]]; then
    dir=$(env -u GIT_EXEC_PATH "$git" --exec-path 2>/dev/null) || dir=
    if [[ $dir == /* && -x $dir/git ]]; then
      printf '%s\n' "$dir"
      return 0
    fi
  fi
  dir=$(_mock_bin) || return 1
  ln -s "$git" "$dir/git" || return 1
  printf '%s\n' "$dir"
}

# Suites that exercise higher-level editor or dependency policy should not
# accidentally use a site-specific Git wrapper. By default the selected Git is
# first on PATH. The after-dotfiles mode keeps the tracked launcher first while
# making the selected Git its immediate backend, preserving integration
# coverage without invoking later site wrappers.
_test_prefer_system_git() {
  local mode="${1:-first}" candidate git_bin source_bin path_entry
  local -a candidates=()

  [[ "$mode" = first || "$mode" = after-dotfiles ]] || {
    echo "test harness: invalid system Git mode: $mode" >&2
    return 2
  }

  [[ -z "${DOT_TEST_SYSTEM_GIT:-}" ]] || candidates+=("$DOT_TEST_SYSTEM_GIT")
  candidates+=(/usr/bin/git /bin/git /opt/homebrew/bin/git)
  [[ -z "${PREFIX:-}" ]] || candidates+=("$PREFIX/bin/git")
  while IFS= read -r path_entry; do
    candidates+=("$path_entry")
  done < <(type -P -a git 2>/dev/null)

  source_bin="${DOT_TEST_SOURCE_HOME:-$HOME}/.local/bin"
  for candidate in "${candidates[@]}"; do
    [[ -x "$candidate" && ! -d "$candidate" ]] || continue
    [[ "$candidate" != "$source_bin/git" ]] || continue
    git_bin=$(_test_git_bin_dir "$candidate") || return 1
    if [[ "$mode" = after-dotfiles ]]; then
      case "$PATH" in
        "$source_bin") PATH="$source_bin:$git_bin" ;;
        "$source_bin:"*) PATH="$source_bin:$git_bin:${PATH#"$source_bin:"}" ;;
        *) PATH="$source_bin:$git_bin:$PATH" ;;
      esac
    else
      PATH="$git_bin:$PATH"
    fi
    export PATH
    return 0
  done

  echo "test harness: could not find a system Git executable" >&2
  return 1
}

# Core/bootstrap suites need the current shdeps implementation, but sourcing a
# development checkout lets its bootstrap pull and rebuild that shared checkout.
# Copy only the sourceable surface and resolved binary into this suite's temp
# root so parallel tests cannot mutate or race user-owned shdeps state.
_test_prepare_shdeps_snapshot() {
  local home source_dir="" binary="" candidate snapshot optional
  local head="" version="" git_root="" source_root=""

  for home in "$@"; do
    [[ -n "$home" ]] || continue
    for candidate in "$home/git/shdeps" "$home/.local/share/shdeps"; do
      if [[ -f "$candidate/install.sh" && -f "$candidate/shdeps.sh" ]]; then
        source_dir="$candidate"
        break 2
      fi
    done
  done
  if [[ -z "$source_dir" ]]; then
    echo "dot test: no shdeps implementation available for an isolated snapshot" >&2
    return 1
  fi

  source_root=$(cd -P -- "$source_dir" 2>/dev/null && pwd) || return 1
  git_root=$(git -C "$source_dir" rev-parse --show-toplevel 2>/dev/null || true)
  if [[ -n "$git_root" ]]; then
    git_root=$(cd -P -- "$git_root" 2>/dev/null && pwd) || return 1
  fi
  if [[ "$git_root" == "$source_root" ]]; then
    # A development checkout is authoritative. Never silently combine its
    # current shell API with an older installed binary or fallback release.
    head=$(git -C "$source_dir" rev-parse --short=8 HEAD 2>/dev/null) || {
      echo "dot test: could not resolve shdeps checkout HEAD: $source_dir" >&2
      return 1
    }
    for candidate in \
      "$source_dir/shdeps" \
      "$source_dir/target/release/shdeps" \
      "$source_dir/target/debug/shdeps"; do
      [[ -x "$candidate" ]] || continue
      version=$("$candidate" version 2>/dev/null || true)
      if [[ "$version" == *"$head"* ]]; then
        binary="$candidate"
        break
      fi
    done
  else
    for candidate in \
      "$source_dir/shdeps" \
      "$source_dir/target/release/shdeps" \
      "$source_dir/target/debug/shdeps"; do
      if [[ -x "$candidate" ]]; then
        binary="$candidate"
        break
      fi
    done
  fi
  if [[ -z "$binary" ]]; then
    if [[ -n "$head" ]]; then
      echo "dot test: shdeps checkout has no binary for HEAD $head; run cargo build --release --locked in $source_dir" >&2
    else
      echo "dot test: shdeps implementation has no runnable binary: $source_dir" >&2
    fi
    return 1
  fi

  snapshot=$(_tmpdir)
  cp "$source_dir/install.sh" "$source_dir/shdeps.sh" "$snapshot/" || return 1
  cp -L "$binary" "$snapshot/shdeps" || return 1
  chmod +x "$snapshot/shdeps" || return 1
  # Keep the isolated payload coherent with the public installer surface. In
  # particular, current install.sh publishes the Lua tree during activation;
  # omitting it would make snapshot-backed tests exercise an impossible release.
  for optional in completions lua man; do
    [[ -e "$source_dir/$optional" ]] || continue
    cp -R "$source_dir/$optional" "$snapshot/" || return 1
  done

  DOT_TEST_SHDEPS_SNAPSHOT="$snapshot"
  SHDEPS_LIB="$snapshot/shdeps.sh"
  SHDEPS_RUST_CLI="$snapshot/shdeps"
  export DOT_TEST_SHDEPS_SNAPSHOT SHDEPS_LIB SHDEPS_RUST_CLI
}

_assert_contains() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$actual" == *"$expected"* ]]; then
    _pass "$desc"
  else
    _fail "$desc (expected to contain '$expected', got '$actual')"
  fi
}

_assert_not_contains() {
  local desc="$1" unexpected="$2" actual="$3"
  if [[ "$actual" != *"$unexpected"* ]]; then
    _pass "$desc"
  else
    _fail "$desc (should not contain '$unexpected')"
  fi
}

_assert_colon_list_values_aligned() {
  local desc="$1" content="$2" marker="$3"
  local in_list=0 expected_col="" row_count=0
  local line label after_colon spaces col

  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "$marker" ]]; then
      in_list=1
      continue
    fi

    [[ "$in_list" -eq 1 ]] || continue
    [[ -n "$line" ]] || break

    if [[ "$line" != "  "*:* ]]; then
      _fail "$desc (unexpected list row '$line')"
      return
    fi

    label=${line%%:*}
    after_colon=${line#*:}
    spaces=${after_colon%%[! ]*}

    if [[ -z "$spaces" || "$spaces" == "$after_colon" ]]; then
      _fail "$desc (missing list spacing after '$label:')"
      return
    fi

    col=$((${#label} + 1 + ${#spaces}))
    if [[ -z "$expected_col" ]]; then
      expected_col=$col
    elif [[ "$col" -ne "$expected_col" ]]; then
      _fail "$desc (list starts at column $col, expected $expected_col: '$line')"
      return
    fi

    row_count=$((row_count + 1))
  done <<<"$content"

  if [[ "$row_count" -eq 0 ]]; then
    _fail "$desc (no rows found after '$marker')"
  else
    _pass "$desc"
  fi
}

_assert_exit() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" -eq "$actual" ]]; then
    _pass "$desc"
  else
    _fail "$desc (expected exit $expected, got $actual)"
  fi
}

_assert_file_exists() {
  local desc="$1" path="$2"
  if [[ -f "$path" ]]; then
    _pass "$desc"
  else
    _fail "$desc (file not found: $path)"
  fi
}

_assert_file_missing() {
  local desc="$1" path="$2"
  if [[ ! -f "$path" ]]; then
    _pass "$desc"
  else
    _fail "$desc (file should not exist: $path)"
  fi
}

_assert_file_content() {
  local desc="$1" expected="$2" path="$3"
  if [[ -f "$path" ]]; then
    local actual
    actual=$(cat "$path")
    if [[ "$actual" == "$expected" ]]; then
      _pass "$desc"
    else
      _fail "$desc (expected content '$expected', got '$actual')"
    fi
  else
    _fail "$desc (file not found: $path)"
  fi
}

# ---------------------------------------------------------------------------
# Temp directory management
# ---------------------------------------------------------------------------

# Suites find their neighbors through BASH_SOURCE. One that was started by a
# relative path would look for them in the start directory below, so start it
# again by its absolute path, with the options that `bash -x` or `bash -e` set.
# Bash names no function while the suite itself loads this file.
if [[ "$0" == */* && "$0" != /* && -z "${FUNCNAME[*]-}" &&
  "${BASH_SOURCE[1]:-}" == "$0" && -f "$PWD/$0" ]]; then
  _dot_test_options=${-//[!ex]/}
  exec "$BASH" ${_dot_test_options:+"-$_dot_test_options"} "$PWD/$0" "$@"
fi

_DOT_TEST_TMP_ROOT=$(mktemp -d) || {
  echo "failed to create test temp root" >&2
  exit 1
}
if [[ -z "$_DOT_TEST_TMP_ROOT" || ! -d "$_DOT_TEST_TMP_ROOT" ]]; then
  echo "mktemp returned invalid test temp root: $_DOT_TEST_TMP_ROOT" >&2
  exit 1
fi
# Tools report physical paths, and on macOS both /tmp and /var are links into
# /private. Resolve the folder once, so that each suite can compare with it.
_DOT_TEST_TMP_ROOT=$(cd -P -- "$_DOT_TEST_TMP_ROOT" && pwd -P) || exit 1
CLEANUP_DIRS+=("$_DOT_TEST_TMP_ROOT")

# An empty fixture path (`cd "$repo"`, `git -C "$repo"`) means the current
# directory. Were that a checkout, a fixture's `git config` or `git worktree`
# would change it. So every suite starts in an empty directory that is no
# repository. Git searches neither the temporary root nor what is above it,
# where TMPDIR can lie inside a repository. A suite must name a checkout to
# reach it.
if ! mkdir "$_DOT_TEST_TMP_ROOT/start" || ! cd "$_DOT_TEST_TMP_ROOT/start"; then
  echo "failed to enter the test start directory" >&2
  exit 1
fi
unset OLDPWD
export GIT_CEILING_DIRECTORIES="$_DOT_TEST_TMP_ROOT:${_DOT_TEST_TMP_ROOT%/*}"
DOT_TEST_ENV_CLEAN+=("GIT_CEILING_DIRECTORIES=$GIT_CEILING_DIRECTORIES")

# clean-env.sh explains why no suite keeps the HOME of its caller. This gives it an
# empty one, unless the suite has chosen its own before. A few suites do not
# start with that file, so do its part for them as well.
export DOT_TEST_SOURCE_HOME="${DOT_TEST_SOURCE_HOME:-${HOME:-}}"
export DOT_TEST_HOST_HOME="${DOT_TEST_HOST_HOME:-${HOME:-}}"
if [[ ${HOME:-} != /dev/null ]]; then
  for _dot_test_name in XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME XDG_RUNTIME_DIR; do
    _dot_test_tmp=${TMPDIR:-/tmp}
    [[ ${!_dot_test_name:-} == "${_dot_test_tmp%/}"/* ]] || unset "$_dot_test_name"
  done
  unset _dot_test_name _dot_test_tmp
fi
case ${HOME:-} in
  '' | /dev/null | "$DOT_TEST_SOURCE_HOME" | "$DOT_TEST_HOST_HOME")
    export HOME="$_DOT_TEST_TMP_ROOT/home"
    mkdir "$HOME" || exit 1
    ;;
esac
# A shorter name for the tree with the sources.
# shellcheck disable=SC2034 # read by the suites
REAL_HOME=$DOT_TEST_SOURCE_HOME

_tmpdir() {
  local d
  d=$(mktemp -d "$_DOT_TEST_TMP_ROOT/tmp.XXXXXX") || {
    echo "failed to create test temp directory" >&2
    exit 1
  }
  if [[ -z "$d" || "$d" != "$_DOT_TEST_TMP_ROOT"/* || ! -d "$d" ]]; then
    echo "mktemp returned invalid test temp directory: $d" >&2
    exit 1
  fi
  echo "$d"
}

_tmpfile() {
  local f
  f=$(mktemp "$_DOT_TEST_TMP_ROOT/file.XXXXXX") || {
    echo "failed to create test temp file" >&2
    exit 1
  }
  if [[ -z "$f" || "$f" != "$_DOT_TEST_TMP_ROOT"/* || ! -f "$f" ]]; then
    echo "mktemp returned invalid test temp file: $f" >&2
    exit 1
  fi
  echo "$f"
}

_cleanup_dir() {
  local d="$1" retries=2

  # Git can leave a short-lived asynchronous helper writing under the fixture
  # HOME after the command returns. Give that writer a bounded chance to exit;
  # a persistent leak still fails loudly on the final attempt.
  while ((retries > 0)); do
    rm -rf "$d" 2>/dev/null
    [[ ! -e "$d" && ! -L "$d" ]] && return 0
    retries=$((retries - 1))
    sleep 0.05
  done

  rm -rf "$d"
  if [[ -e "$d" || -L "$d" ]]; then
    echo "test cleanup did not remove: $d" >&2
    return 1
  fi
}

_cleanup() {
  local d status=0
  for d in "${CLEANUP_DIRS[@]+"${CLEANUP_DIRS[@]}"}"; do
    _cleanup_dir "$d" || status=$?
  done
  return "$status"
}

_cleanup_on_exit() {
  local status="$1" cleanup_status=0

  trap - EXIT
  _cleanup || cleanup_status=$?
  if ((status == 0 && cleanup_status != 0)); then
    status=$cleanup_status
  fi
  exit "$status"
}
trap '_cleanup_on_exit "$?"' EXIT

# Git treats inherited repository and configuration selectors as higher
# priority than the fixture's working directory and local configuration.
unset GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_DIR GIT_GRAFT_FILE
unset GIT_INDEX_FILE GIT_NAMESPACE GIT_NO_REPLACE_OBJECTS GIT_OBJECT_DIRECTORY
unset GIT_PREFIX GIT_QUARANTINE_PATH GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE
unset GIT_TEMPLATE_DIR GIT_WORK_TREE GIT_IMPLICIT_WORK_TREE
unset GIT_CONFIG GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_CONFIG_SYSTEM
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$_DOT_TEST_TMP_ROOT/gitconfig"

# ---------------------------------------------------------------------------
# Common test setup
# ---------------------------------------------------------------------------

# Create a mock HOME. Sets TEST_HOME and HOME.
_mock_home() {
  TEST_HOME=$(_tmpdir)
  export HOME="$TEST_HOME"
  # Clear caller-owned absolute roots so every tool uses its standard HOME
  # default. This also keeps nested fresh-HOME subprocesses isolated to their
  # own HOME instead of pinning them to the outer fixture's directories.
  unset XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
  unset MISE_DATA_DIR MISE_CONFIG_DIR MISE_STATE_DIR MISE_CACHE_DIR
  unset SHDEPS_CONF_DIR SHDEPS_HOOKS_DIR SHDEPS_STATE_DIR
  unset SHDEPS_INSTALL_DIR SHDEPS_BIN_DIR SHDEPS_GIT_DEV_DIR
  unset SHDEPS_DIR SHDEPS_BIN SHDEPS_LUA_DIR
  # Isolate tests from real user and system Git config (e.g. core.fsmonitor or
  # commit signing can spawn external processes). Use an empty writable global
  # file so fixture `git config --global` calls still succeed.
  export GIT_CONFIG_NOSYSTEM=1
  export GIT_CONFIG_GLOBAL="$TEST_HOME/.gitconfig-test"
  touch "$GIT_CONFIG_GLOBAL"
}

# Canonical git identity for test repos. Tests never assert on these values;
# they exist only so commits in fixtures have a valid author.
DOT_TEST_GIT_EMAIL="test@test.com"
DOT_TEST_GIT_NAME="Test"

# Set the test git identity on a repo. Pass the git invocation as arguments so
# any form works, e.g.:
#   _git_set_test_identity git -C "$dir"
#   _git_set_test_identity $GIT
#   _git_set_test_identity "${SOME_GIT_ARRAY[@]}"
_git_set_test_identity() {
  "$@" config user.email "$DOT_TEST_GIT_EMAIL"
  "$@" config user.name "$DOT_TEST_GIT_NAME"
}

# Create a temp bin directory for mock commands. Returns the path.
# IMPORTANT: callers must also run `export PATH="$dir:$PATH"` since
# $() runs in a subshell and the export here won't affect the caller.
_mock_bin() {
  local d
  d=$(_tmpdir)
  echo "$d"
}

# ---------------------------------------------------------------------------
# Portable timeout wrapper backed by the repository-required Python 3 runtime.
# One supervisor keeps timeout, signal, and process-group behavior identical on
# Linux and macOS.
# ---------------------------------------------------------------------------

_DOT_TEST_TIMEOUT=${DOT_TEST_TIMEOUT:-}
if [[ -z $_DOT_TEST_TIMEOUT ]]; then
  _DOT_TEST_PROVIDER_ROOT=$(_test_dot_root 2>/dev/null || true)
  _DOT_TEST_TIMEOUT=${_DOT_TEST_PROVIDER_ROOT:+$_DOT_TEST_PROVIDER_ROOT/lib/dot/public/test-timeout-v1}
fi

_with_provider_timeout() {
  local secs="$1"
  shift
  "$_DOT_TEST_TIMEOUT" "$secs" "$@"
}

_with_timeout() {
  local secs="$1"
  shift
  if [[ -x $_DOT_TEST_TIMEOUT ]]; then
    _with_provider_timeout "$secs" "$@"
  else
    echo "test timeout requires the standalone Dot timeout helper" >&2
    return 127
  fi
}

# ---------------------------------------------------------------------------
# Platform checks
# ---------------------------------------------------------------------------

# Check if prebuilt tool binaries will work on this platform. macOS
# ships native binaries; the concern is musl-based Linux (Alpine)
# where glibc-linked binaries fail.
_has_compatible_libc() {
  [[ "$(uname -s)" != "Linux" ]] && return 0
  # Do not use `grep -q` here: with pipefail enabled, grep can exit early
  # after a match and make verbose `ldd` implementations fail with SIGPIPE.
  ldd --version 2>&1 | grep -iE 'glibc|gnu libc' >/dev/null 2>&1
}
# Skip the entire test suite only on Linux libc variants that cannot run the
# prebuilt tools used by these fixtures. macOS remains in coverage.
_require_compatible_libc() {
  if ! _has_compatible_libc; then
    _test_skip_suite "$1 (requires glibc-compatible Linux libc)"
  fi
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

_test_skip_suite() {
  local reason=$1
  echo "SKIP: $reason"
  if [[ -n ${DOT_TEST_REPORTER:-} ]]; then
    "$DOT_TEST_REPORTER" skip "$reason" || exit 1
  fi
  exit 0
}

_test_summary() {
  echo ""
  if $_DOT_TEST_PRETTY; then
    local summary_color=green
    [[ $FAIL -ne 0 ]] && summary_color=red
    _test_style "$summary_color" "────────────────────────────────"
    if [[ $FAIL -eq 0 ]]; then
      _test_style green "✓ Results: $PASS passed, $FAIL failed"
    else
      _test_style red "✗ Results: $PASS passed, $FAIL failed"
    fi
    _test_style "$summary_color" "────────────────────────────────"
  else
    echo "================================"
    echo "Results: $PASS passed, $FAIL failed"
    echo "================================"
  fi
  if [[ -n ${DOT_TEST_REPORTER:-} ]]; then
    "$DOT_TEST_REPORTER" complete "$PASS" "$FAIL" || exit 1
  fi
  [[ $FAIL -eq 0 ]] && exit 0 || exit 1
}
