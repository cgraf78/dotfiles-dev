# shellcheck shell=bash
# Hook for google-java-format — formatter and lint-style checker for Java.
#
# Most Linux distros do not package this CLI, but upstream publishes a single
# all-deps JAR. The fallback uses an existing Java runtime and writes a tiny
# wrapper with that path pinned. dot update should not surprise small systems
# by installing a full JRE just to support an optional formatter.

_google_java_format_java() {
  shdeps_find_runtime \
    --path /opt/homebrew/opt/openjdk/bin \
    --path /usr/local/opt/openjdk/bin \
    --path /usr/bin \
    --path /usr/local/bin \
    java
}

exists() {
  command -v google-java-format &>/dev/null && return 0

  shdeps_reinstall && return 1
  shdeps_skipped google-java-format || return 1

  # If Java appears later, retry automatically instead of requiring the user
  # to know a skip marker exists.
  _google_java_format_java &>/dev/null && return 1
  return 0
}

version() {
  if ! command -v google-java-format &>/dev/null && shdeps_skipped google-java-format; then
    echo "skipped ($(shdeps_skip_reason google-java-format))"
    return 0
  fi
  google-java-format --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+[0-9.]*' | head -1
}

install() {
  shdeps_pkg_install_for_mgr \
    brew:google-java-format \
    pacman:google-java-format && exists && return 0

  local java
  java=$(_google_java_format_java) || {
    shdeps_log "  google-java-format skipped: Java runtime unavailable"
    shdeps_skip google-java-format "Java runtime unavailable"
    return 0
  }

  local release_root=https://github.com/google/google-java-format/releases
  local redirect latest_tag asset_url install_dir jar jar_tmp
  # The JAR name embeds the release version. Resolve the tag without REST
  # and accept only the same repository's vMAJOR.MINOR.PATCH tag URL.
  if ! redirect=$(shdeps_curl -fsS --no-location --no-netrc -H 'Authorization:' \
    -o /dev/null -w '%{redirect_url}' "$release_root/latest"); then
    shdeps_warn "  warning: google-java-format metadata download failed"
    return 1
  fi
  latest_tag=${redirect#"$release_root/tag/"}
  if [[ "$redirect" != "$release_root/tag/$latest_tag" || ! "$latest_tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    shdeps_warn "  warning: google-java-format latest release did not resolve to a supported tag"
    return 1
  fi
  asset_url="$release_root/download/$latest_tag/google-java-format-${latest_tag#v}-all-deps.jar"

  install_dir="$(shdeps_install_dir)/google-java-format"
  jar="$install_dir/google-java-format.jar"
  mkdir -p "$install_dir"
  jar_tmp=$(mktemp "$install_dir/.google-java-format.jar.XXXXXX") || {
    shdeps_warn "  warning: google-java-format asset staging failed"
    return 1
  }
  if ! shdeps_curl -fsSL --no-netrc -H 'Authorization:' "$asset_url" -o "$jar_tmp"; then
    rm -f -- "$jar_tmp"
    shdeps_warn "  warning: google-java-format asset download failed"
    return 1
  fi
  if ! mv -f -- "$jar_tmp" "$jar"; then
    rm -f -- "$jar_tmp"
    shdeps_warn "  warning: google-java-format asset publication failed"
    return 1
  fi

  # Pin the resolved Java path so an unrelated `java` later on PATH cannot
  # break the formatter; shdeps_write_wrapper handles the bin dir and chmod.
  shdeps_write_wrapper google-java-format "$java" -jar -- "$jar" >/dev/null || return 1
  shdeps_unskip google-java-format
}

uninstall() {
  rm -rf "$(shdeps_install_dir)/google-java-format"
  rm -f "$(shdeps_bin_dir)/google-java-format"
}
