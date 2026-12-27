# shellcheck shell=bash
# Parts of the suites that send Checkrun's samples through a surface, such as an
# edit hook or the editor, and compare it with `checkrun`.

# These suites need the programs of this host, and Shdeps and mise find them through
# their settings. `dot test` gives every suite empty folders for those.
unset XDG_CONFIG_HOME XDG_DATA_HOME

# A provider was not found, for reason $1. Skip the suite where one of the programs $2...
# is not installed. Where all of them are, the setup or the suite is at fault, and a skip
# would hide that nothing was compared.
_surfaces_skip() {
  local reason=$1 name
  shift
  for name; do
    [[ -x ${DOT_TEST_HOST_HOME:-$HOME}/.local/bin/$name ]] || _test_skip_suite "$reason"
  done
  _fail "$reason. This host has $*, so the suite must run"
  _test_summary
  exit 1
}

# Print the checkout of provider $1, which has program $3: the one under test in
# compatibility runs, whose folder is $2, or the installed one.
_surfaces_provider() {
  local folder=$2 program
  if [[ -z $folder ]]; then
    program=$(HOME=${DOT_TEST_HOST_HOME:-$HOME} shdeps dep-file "cgraf78/$1" "$3" 2>/dev/null) || return
    folder=${program%"/$3"}
  fi
  [[ -x $folder/$3 ]] && printf '%s\n' "$folder"
}

# Write the samples of the Checkrun checkout $1 into the folder $2, and set
# `files` to their paths in $2/repo. $2/findings lists the expected findings.
_surfaces_write() {
  local file
  [[ -x $1/test/fixtures/surfaces.sh ]] ||
    _surfaces_skip 'this Checkrun has no samples for surfaces' checkrun
  "$1/test/fixtures/surfaces.sh" "$2" >/dev/null || return
  files=()
  while IFS= read -r file; do files+=("$file"); done < <(git -C "$2/repo" ls-files --others)
}

# Print the folders of the programs behind the shims of mise, if PATH has them,
# with a colon at the end. The shims would not find their settings in a scratch
# home, so ask once, without the network. FOLDER for what mise writes.
_surfaces_tool_paths() {
  local folders
  [[ $PATH == */shims* ]] || return 0
  folders=$(cd / && HOME=${DOT_TEST_HOST_HOME:-$HOME} MISE_OFFLINE=1 MISE_CACHE_DIR=$1/mise-cache \
    MISE_STATE_DIR=$1/mise-state mise bin-paths 2>/dev/null | paste -sd: -) || return 0
  [[ -z $folders ]] || printf '%s:\n' "$folders"
}
