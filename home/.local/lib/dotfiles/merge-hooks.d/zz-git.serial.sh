# shellcheck shell=bash
dot_hook_source merge-hooks.d/lib/compat.sh || return

# shellcheck shell=bash
# Keep the tracked XDG Git config in the effective global configuration stack,
# and keep `git config --global` from writing into it.
#
# A serial barrier on purpose: base's `github-transport` hook writes and removes
# ~/.gitconfig too. If the file went away between the check and the write below,
# Git would write the include into the shared config itself, which would then
# include itself and stop every git command. The `zz-` name puts this hook
# beside the other barriers at the end, where the parallel batch is over.

# Marks the ~/.gitconfig this hook creates. Git keeps comments when it adds
# settings, so the line still marks the file once it holds some.
_GIT_LOCAL_MARKER='# dotfiles: Git settings of this machine only, not tracked (keep this line)'

# Create ~/.gitconfig where there is none. Without it Git sends every
# `git config --global` write, also the ones of `git lfs install` and other
# tools, to ~/.config/git/config, which links into the overlay checkout. A home
# that takes no new file gets a warning, not a failed update: Git works there as
# it did before.
_git_create_local() {
  local file=$HOME/.gitconfig
  # Git ignores ~/.gitconfig while GIT_CONFIG_GLOBAL is set. A link counts as
  # existing even when its target is missing.
  [[ -z ${GIT_CONFIG_GLOBAL+x} && ! -e $file && ! -L $file ]] || return 0
  # noclobber creates the file exclusively: one that another program creates
  # at this moment stays as it is, and a link is never followed.
  (
    umask 077
    set -C
    printf '%s\n%s\n' "$_GIT_LOCAL_MARKER" \
      '# "git config --global" writes here. Shared settings: ~/.config/git/config' >"$file"
  ) 2>/dev/null && return 0
  [[ -e $file || -L $file ]] && return 0
  dot_hook_warn "    warning: could not create ~/.gitconfig; 'git config --global' would write into the dotfiles checkout"
}

# Whether ~/.gitconfig came from this hook, or is empty, and Git reads the
# managed file $1 beside it. Such a file needs no include: a second read would
# double settings with several values and override the ones of this machine.
_git_local_is_enough() {
  local file=$HOME/.gitconfig stack content
  [[ -f $file && ! -L $file ]] || return 1
  if [[ -s $file ]]; then
    content=$(<"$file") || return 1
    [[ $'\n'$content$'\n' == *$'\n'"$_GIT_LOCAL_MARKER"$'\n'* ]] || return 1
  fi
  stack=$(git config --includes --show-origin --list 2>/dev/null) || return 1
  [[ $stack == *"file:$1"$'\t'* ]]
}

merge() {
  _dot_tool_any_command git || return 0
  local managed="$HOME/.config/git/config"
  [[ -f "$managed" ]] || return 0

  local global_config
  if ! global_config=$(git config --global --includes --show-origin --list); then
    dot_hook_warn "    warning: could not inspect global Git config; skipping managed include"
    return 1
  fi

  # Git installations normally load the XDG file directly. Some hosts with an
  # existing ~/.gitconfig do not, so add an include only when the managed file
  # is absent from the resolved stack.
  case "$global_config" in
    *"file:$managed"$'\t'*)
      _git_create_local
      return
      ;;
  esac
  # `--global` leaves the XDG file out as soon as ~/.gitconfig exists, although
  # Git itself reads both.
  _git_local_is_enough "$managed" && return 0

  dot_hook_log "  Git"
  local include_path
  # shellcheck disable=SC2088 # Git expands this portable path when reading it.
  include_path='~/.config/git/config'
  if ! git config --global --add include.path "$include_path"; then
    dot_hook_warn "    warning: could not add the managed global Git config include"
    return 1
  fi
}
