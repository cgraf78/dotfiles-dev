# shellcheck shell=bash
# The user's own Neovim setup with the files of this checkout and private state, for
# suites that need the installed plugins. Source after helpers.sh.

# Set EDITOR_HOME, EDITOR_NVIM and EDITOR_DATA. EDITOR_NVIM is empty without Neovim.
_editor_find() {
  EDITOR_HOME=${DOT_TEST_HOST_HOME:-$HOME}
  EDITOR_NVIM=${NVIM_TEST_BIN:-$(HOME=$EDITOR_HOME command -v nvim || true)}
  EDITOR_DATA=$EDITOR_HOME/.local/share/nvim
}

# Skip the suite where there is no such setup.
_editor_require() {
  [[ -n $EDITOR_NVIM && -d $EDITOR_DATA/lazy/LazyVim && -r $EDITOR_HOME/.config/nvim/init.lua ]] ||
    _test_skip_suite 'the editor needs Neovim with its installed plugins'
}

# Make a private folder for `_editor_write` with a short path, and put it into EDITOR_WORK.
# The caller removes it when it ends. A suite that is killed cannot do that, so the next one
# removes what is left here for more than a day, with the processes that still use it.
_editor_folder() {
  local base=/tmp old
  # The folder of the runner and the usual one of macOS are too long for a socket.
  [[ -w $base ]] || base=${DOT_TEST_SYSTEM_TMPDIR:-${TMPDIR:?}}
  for old in "$base"/navigation.*; do
    # Only what this function has made, for this user.
    [[ -d $old && ! -L $old && -O $old && -f $old/.editor-suite ]] || continue
    [[ -n $(find "$old/.editor-suite" -prune -mmin +1440) ]] || continue
    _editor_stop "$old"
    _cleanup_dir "$old" || true
  done
  EDITOR_WORK=$(mktemp -d "$base/navigation.XXXXXX")
  EDITOR_WORK=$(cd -- "$EDITOR_WORK" && pwd -P)
  CLEANUP_DIRS+=("$EDITOR_WORK")
  : >"$EDITOR_WORK/.editor-suite"
}

# $1: a private folder. Settings are copied, so that nothing can write through a link.
# Plugins and language servers are programs, and stay where they are. The path must be
# short, about 100 characters with everything below: a server that puts a socket there does
# not start otherwise.
_editor_write() {
  local work=$1 root name
  root=$(_dev_repo_root)/home
  mkdir -p "$work"/{config,data/nvim,state/dot/overlays/dev,tmp}
  mkdir -m 700 "$work/run"
  cp -RL "$EDITOR_HOME/.config/nvim" "$work/config/nvim"
  cp -R "$root/.config/nvim/." "$work/config/nvim/"
  for name in git mise sley; do
    [[ ! -d $EDITOR_HOME/.config/$name ]] || cp -RL "$EDITOR_HOME/.config/$name" "$work/config/$name"
  done
  # The setup installs missing parsers into `site`, so that is a copy, and no plugin and
  # no server is installed below.
  ln -s "$EDITOR_DATA/lazy" "$work/data/nvim/lazy"
  [[ ! -d $EDITOR_DATA/site ]] || cp -RL "$EDITOR_DATA/site" "$work/data/nvim/site"
}

# shellcheck disable=SC2034 # For the suites.
# What Neovim needs to stay in there: as arguments, before the files. The Lua server would
# write its logs into the folder where it is installed.
EDITOR_ARGUMENTS=(-n -i NONE
  --cmd 'lua vim.g.disable_session_restore = true; vim.g.plugin_install_disabled = true; vim.g.mason_disabled = true'
  --cmd 'lua if vim.lsp.config then vim.lsp.config("lua_ls", { cmd = { "lua-language-server", "--logpath=" .. vim.fn.stdpath("cache") .. "/lua_ls" } }) end')

# Run a command as the user would, with private state: _editor_run WORK NAME COMMAND...
# Ends the command after 150 seconds, and when this suite ends.
#
# Keep the real home: the setup finds its providers there. What the setup writes goes to the
# private folders. Servers can still touch files of their own, as they do for the user: Cargo
# its cache, and the Lua server a script in the folder where it is installed. Each NAME has a cache of its own, because editors that
# start together can read the compiled Lua files of each other half written.
_editor_run() {
  local work=$1 run=$1/run/$2 here downloads
  shift 2
  here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
  mkdir -m 700 "$run"
  cp -R "$work/state" "$run/state"
  # DotSlash keeps downloaded programs in the cache folder. Use the user's, so that nothing is
  # downloaded again. Where macOS keeps them does not change here.
  downloads=${DOTSLASH_CACHE:-$EDITOR_HOME/.cache/dotslash}
  [[ ! -d $downloads ]] || export DOTSLASH_CACHE=$downloads
  exec env -u TMUX -u HERDR_SOCKET_PATH -u HERDR_CLIENT_SOCKET_PATH \
    HOME="$EDITOR_HOME" TMPDIR="$work/tmp" TERM=xterm-256color NO_TMUX=1 NO_MUX=1 \
    NVIM_LAUNCHER_FORCE_NEW=1 MISE_TRUSTED_CONFIG_PATHS="$work:$EDITOR_HOME" \
    PATH="$PATH:$EDITOR_DATA/mason/bin" MISE_DATA_DIR="${MISE_DATA_DIR:-$EDITOR_HOME/.local/share/mise}" MISE_OFFLINE=1 \
    XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" \
    XDG_CACHE_HOME="$run/cache" XDG_STATE_HOME="$run/state" XDG_RUNTIME_DIR="$run" \
    python3 "$here/run-editor.py" 150 "$$" "$@"
}

# A suite can name processes here that are not its own to stop: an extended regular expression
# for the command line.
EDITOR_SHARED=

# Print the processes that the editors with the private folder $1 have started, one number in
# each line. The name of the folder is in the environment of each, also of one that has left
# the session of its editor.
_editor_processes() {
  local pid
  # Without the folder, the text below would match everything of this user.
  [[ -n $1 && -d $1/run ]] || return 0
  if [[ -r /proc/self/environ ]]; then
    { grep -lsF -- "=$1/run/" /proc/[0-9]*/environ || true; } | sed 's|^/proc/||; s|/.*||'
  else
    ps -A -E -ww -o pid=,command= | WORK=$1 awk 'index($0, "=" ENVIRON["WORK"] "/run/") { print $1 }'
  fi | while read -r pid; do
    [[ -n $EDITOR_SHARED && $(ps -ww -o args= -p "$pid") =~ $EDITOR_SHARED ]] || printf '%s\n' "$pid"
  done
}

# End them.
_editor_stop() {
  local pids
  mapfile -t pids < <(_editor_processes "$1")
  ((${#pids[@]} == 0)) || kill -KILL "${pids[@]}" 2>/dev/null || true
}
