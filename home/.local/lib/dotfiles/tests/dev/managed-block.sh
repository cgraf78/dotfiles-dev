# shellcheck shell=bash
# Test copy of the base helper in merge-hooks.d/lib/managed-block.sh, for
# fixtures that run without the base repository. Keep the two the same.

# Succeed when every managed block in FILE whose marker starts with PREFIX has
# its end line, or when there is no FILE.
_dot_managed_blocks_complete() {
  local file=$1 prefix=$2

  [[ -f $file ]] || return 0
  awk -v prefix="$prefix" '
    {
      start = index($0, prefix)
      if (!start) next
      exact = (start == 1 && / (begin|end)$/)
      $0 = substr($0, start)
      sub(/[ \t\r]+$/, "")
    }
    / begin$/ {
      if (open != "") { bad = 1; exit }
      open = substr($0, 1, length($0) - length(" begin"))
      strict = exact
      next
    }
    / end$/ && open != "" {
      if (open " end" != $0 || (strict && !exact)) { bad = 1; exit }
      open = ""
    }
    END { exit(bad || open != "") }
  ' "$file" && return 0
  dot_hook_warn "    warning: ${file/#"$HOME"/\~} is unreadable or has a \`$prefix\` block without its end line; file left unchanged, repair or delete that block by hand"
  return 1
}
