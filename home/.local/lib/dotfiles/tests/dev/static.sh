# shellcheck shell=bash

# shellcheck source=helpers.sh
. "${BASH_SOURCE[0]%/*}/helpers.sh" || exit 1

dot_dev_static_test() {
  local owner_root root pass=0 fail=0

  owner_root=$(_dev_repo_root)
  root=$owner_root/home

  check_file() {
    local description=$1 path=$2
    if [[ -f $root/$path ]]; then
      printf 'PASS: %s\n' "$description"
      pass=$((pass + 1))
    else
      printf 'FAIL: %s (%s is missing)\n' "$description" "$path" >&2
      fail=$((fail + 1))
    fi
  }

  check_contains() {
    local description=$1 path=$2 pattern=$3
    if [[ -f $root/$path ]] && grep -F "$pattern" "$root/$path" >/dev/null; then
      printf 'PASS: %s\n' "$description"
      pass=$((pass + 1))
    else
      printf 'FAIL: %s (%s lacks %s)\n' "$description" "$path" "$pattern" >&2
      fail=$((fail + 1))
    fi
  }

  check_not_contains() {
    local description=$1 path=$2 pattern=$3
    if [[ -f $root/$path ]] && ! grep -F "$pattern" "$root/$path" >/dev/null; then
      printf 'PASS: %s\n' "$description"
      pass=$((pass + 1))
    else
      printf 'FAIL: %s (%s unexpectedly contains %s)\n' \
        "$description" "$path" "$pattern" >&2
      fail=$((fail + 1))
    fi
  }

  check_absent() {
    local description=$1 path=$2
    if [[ ! -e $root/$path ]]; then
      printf 'PASS: %s\n' "$description"
      pass=$((pass + 1))
    else
      printf 'FAIL: %s (%s still exists)\n' "$description" "$path" >&2
      fail=$((fail + 1))
    fi
  }

  check_equal() {
    local description=$1 expected=$2 actual=$3
    if [[ $actual == "$expected" ]]; then
      printf 'PASS: %s\n' "$description"
      pass=$((pass + 1))
    else
      printf 'FAIL: %s (expected %q, got %q)\n' \
        "$description" "$expected" "$actual" >&2
      fail=$((fail + 1))
    fi
  }

  check_file 'global Git configuration is dev-owned' .config/git/config
  check_contains 'advanced Git tooling is selected' .config/shdeps/30-dev.conf cgraf78/git-tools
  check_contains 'development checks are selected' .config/shdeps/30-dev.conf cgraf78/checkrun
  check_contains 'development Nvim plugins are additive' .config/nvim/lua/plugins/git-dev.lua diffview.nvim
  check_contains 'development Nvim extras use the ordered capability extension' \
    .config/nvim/lua/dotfiles/lazyvim_extras/dev.lua lazyvim.plugins.extras.dap.core
  check_contains 'development Nvim overrides use the ordered capability extension' \
    .config/nvim/lua/dotfiles/plugin_overrides/dev-tools.lua neovim/nvim-lspconfig
  check_contains 'workspace policy uses the ordered capability extension' \
    .config/nvim/lua/dotfiles/plugin_overrides/workspace-dev.lua opts_for_path
  check_contains 'Mason policy uses the final policy extension' \
    .config/nvim/lua/dotfiles/final_policy/mason.lua apply_lsp_policy
  check_absent 'filename-ordered dev overrides are retired' \
    .config/nvim/lua/plugins/zz-dev-extras.lua
  check_absent 'filename-ordered Mason policy is retired' \
    .config/nvim/lua/plugins/zz-mason-policy.lua
  check_absent 'filename-ordered workspace policy is retired' \
    .config/nvim/lua/plugins/workspace-dev.lua
  check_contains 'Lazygit docs use the native Termnav editor command' \
    .config/lazygit/README.md 'termnav nvim open'
  check_not_contains 'Lazygit docs retire the compatibility launcher name' \
    .config/lazygit/README.md 'nvim-tmux-open'
  check_contains 'VS Code shell alias remains dev-owned' .config/shell/interactive.d/70-dev-aliases.sh "alias vs='code'"
  check_contains 'Claude wrapper keeps explicit unsafe-mode policy' .config/shell/interactive.d/70-dev-aliases.sh dangerously-skip-permissions
  # shellcheck disable=SC2016 # AgentGuard expands this literal state prefix.
  check_contains 'Claude playbook restoration uses the published policy inventory' \
    .config/agentguard/playbooks.conf 'AGENTGUARD_PLAYBOOK_MANIFEST=$XDG_STATE_HOME/dot/agent-rules-sync-manifest-v1.tsv'
  check_not_contains 'Claude playbook restoration does not scan arbitrary files' \
    .config/agentguard/playbooks.conf AGENTGUARD_PLAYBOOK_DIR=
  check_contains 'Codex wrapper keeps explicit unsafe-mode policy' .config/shell/interactive.d/70-dev-aliases.sh dangerously-bypass-approvals-and-sandbox
  check_contains 'OpenCode interactive wrapper keeps automatic mode' .config/shell/interactive.d/70-dev-aliases.sh 'opencode --auto'
  # shellcheck disable=SC2016 # The assertion intentionally matches literal shell source.
  check_contains 'Muse exec policy keeps automatic mode' .config/shell/interactive.d/70-dev-aliases.sh 'command muse "$muse_cmd" --yolo'
  check_not_contains 'Checkrun schema payloads remain schema-validatable' .config/checkrun/ignore '*/.local/share/checkrun/schemas/*.schema.json'
  check_contains 'Checkrun schema payloads skip formatting only' .config/checkrun/format-ignore '*/.local/share/checkrun/schemas/*.schema.json'
  check_contains 'Checkrun schema payloads skip spelling only' .config/checkrun/spell-ignore '*/.local/share/checkrun/schemas/*.schema.json'
  check_file 'Grok Hive Memory skill is overlay-owned' \
    .config/dot/merge-hooks.d/grok-skill/hive-memory-attach/SKILL.md
  check_absent 'Hosts without Grok get no Grok directory' .grok
  check_contains 'Grok Hive Memory skill declares its name' \
    .config/dot/merge-hooks.d/grok-skill/hive-memory-attach/SKILL.md 'name: hive-memory-attach'
  check_contains 'gstack roster includes Grok' \
    .config/dot/merge-hooks.d/gstack/README.md Grok
  check_contains 'gstack roster includes Muse' \
    .config/dot/merge-hooks.d/gstack/README.md Muse

  # Agent rules for dev-owned tools ride with the tools, so hosts without
  # this overlay never load guidance for commands they do not have. Base
  # agent-rules-sync validates the composed set; these pin the contracts.
  local hm_rule=.config/agent-rules/rules.d/015-hive-memory.md
  local hm_playbook=.config/agent-rules/playbooks.d/hive-memory/hygiene.md
  local checkrun_playbook=.config/agent-rules/playbooks.d/checkrun/schema-associations.md
  local git_tools_playbook=.config/agent-rules/playbooks.d/git-tools/cleanup.md
  local pr_watch_playbook=.config/agent-rules/playbooks.d/git-tools/pr-watch.md
  check_contains 'Hive Memory rule declares its ID' "$hm_rule" \
    '<!-- agent-rule-id: dev-hive-memory-policy -->'
  check_contains 'Hive Memory rule uses the hm command' "$hm_rule" \
    "Hive Memory is available through the \`hm\` command"
  check_contains 'Hive Memory rule requires project-aware writes' "$hm_rule" \
    "pass \`--project <file-or-repo-path>\`"
  check_contains 'Hive Memory rule handles pending reminders' "$hm_rule" \
    'If a prompt or hook reminder says memory is pending'
  check_contains 'Hive Memory rule forbids secrets' "$hm_rule" \
    'Do not store secrets or sensitive credentials'
  check_contains 'Hive Memory rule routes to its hygiene playbook' "$hm_rule" \
    '/.config/agent-rules/playbooks.d/hive-memory/hygiene.md'
  check_contains 'Hive Memory hygiene declares its ID' "$hm_playbook" \
    '<!-- agent-rule-id: dev-hive-memory-hygiene -->'
  check_contains 'Hive Memory hygiene has a routed trigger' "$hm_playbook" \
    '<!-- agent-rule-trigger: Scoping, repairing, reconciling, retagging, troubleshooting, or auditing durable memory and its retrieval health -->'
  check_contains 'Hive Memory corrections supersede stale facts' "$hm_playbook" \
    'hm remember --supersedes <id>'
  check_contains 'Hive Memory metadata uses supported commands' "$hm_playbook" \
    'hand-edit stored records because'
  check_contains 'Hive Memory health separates retrieval dimensions' "$hm_playbook" \
    'Separate store reachability'
  check_contains 'gstack rule declares its ID' .config/agent-rules/rules.d/025-gstack.md \
    '<!-- agent-rule-id: dev-gstack-checkout -->'
  check_contains 'gstack rule names the checkout' .config/agent-rules/rules.d/025-gstack.md \
    '/.local/share/garrytan/gstack'
  check_contains 'Checkrun schema playbook declares its ID' "$checkrun_playbook" \
    '<!-- agent-rule-id: dev-checkrun-schema-associations -->'
  check_contains 'Checkrun schema playbook has a routed trigger' "$checkrun_playbook" \
    '<!-- agent-rule-trigger: Editing structured dotfiles config or adding a Checkrun schema association -->'
  check_contains 'Checkrun schema playbook names the association policy' \
    "$checkrun_playbook" '/.config/checkrun/associations.json'
  check_contains 'Checkrun schema playbook routes to the consumer checklist' \
    "$checkrun_playbook" '"Adding a Schema Association"'
  check_contains 'Checkrun README keeps the consumer checklist' \
    .config/checkrun/README.md '## Adding a Schema Association'
  check_contains 'git-tools cleanup playbook declares its ID' "$git_tools_playbook" \
    '<!-- agent-rule-id: dev-git-tools-cleanup -->'
  check_contains 'git-tools cleanup playbook has a routed trigger' "$git_tools_playbook" \
    '<!-- agent-rule-trigger: Landing a GitHub pull request or removing its merged branch and completed worktree -->'
  check_contains 'git-tools cleanup scopes removal with --worktree' "$git_tools_playbook" \
    "\`git cleanup-repo --no-update-base --worktree <worktree> --min-age 1\`"
  check_contains 'git-tools cleanup forbids --remove-worktrees' "$git_tools_playbook" \
    "Never pass \`--remove-worktrees\`, alone or with \`--worktree\`"
  check_contains 'git-tools landing names the core.worktree refusal' \
    "$git_tools_playbook" "\`core.worktree\`, such as the base dotfiles checkout of \`\$HOME\`"
  check_contains 'git-tools landing leaves live overlay checkouts to dot update' \
    "$git_tools_playbook" "Run \`dot update\` next to install what landed"
  check_contains 'git-tools cleanup reports kept worktrees instead of forcing' \
    "$git_tools_playbook" 'instead of forcing'
  check_contains 'git-tools pr-watch playbook declares its ID' "$pr_watch_playbook" \
    '<!-- agent-rule-id: dev-git-tools-pr-watch -->'
  check_contains 'git-tools pr-watch playbook has a routed trigger' "$pr_watch_playbook" \
    "<!-- agent-rule-trigger: Monitoring a GitHub pull request's checks to green -->"
  check_contains 'git-tools pr-watch playbook names the MCP tool' "$pr_watch_playbook" \
    'watch_pull_requests'
  check_contains 'git-tools pr-watch playbook uses native completion when supported' \
    "$pr_watch_playbook" 'run_in_background: true'
  check_contains 'git-tools pr-watch runs the waiting watcher' "$pr_watch_playbook" \
    "\`git pr-watch --wait <pr>...\`"
  check_contains 'git-tools pr-watch reports stalls instead of restarting' \
    "$pr_watch_playbook" 'report that instead of restarting the watch'
  check_contains 'git-tools pr-watch defers to a host network wrapper' \
    "$pr_watch_playbook" 'reachable only through a host wrapper, follow the on-demand'

  shell_fixture=$(_tmpdir)
  shell_bin=$shell_fixture/.local/bin
  mkdir -p "$shell_bin" "$shell_fixture/.config/gh" "$shell_fixture/.dotfiles"
  cat >"$shell_bin/git" <<'SH'
#!/bin/sh
if [ "${1:-}" = rev-parse ] && [ "${2:-}" = --absolute-git-dir ]; then
  printf '%s\n' "$GIT_MOCK_ABSOLUTE_DIR"
  exit 0
fi
exit 1
SH
  cat >"$shell_bin/lazygit" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >"$LAZYGIT_LOG"
SH
  cat >"$shell_bin/sley" <<'SH'
#!/bin/sh
exit 0
SH
  chmod +x "$shell_bin/git" "$shell_bin/lazygit" "$shell_bin/sley"

  lazygit_log=$(_tmpdir)/lazygit.log
  HOME="$shell_fixture" PATH="$shell_bin:$DOT_TEST_SYSTEM_PATH" \
    GIT_MOCK_ABSOLUTE_DIR="$shell_fixture/.dotfiles" LAZYGIT_LOG="$lazygit_log" \
    bash -c '. "$1"; lg log' _ "$root/.config/shell/interactive.d/70-dev-aliases.sh"
  check_equal 'Lazygit wrapper passes explicit base-dotfiles context' \
    "--git-dir=$shell_fixture/.dotfiles --work-tree=$shell_fixture log" \
    "$(<"$lazygit_log")"
  HOME="$shell_fixture" PATH="$shell_bin:$DOT_TEST_SYSTEM_PATH" \
    GIT_MOCK_ABSOLUTE_DIR="$shell_fixture/git/project/.git" LAZYGIT_LOG="$lazygit_log" \
    bash -c '. "$1"; lg log' _ "$root/.config/shell/interactive.d/70-dev-aliases.sh"
  check_equal 'Lazygit wrapper leaves normal repositories unmodified' log \
    "$(<"$lazygit_log")"

  alias_probe=$(bash -c '. "$1"; alias gl >/dev/null 2>&1; printf "gl=%s\n" "$?"; alias dl >/dev/null 2>&1; printf "dl=%s\n" "$?"; alias dll >/dev/null 2>&1; printf "dll=%s\n" "$?"' \
    _ "$root/.config/shell/interactive.d/70-dev-aliases.sh")
  check_contains_value() {
    local description=$1 pattern=$2 value=$3
    if [[ $value == *"$pattern"* ]]; then
      printf 'PASS: %s\n' "$description"
      pass=$((pass + 1))
    else
      printf 'FAIL: %s (missing %s)\n' "$description" "$pattern" >&2
      fail=$((fail + 1))
    fi
  }
  check_contains_value 'Git log alias remains available' 'gl=0' "$alias_probe"
  check_contains_value 'Retired dl alias stays absent' 'dl=1' "$alias_probe"
  check_contains_value 'Retired dll alias stays absent' 'dll=1' "$alias_probe"

  # shellcheck disable=SC2016 # Expansion belongs to the isolated child shell.
  env_output=$("${DOT_TEST_ENV_CLEAN[@]}" HOME="$shell_fixture" PATH="$shell_bin:$DOT_TEST_SYSTEM_PATH" \
    GH_TOKEN=shell-gh-token \
    bash -c '. "$1"; . "$2"; printf "gh=%s\ngithub=%s\ncodex=%s\nsley=%s\noverride=%s\nwatchblock=%s\npermallow=%s\n" "$GH_TOKEN" "$GITHUB_PERSONAL_ACCESS_TOKEN" "$CODEX_GITHUB_PERSONAL_ACCESS_TOKEN" "$(command -v sley)" "$OPENCODE_DISABLE_CLAUDE_CODE_SKILLS" "$AGENTGUARD_WATCH_BLOCK" "$AGENTGUARD_PERMISSION_REQUEST_ALLOW"' \
    _ "$root/.config/shell/env.d/70-dev.sh" "$root/.config/shell/env.d/80-dev-environment.sh")
  check_contains_value "Noninteractive Bash keeps a caller's GitHub token" \
    'gh=shell-gh-token' "$env_output"
  check_contains_value "Noninteractive Bash copies a caller's token to no other name" \
    $'github=\ncodex=\n' "$env_output"
  check_contains_value 'Noninteractive Bash resolves Sley from local bin' \
    "sley=$shell_bin/sley" "$env_output"
  check_contains_value 'Dev overlay turns on PR watch blocking' \
    'watchblock=1' "$env_output"
  check_contains_value 'Dev overlay answers bypass-mode permission prompts' \
    'permallow=1' "$env_output"

  # shellcheck disable=SC2016 # Expansion belongs to the isolated child shell.
  override_output=$("${DOT_TEST_ENV_CLEAN[@]}" HOME="$shell_fixture" PATH="$shell_bin:$DOT_TEST_SYSTEM_PATH" \
    GH_TOKEN=explicit-gh GITHUB_PERSONAL_ACCESS_TOKEN=explicit-github \
    CODEX_GITHUB_PERSONAL_ACCESS_TOKEN=explicit-codex \
    OPENCODE_DISABLE_CLAUDE_CODE_SKILLS=0 AGENTGUARD_WATCH_BLOCK=0 AGENTGUARD_PERMISSION_REQUEST_ALLOW=0 \
    bash -c '. "$1"; . "$2"; printf "%s|%s|%s|%s|%s|%s\n" "$GH_TOKEN" "$GITHUB_PERSONAL_ACCESS_TOKEN" "$CODEX_GITHUB_PERSONAL_ACCESS_TOKEN" "$OPENCODE_DISABLE_CLAUDE_CODE_SKILLS" "$AGENTGUARD_WATCH_BLOCK" "$AGENTGUARD_PERMISSION_REQUEST_ALLOW"' \
    _ "$root/.config/shell/env.d/70-dev.sh" "$root/.config/shell/env.d/80-dev-environment.sh")
  check_equal 'Explicit dev environment overrides survive Bash loading' \
    'explicit-gh|explicit-github|explicit-codex|0|0|0' "$override_output"

  # Agents that start without this environment read the same settings from a
  # file. If the two drift, those agents guard something else, or nothing.
  mkdir -p "$shell_fixture/.dotfiles"
  # shellcheck disable=SC2016 # Expansion belongs to the isolated child shell.
  protected_env=$("${DOT_TEST_ENV_CLEAN[@]}" HOME="$shell_fixture" PATH="$shell_bin:$DOT_TEST_SYSTEM_PATH" \
    bash -c '. "$1"; for name in ${!AGENTGUARD_PROTECTED_BARE_GIT_@}; do printf "%s=%s\n" "$name" "${!name}"; done' \
    _ "$root/.config/shell/env.d/70-dev.sh" | sort)
  protected_file=$(sed -e '/^#/d' -e '/^$/d' -e "s#=~#=$shell_fixture#" \
    "$root/.config/agentguard/protected-git.conf" | sort)
  rmdir "$shell_fixture/.dotfiles"
  check_contains_value 'Shell environment protects the base dotfiles repository' \
    "AGENTGUARD_PROTECTED_BARE_GIT_DIR=$shell_fixture/.dotfiles" "$protected_env"
  check_equal 'Agents without the shell environment get the same protection' \
    "$protected_env" "$protected_file"

  # Converted exports go through base's _shell_env_set. Without it (a base
  # checkout that predates the helper) they stay plain exports; with a stub
  # of its fill-only contract (keep any set value) a caller's values survive.
  mkdir -p "$shell_fixture/.bun/bin"
  # shellcheck disable=SC2016 # Expansion belongs to the isolated child shell.
  owned_probe='. "$1"; . "$2"; printf "%s|%s|%s\n" "$BUN_INSTALL" "$LG_CONFIG_FILE" "$GITHOOK_PRECOMMIT_STRICT_LINT"'
  # shellcheck disable=SC2016 # Expansion belongs to the isolated child shell.
  fill_stub='_shell_env_set() { eval "[ -n \"\${$1+x}\" ]" || export "$1=$2"; }; '
  for owned_sh in bash zsh; do
    command -v "$owned_sh" >/dev/null 2>&1 || continue
    owned_output=$("${DOT_TEST_ENV_CLEAN[@]}" HOME="$shell_fixture" PATH="$shell_bin:$DOT_TEST_SYSTEM_PATH" \
      GITHOOK_PRECOMMIT_STRICT_LINT=0 \
      "$owned_sh" -c "$owned_probe" \
      _ "$root/.config/shell/env.d/70-dev.sh" "$root/.config/shell/env.d/80-dev-environment.sh")
    check_equal "Dev defaults are plain exports without the base helper ($owned_sh)" \
      "$shell_fixture/.bun|$shell_fixture/.config/lazygit/config.yml|1" "$owned_output"
    owned_output=$("${DOT_TEST_ENV_CLEAN[@]}" HOME="$shell_fixture" PATH="$shell_bin:$DOT_TEST_SYSTEM_PATH" \
      GITHOOK_PRECOMMIT_STRICT_LINT=0 LG_CONFIG_FILE=/caller/lg.yml \
      BUN_INSTALL=/caller/bun \
      "$owned_sh" -c "$fill_stub$owned_probe" \
      _ "$root/.config/shell/env.d/70-dev.sh" "$root/.config/shell/env.d/80-dev-environment.sh")
    check_equal "Fill-only load keeps caller dev values ($owned_sh)" \
      "/caller/bun|/caller/lg.yml|0" "$owned_output"
    owned_output=$("${DOT_TEST_ENV_CLEAN[@]}" HOME="$shell_fixture" PATH="$shell_bin:$DOT_TEST_SYSTEM_PATH" \
      "$owned_sh" -c "$fill_stub$owned_probe" \
      _ "$root/.config/shell/env.d/70-dev.sh" "$root/.config/shell/env.d/80-dev-environment.sh")
    check_equal "Fill-only load fills missing dev values ($owned_sh)" \
      "$shell_fixture/.bun|$shell_fixture/.config/lazygit/config.yml|1" "$owned_output"
  done

  if command -v zsh >/dev/null 2>&1; then
    # shellcheck disable=SC2016 # Expansion belongs to the isolated child shell.
    zsh_output=$("${DOT_TEST_ENV_CLEAN[@]}" HOME="$shell_fixture" PATH="$shell_bin:$DOT_TEST_SYSTEM_PATH" \
      GH_TOKEN=shell-gh-token \
      zsh -c '. "$1"; . "$2"; printf "gh=%s\nsley=%s\n" "$GH_TOKEN" "$(command -v sley)"' \
      _ "$root/.config/shell/env.d/70-dev.sh" "$root/.config/shell/env.d/80-dev-environment.sh")
    check_contains_value "Noninteractive Zsh keeps a caller's GitHub token" \
      'gh=shell-gh-token' "$zsh_output"
    check_contains_value 'Noninteractive Zsh resolves Sley from local bin' \
      "sley=$shell_bin/sley" "$zsh_output"
  fi

  # Processes from before the exports ended pass the token down under three
  # names. Only that exact set goes; whatever else a caller passes stays.
  # Each case: the three values (- for unset), then what the shell has after.
  for token_sh in bash zsh; do
    command -v "$token_sh" >/dev/null 2>&1 || continue
    for token_helper in '' "$fill_stub"; do
      for token_options in '' -u; do
        while read -r token_name gh github codex want; do
          token_vars=()
          [[ $gh == - ]] || token_vars+=("GH_TOKEN=${gh/#empty/}")
          [[ $github == - ]] || token_vars+=("GITHUB_PERSONAL_ACCESS_TOKEN=${github/#empty/}")
          [[ $codex == - ]] || token_vars+=("CODEX_GITHUB_PERSONAL_ACCESS_TOKEN=${codex/#empty/}")
          # shellcheck disable=SC2016 # Expansion belongs to the isolated child shell.
          token_output=$("${DOT_TEST_ENV_CLEAN[@]}" HOME="$shell_fixture" PATH="$shell_bin:$DOT_TEST_SYSTEM_PATH" \
            ${token_vars[@]+"${token_vars[@]}"} "$token_sh" ${token_options:+"$token_options"} -c \
            "$token_helper"'. "$1"; printf "%s|%s|%s\n" "${GH_TOKEN-unset}" "${GITHUB_PERSONAL_ACCESS_TOKEN-unset}" "${CODEX_GITHUB_PERSONAL_ACCESS_TOKEN-unset}"' \
            _ "$root/.config/shell/env.d/80-dev-environment.sh" 2>&1)
          check_equal "Inherited GitHub token: $token_name ($token_sh $token_options, helper=${token_helper:+yes})" \
            "$want" "$token_output"
        done <<'TOKEN_CASES'
old-set old old old unset|unset|unset
none - - - unset|unset|unset
callers-token mine - - mine|unset|unset
callers-token-over-old-set mine old old mine|old|old
own-second-name old mine old old|mine|old
two-of-three old old - old|old|unset
only-one-old-name - - old unset|unset|old
all-empty empty empty empty ||
TOKEN_CASES
      done
    done
  done
  check_contains 'Deployed Selene policy preserves unused-variable warnings' .config/checkrun/selene.toml 'unused_variable = "warn"'
  check_not_contains 'Deployed Selene policy is not weakened for repository fixtures' .config/checkrun/selene.toml 'unused_variable = "allow"'
  if [[ $(<"$owner_root/.selene.toml") == *'unused_variable = "allow"'* &&
    $(<"$owner_root/.selene.toml") == *'global_usage = "allow"'* ]]; then
    printf 'PASS: repository-only Selene exceptions stay outside deployed policy\n'
    pass=$((pass + 1))
  else
    printf 'FAIL: repository-only Selene exceptions stay outside deployed policy\n' >&2
    fail=$((fail + 1))
  fi

  # The fragments live under the merge-hook family directory. An empty glob
  # must fail: a moved directory would otherwise make this check vacuous.
  if python3 - "$root/.config/dot/merge-hooks.d/claude/settings.d" <<'PY'
import json
import pathlib
import sys

invalid = []
fragments = sorted(pathlib.Path(sys.argv[1]).glob("*.json"))
if not fragments:
    raise SystemExit(f"{sys.argv[1]}: no Claude settings fragments")
for path in fragments:
    data = json.loads(path.read_text(encoding="utf-8"))
    for rule in data.get("permissions", {}).get("allow", []):
        if isinstance(rule, str) and rule.endswith("(*)"):
            invalid.append(f"{path.name}:{rule}")
if invalid:
    raise SystemExit("\n".join(invalid))
PY
  then
    printf 'PASS: Claude permission allow rules use the supported schema spelling\n'
    pass=$((pass + 1))
  else
    printf 'FAIL: Claude permission allow rules use the supported schema spelling\n' >&2
    fail=$((fail + 1))
  fi

  # AgentGuard owns native lifecycle vocabulary and adapter behavior; this
  # overlay keeps only user policy plus the generic machinery that installs
  # those assets. The negative contract keeps a future hook tweak from quietly
  # recreating a second, drifting integration copy here. It moved with the
  # agent payloads from the base repository, where it had stopped finding its
  # inputs. Any interpreter failure, including a missing input, fails the row.
  if python3 - "$root" <<'PY'
import json
import pathlib
import sys
import tomllib

root = pathlib.Path(sys.argv[1])
errors = []

config_root = root / ".config/dot/merge-hooks.d"
# The runtimes whose hook wiring AgentGuard ships. This is deliberately not the
# base ownership policy's full dev merge-hook list: grok-config, for example,
# legitimately names AGENTGUARD_NAME in a comment about Claude-compat hooks.
owned_dirs = [config_root / name for name in ("claude", "codex", "grok", "muse", "opencode", "pi")]
for directory in owned_dirs:
    for path in directory.rglob("*"):
        if not path.is_file() or path.name == "README.md":
            continue
        text = path.read_text(encoding="utf-8")
        if "agent-hook-" in text or "AGENTGUARD_NAME=" in text:
            errors.append(f"{path.relative_to(root)}: contains provider-owned integration code")

for agent in ("claude", "muse"):
    policy = config_root / agent / "settings.d/20-permissions.json"
    if agent == "muse":
        # Muse rejects any settings-level `permissions` object at startup
        # ("Named permission profiles are unavailable"), so the overlay must
        # not ship a permissions layer for it. The merge hook also strips
        # the key; this absence guard keeps a future edit from silently
        # re-breaking `muse` launches.
        if policy.exists():
            errors.append(f"{policy.relative_to(root)}: Muse rejects settings-level permissions policy")
        continue
    if not policy.is_file():
        errors.append(f"{policy.relative_to(root)}: missing local permission policy")
        continue
    with policy.open("r", encoding="utf-8") as f:
        data = json.load(f)
    if "permissions" not in data or "hooks" in data:
        errors.append(f"{policy.relative_to(root)}: must contain permissions without hooks")

codex_config = config_root / "codex/config.d/10-settings.toml"
codex_data = {}
if codex_config.is_file():
    with codex_config.open("rb") as f:
        codex_data = tomllib.load(f)
else:
    errors.append(f"{codex_config.relative_to(root)}: missing shared Codex settings")
if codex_data.get("features", {}).get("hooks") is not None or "hooks" in codex_data:
    errors.append(f"{codex_config.relative_to(root)}: contains provider-owned hook config")

# Bare Codex follows each machine's local model state. Deliberate model policy
# belongs only in explicitly selected Codex profiles, not the shared layer.
base_model_policy = {
    "model",
    "model_provider",
    "model_reasoning_effort",
    "model_reasoning_summary",
    "model_verbosity",
    "service_tier",
}
managed_model_policy = sorted(base_model_policy.intersection(codex_data))
if managed_model_policy:
    errors.append(
        f"{codex_config.relative_to(root)}: contains shared model policy: "
        + ", ".join(managed_model_policy)
    )

for adapter in (config_root / "opencode/agentguard.js", config_root / "pi/agentguard.js"):
    if adapter.exists():
        errors.append(f"{adapter.relative_to(root)}: provider adapter remains in dotfiles")

# dot's family file selection skips hidden names (the shell's `*` never matches
# them), so editor and OS litter such as .DS_Store or swap files is not part of
# any hook family. pathlib's glob does match them, hence the explicit filter.
def visible(path):
    return not path.name.startswith(".")


# Grok's AgentGuard hooks and the Superpowers skill sync come whole from their
# providers: grok.sh installs AgentGuard's generated fragment and
# superpowers.sh runs superpowers-sync. Their instance directories only
# declare the hook. Any other visible entry there (file, directory, or
# symlink) is a layer neither hook reads, or the start of a second, drifting
# copy of provider behavior. The README must exist so a moved directory fails
# instead of passing vacuously.
for name in ("grok", "superpowers"):
    directory = config_root / name
    declaration = directory / "README.md"
    if not declaration.is_file():
        errors.append(f"{declaration.relative_to(root)}: missing merge-hook declaration")
    entries = sorted(directory.iterdir()) if directory.is_dir() else []
    for path in entries:
        if visible(path) and path != declaration:
            errors.append(f"{path.relative_to(root)}: local layer for a provider-owned integration")


def family_layers(directory):
    """Mirror grok-config.sh's `dot_hook_family_files_matching DIR '*.toml'
    '*.replace/*.toml'`: visible direct layers plus the members of visible
    `*.replace` groups, with symlinked files and groups followed as dot's
    `[[ -f ]]`/`[[ -d ]]` checks do. Every group member is checked, not only
    the lexical winner the hook selects, because any member wins once a later
    sibling is removed."""
    layers = {path for path in directory.glob("*.toml") if visible(path) and path.is_file()}
    for group in directory.glob("*.replace"):
        if visible(group) and group.is_dir():
            layers.update(
                path for path in group.glob("*.toml") if visible(path) and path.is_file()
            )
    return sorted(layers)


def toml_strings(node):
    """Yield every key and string value in a parsed TOML document."""
    if isinstance(node, dict):
        for key, value in node.items():
            yield key
            yield from toml_strings(value)
    elif isinstance(node, list):
        for item in node:
            yield from toml_strings(item)
    elif isinstance(node, str):
        yield node


# grok-config layers (config.d and sandbox.d) are local policy (Claude-compat
# switches, sandbox profiles, status line). Grok hooks belong in AgentGuard's
# own ~/.grok/hooks fragment, so no
# layer may declare a hooks table or name AgentGuard commands. This reads the
# parsed values rather than the text because the layer comments legitimately
# explain the AgentGuard settings they turn off. A layer that does not parse
# is reported by name and the remaining layers are still checked.
grok_layers = family_layers(config_root / "grok-config/config.d")
if not grok_layers:
    errors.append("grok-config/config.d: no Grok config layers")
grok_layers += family_layers(config_root / "grok-config/sandbox.d")
for path in grok_layers:
    try:
        with path.open("rb") as f:
            grok_data = tomllib.load(f)
    except (OSError, UnicodeDecodeError, tomllib.TOMLDecodeError) as error:
        errors.append(f"{path.relative_to(root)}: {error}")
        continue
    if "hooks" in grok_data:
        errors.append(f"{path.relative_to(root)}: contains provider-owned hook config")
    if any("agent-hook-" in text or "AGENTGUARD_NAME=" in text for text in toml_strings(grok_data)):
        errors.append(f"{path.relative_to(root)}: contains provider-owned integration code")

if errors:
    raise SystemExit("\n".join(errors))
PY
  then
    printf 'PASS: agent integrations keep policy, not provider adapters\n'
    pass=$((pass + 1))
  else
    printf 'FAIL: agent integrations keep policy, not provider adapters\n' >&2
    fail=$((fail + 1))
  fi

  if grep -F 'tmux' "$root/.config/mise/config.toml" "$root/.config/mise/mise.lock" \
    "$root/.local/lib/dotfiles/merge-hooks.d/mise.sh" >/dev/null; then
    printf 'FAIL: base-owned tmux remains in the dev Mise boundary\n' >&2
    fail=$((fail + 1))
  else
    printf 'PASS: base-owned tmux is absent from the dev Mise boundary\n'
    pass=$((pass + 1))
  fi

  # Dev may add rule and playbook fragments for its own tools, but the rule
  # sources' documentation, target selection, and provider stay in base.
  local agent_rules_extra
  agent_rules_extra=$(
    if [[ -d $root/.config/agent-rules ]]; then
      find "$root/.config/agent-rules" ! -type d \
        ! -path "$root/.config/agent-rules/rules.d/*.md" \
        ! -path "$root/.config/agent-rules/playbooks.d/*/*.md"
    fi
  )
  if [[ -n $agent_rules_extra ||
    -e $root/.config/dot/merge-hooks.d/agent-rules ||
    -e $root/.local/lib/dotfiles/agent-rules-sync.sh ]] ||
    grep -F 'cgraf78/agent-rules-sync' "$root/.config/shdeps/30-dev.conf" >/dev/null 2>&1; then
    printf 'FAIL: base agent rules or agent-rules-sync leaked into dev\n' >&2
    fail=$((fail + 1))
  else
    printf 'PASS: base agent rules and agent-rules-sync remain absent\n'
    pass=$((pass + 1))
  fi

  # Shdeps publishes commands as symlinks in ~/.local/bin and relinks a symlink
  # it finds there, while dot links this overlay's .local/bin files as
  # symlinks too, so a command published here that this overlay also tracks
  # flips between the two owners on every update. The published names come
  # from two places:
  # - Config rows: package managers install outside ~/.local/bin, so `pkg`
  #   rows are skipped. Custom rows count conservatively because their hooks
  #   usually publish the cmd column. Filters are ignored because a collision
  #   on any platform still clobbers that platform. A qualified cmd resolves
  #   per runtime and falls back to the short name, so every spelling counts;
  #   inline `#` comments and invalid basenames follow Shdeps' parser.
  # - Hooks: literal targets under the bin directory, such as `ec` or
  #   `clangd`, which hooks link with `ln -sf` and so replace even regular
  #   files.
  # Commands fanned out from a repo or archive bin/ directory are known only
  # after install, so they stay out of scope here.
  local published tracked_bins collisions unexpected stale
  local -a allowed_collisions
  published=$(
    {
      awk '
        {
          # Count fields up to an inline comment rather than shrinking NF,
          # which not every awk supports.
          fields = NF
          for (i = 1; i <= NF; i++) {
            if ($i ~ /^#/) {
              fields = i - 1
              break
            }
          }
          if (fields < 2 || $2 == "pkg") next
          name = $1
          if ($2 ~ /^github/ && name ~ /\//) sub(/\.git$/, "", name)
          short = name
          sub(/.*\//, "", short)
          cmd = (fields < 3 || $3 == "-") ? short : $3
          if (cmd ~ /[\/\\|]/ || cmd == "." || cmd == "..") cmd = short
          if (cmd !~ /:/) {
            print cmd
            next
          }
          print short
          count = split(cmd, pairs, ",")
          for (i = 1; i <= count; i++) {
            sub(/^[^:]*:/, "", pairs[i])
            print pairs[i]
          }
        }
      ' "$root"/.config/shdeps/*.conf
      # The hook scan only adds names, so a hook set without literal bin
      # targets must not empty the config-derived list.
      # shellcheck disable=SC2016 # The pattern matches literal shell source.
      find "$root/.config/shdeps/hooks.d" -name '*.sh' -exec grep -ohE \
        '(\$\(shdeps_bin_dir\)|\$\{?bin_dir\}?|\$HOME/\.local/bin)/[A-Za-z0-9._+-]+' {} + ||
        true
    } | sed 's#.*/##' | sort -u
  ) || published=''
  tracked_bins=$(for bin in "$root"/.local/bin/*; do
    if [[ -e $bin ]]; then printf '%s\n' "${bin##*/}"; fi
  done | sort -u)
  # The capability fixture runs with a minimal command set that lacks `comm`,
  # so whole-line `grep -F` lists do the set arithmetic. Blank lines are
  # dropped from pattern lists because some greps let an empty pattern match
  # every line, and `|| true` keeps an empty selection from tripping errexit.
  collisions=$(grep -Fx -f <(printf '%s\n' "$published" | sed '/^$/d') <<<"$tracked_bins" ||
    true)
  # The tracked hm launcher deliberately fronts the hive-memory release
  # command, so Shdeps must leave that launcher in place instead of relinking
  # it. Listing it keeps the exception explicit, and the stale check fails
  # once the overlap is gone so the entry cannot outlive its reason.
  allowed_collisions=(hm)
  unexpected=$(grep -Fxv -f <(printf '%s\n' "${allowed_collisions[@]}") <<<"$collisions" |
    sed '/^$/d' || true)
  stale=$(grep -Fxv -f <(printf '%s\n' "$collisions" | sed '/^$/d') \
    <(printf '%s\n' "${allowed_collisions[@]}") || true)
  if [[ -n $published && -n $tracked_bins && -z $unexpected && -z $stale ]]; then
    printf 'PASS: Shdeps commands do not clobber tracked launchers\n'
    pass=$((pass + 1))
  else
    printf 'FAIL: Shdeps commands do not clobber tracked launchers (unexpected: %s; stale allowance: %s)\n' \
      "${unexpected//$'\n'/ }" "${stale//$'\n'/ }" >&2
    fail=$((fail + 1))
  fi

  check_equal 'Termux portability: suites use the shared clean env and system PATH' \
    '' "$(_dev_test_portability_findings "$owner_root")"

  "${DOT_TEST_REPORTER:?}" complete "$pass" "$fail"
  ((fail == 0))
}

# Termux portability for the suites themselves, as base's static suite checks
# its own: a bare `env -i` drops the libtermux-exec LD_PRELOAD that Termux's
# Google Play build needs for every nested exec, and a literal /usr/bin:/bin
# fixture PATH has no userland under Termux. CI's Termux build reproduces
# neither. helpers.sh owns DOT_TEST_ENV_CLEAN and DOT_TEST_SYSTEM_PATH; a
# deliberate literal PATH carries the marker on the line above. Prints one
# file:line finding per line, or nothing.
_dev_test_portability_findings() {
  local owner_root=$1 rel files findings=''
  local owner=home/.local/lib/dotfiles/tests/dev/helpers.sh
  local starter=home/.local/lib/dotfiles/tests/dev/clean-env.sh

  # An unlistable tree (for example Git's dubious-ownership refusal in a
  # container) must fail rather than pass having scanned nothing.
  files=$(git -C "$owner_root" -c safe.directory="$owner_root" \
    ls-files -- home/.local/lib/dotfiles/tests) || files=''
  case $'\n'"$files"$'\n' in
    *$'\n'"$owner"$'\n'*) ;;
    *) findings='could not list the tracked suite files' ;;
  esac
  while IFS= read -r rel; do
    [[ -n $rel ]] || continue
    case $rel in *.md | *.py | *.lua | *.json) continue ;; esac
    [[ -f $owner_root/$rel && ! -L $owner_root/$rel ]] || continue
    # The patterns are split so this check never matches its own source.
    findings+=$(awk -v rel="$rel" -v owner="$owner" -v starter="$starter" -v env_i='env'' -i' \
      -v sys_path='/usr/bin'':/bin' -v marker='dot-test-portability:'' literal system PATH' '
      {
        code = $0
        sub(/^[ \t]+/, "", code)
        defines = rel == owner && code ~ /^DOT_TEST_(ENV_CLEAN|SYSTEM_PATH)=/
        # It starts every suite, and keeps that library by itself.
        if (rel == starter && code ~ /^exec env /) defines = 1
        if (code !~ /^#/ && !defines) {
          if (index($0, env_i)) print "\n" rel ":" NR ": clears the environment without DOT_TEST_ENV_CLEAN"
          if (index($0, sys_path) && index(previous, marker) == 0)
            print "\n" rel ":" NR ": literal system PATH; use DOT_TEST_SYSTEM_PATH"
        }
        previous = $0
      }' "$owner_root/$rel")
  done <<<"$files"
  printf '%s' "$findings"
}
