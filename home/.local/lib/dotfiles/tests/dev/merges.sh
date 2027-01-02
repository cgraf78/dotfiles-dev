# shellcheck shell=bash
# Development merge-hook behavior split from the frozen monolith.

# shellcheck source=merges-setup.sh
. "${BASH_SOURCE[0]%/*}/merges-setup.sh"

dot_dev_merges_test() {
  _dev_merges_setup || return

  echo "=== Agent CLI merge hook gates ==="

  agent_gate_home="$TEST_HOME/agent-cli-gate-home"
  agent_gate_empty_path="$TEST_HOME/agent-cli-gate-empty-path"
  agent_gate_marker="$agent_gate_home/downstream-reached"
  mkdir -p "$agent_gate_home" "$agent_gate_empty_path"

  _run_agent_cli_gate_for_test() (
    local agent="$1" cli_present="$2"

    unset -f merge codex claude grok opencode muse pi 2>/dev/null
    # shellcheck source=/dev/null
    . "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/$agent.sh"
    case "$agent" in
      codex)
        # shellcheck disable=SC2329 # Invoked indirectly by the sourced hook.
        dot_codex_config_merge() { : >"$agent_gate_marker"; }
        ;;
      claude | grok | muse)
        # shellcheck disable=SC2329 # Invoked indirectly by the sourced hook.
        _merge_hook_jq_available() {
          : >"$agent_gate_marker"
          return 1
        }
        ;;
      opencode | pi)
        # shellcheck disable=SC2329 # Invoked indirectly by the sourced hook.
        dot_agentguard_integration_file() {
          : >"$agent_gate_marker"
          return 1
        }
        # shellcheck disable=SC2329 # Invoked indirectly by the sourced hook.
        _warn() { :; }
        ;;
    esac
    if [[ "$cli_present" == yes ]]; then
      eval "$agent() { :; }"
    fi
    HOME="$agent_gate_home" PATH="$agent_gate_empty_path" merge
  )

  for agent in codex claude grok opencode muse pi; do
    case "$agent" in
      codex) agent_gate_target="$agent_gate_home/.codex/config.toml" ;;
      claude) agent_gate_target="$agent_gate_home/.claude/settings.json" ;;
      grok) agent_gate_target="$agent_gate_home/.grok/hooks/agentguard.json" ;;
      opencode)
        agent_gate_target="$agent_gate_home/.config/opencode/plugins/dotfiles-agentguard.js"
        ;;
      muse) agent_gate_target="$agent_gate_home/.config/muse/settings.json" ;;
      pi)
        agent_gate_target="$agent_gate_home/.pi/agent/extensions/dotfiles-agentguard.js"
        ;;
    esac
    mkdir -p "${agent_gate_target%/*}"
    printf 'preserved-%s\n' "$agent" >"$agent_gate_target"

    rm -f "$agent_gate_marker"
    agent_gate_output=$(_run_agent_cli_gate_for_test "$agent" no 2>&1)
    agent_gate_status=$?
    _assert_exit "$agent merge: absent CLI is a successful no-op" \
      0 "$agent_gate_status"
    _assert_eq "$agent merge: absent CLI emits no output" \
      "" "$agent_gate_output"
    _assert_eq "$agent merge: absent CLI does not reach downstream work" \
      "missing" "$(test -e "$agent_gate_marker" && printf present || printf missing)"
    _assert_eq "$agent merge: absent CLI preserves existing state" \
      "preserved-$agent" "$(cat "$agent_gate_target")"

    rm -f "$agent_gate_marker"
    _run_agent_cli_gate_for_test "$agent" yes >/dev/null 2>&1
    agent_gate_installed_status=$?
    case "$agent" in
      opencode | pi) agent_gate_expected_status=1 ;;
      *) agent_gate_expected_status=0 ;;
    esac
    _assert_exit "$agent merge: installed CLI retains downstream status" \
      "$agent_gate_expected_status" "$agent_gate_installed_status"
    _assert_eq "$agent merge: installed CLI reaches existing merge behavior" \
      "present" "$(test -e "$agent_gate_marker" && printf present || printf missing)"
  done
  unset -f _run_agent_cli_gate_for_test merge 2>/dev/null

  echo "=== VS Code presence probe ==="

  # The hook owns its variant list; base compat supplies only the literal
  # probes and the platform, which these cases replace with fixture answers.
  _vscode_present_for_test() (
    # Distinct names: the probe's own `local platform` would shadow a
    # fixture variable of that name inside the stubs.
    local fixture_platform=$1 fixture_commands=$2 fixture_paths=$3 fixture_variants=${4-}

    unset -f merge 2>/dev/null
    # shellcheck source=/dev/null
    . "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/vscode.sh"
    # shellcheck disable=SC2329 # Invoked by the probe under test.
    _dot_tool_platform() { printf '%s\n' "$fixture_platform"; }
    # shellcheck disable=SC2329 # Invoked by the probe under test.
    _dot_tool_command_present() { [[ ":$fixture_commands:" == *":$1:"* ]]; }
    # shellcheck disable=SC2329 # Invoked by the probe under test.
    _dot_tool_path_exists() { [[ ":$fixture_paths:" == *":$1:"* ]]; }
    # shellcheck disable=SC2329 # Invoked by the probe under test.
    _vscode_variant_file_records() { printf '%s' "$fixture_variants"; }
    _vscode_present
  )

  _assert_exit "vscode presence: any macOS editor variant enables VS Code" 0 \
    "$(
      _vscode_present_for_test Darwin '' '/Applications/Visual Studio Code - Insiders.app'
      printf '%s' "$?"
    )"
  for vscode_presence_platform in Darwin Linux; do
    _assert_exit "vscode presence: an overlay's variant enables VS Code on $vscode_presence_platform" 0 \
      "$(
        _vscode_present_for_test "$vscode_presence_platform" '' '' $'/editor/extensions\t/editor/User\n'
        printf '%s' "$?"
      )"
  done
  _assert_exit "vscode presence: WSL accepts VSCodium Insiders executable" 0 \
    "$(
      _vscode_present_for_test WSL codium-insiders.exe ''
      printf '%s' "$?"
    )"
  _assert_exit "vscode presence: remote editor server enables VS Code merge" 0 \
    "$(
      _vscode_present_for_test Linux '' "$TEST_HOME/.cursor-server"
      printf '%s' "$?"
    )"
  _assert_exit "vscode presence: macOS app bundles count only on macOS" 1 \
    "$(
      _vscode_present_for_test Linux '' '/Applications/Visual Studio Code.app'
      printf '%s' "$?"
    )"
  _assert_exit "vscode presence: no editor variant fails closed" 1 \
    "$(
      _vscode_present_for_test Darwin '' ''
      printf '%s' "$?"
    )"
  unset -f _vscode_present_for_test

  echo "=== Dev merge hook tool guards ==="

  # Each hook probes its own application, so the command it names is the
  # whole presence contract: a misspelled command would disable the hook on
  # every host while the stubbed cases below still pass. Pin each guard, and
  # require every top-level hook to appear here so a new one is classified.
  # `.serial` is part of the contract too: that hook shares a file with another.
  local guard_table guard_hooks hook_file hook_name first_merge_statement
  local expected_guard
  guard_table=$(
    cat <<'DEV_HOOK_GUARDS'
agent-privacy|_agent_private_paths || return 0
agentguard|_dot_tool_any_command agent-hook-pre-bash || return 0
cargo|_dot_tool_any_command cargo || return 0
checkrun-nvim|_dot_tool_any_command checkrun || return 0
claude|_dot_tool_any_command claude || return 0
codex|_dot_tool_any_command codex || return 0
gh|_dot_tool_any_command gh || return 0
grok|_dot_tool_any_command grok || return 0
grok-config|_dot_tool_any_command grok || return 0
grok-skill|_dot_agent_load || return 0
gstack|_dot_tool_any_command gstack-register || return 0
hive-memory|_dot_tool_any_command hm || return 0
mise|_dot_tool_any_command mise || return 0
muse|_dot_tool_any_command muse || return 0
opencode|_dot_tool_any_command opencode || return 0
pi|_dot_tool_any_command pi || return 0
sapling|_dot_tool_any_command sl || return 0
superpowers|[[ -x $_dot_superpowers_sync ]] || return 0
vscode|_vscode_present || return 0
zz-codex-trust-prune.serial|_dot_tool_any_command codex || return 0
zz-git.serial|_dot_tool_any_command git || return 0
DEV_HOOK_GUARDS
  )
  guard_hooks=$(
    for hook_file in "$REAL_HOME"/.local/lib/dotfiles/merge-hooks.d/*.sh; do
      hook_name=${hook_file##*/}
      printf '%s\n' "${hook_name%.sh}"
    done | LC_ALL=C sort
  )
  _assert_eq "dev merge hook guards: every dev hook is classified" \
    "$guard_hooks" "$(cut -d'|' -f1 <<<"$guard_table" | LC_ALL=C sort)"
  while IFS='|' read -r hook_name expected_guard; do
    first_merge_statement=$(
      awk '
        /^merge\(\)[[:space:]]*\{/ { in_merge = 1; next }
        in_merge && /^[[:space:]]*$/ { next }
        in_merge && /^[[:space:]]*#/ { next }
        in_merge {
          sub(/^[[:space:]]+/, "")
          print
          exit
        }
      ' "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/$hook_name.sh"
    )
    _assert_eq "$hook_name merge: tool guard is the first operation" \
      "$expected_guard" "$first_merge_statement"
  done <<<"$guard_table"

  # The remaining cases exercise each hook's merge behavior, not platform
  # discovery. Keep those fixtures deterministic even when they run in clean
  # child shells or on CI hosts without the corresponding desktop application.
  # shellcheck disable=SC2329 # Invoked indirectly by sourced hooks.
  _dot_tool_any_command() { return 0; }
  export -f _dot_tool_any_command

  echo "=== AgentGuard adapter ==="

  # Every merge-hook test replaces the resolver after sourcing its hook, so
  # pin the provider coordinates here against the real module.
  agentguard_lib="$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/lib/agentguard.sh"
  agentguard_resolved=$(
    # shellcheck source=/dev/null
    . "$agentguard_lib"
    # shellcheck disable=SC2329 # Invoked by the resolver under test.
    dot_shdeps_dep_file() { printf '%s|%s|%s\n' "$#" "$1" "$2"; }
    dot_agentguard_integration_file claude hooks.json
  )
  _assert_eq "AgentGuard resolver: maps agent and asset to dep coordinates" \
    "2|cgraf78/agentguard|share/agentguard/integrations/claude/hooks.json" \
    "$agentguard_resolved"
  _assert_eq "AgentGuard marker: prints the cross-repository identity" \
    "// agentguard-managed:opencode-plugin" \
    "$(
      # shellcheck source=/dev/null
      . "$agentguard_lib"
      dot_agentguard_adapter_marker opencode
    )"
  _assert_eq "AgentGuard marker: Pi has its own" \
    "// agentguard-managed:pi-extension" \
    "$(
      # shellcheck source=/dev/null
      . "$agentguard_lib"
      dot_agentguard_adapter_marker pi
    )"

  while IFS='|' read -r adapter_agent adapter_label adapter_directory adapter_marker; do
    adapter_hook="$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/$adapter_agent.sh"
    if [[ ! -r "$adapter_hook" ]]; then
      _fail "$adapter_label merge: hook exists"
    else
      adapter_home="$TEST_HOME/$adapter_agent-merge-home"
      adapter_source="$adapter_home/source"
      adapter_plugins="$adapter_home/$adapter_directory"
      adapter_target="$adapter_plugins/dotfiles-agentguard.js"
      adapter_other="$adapter_plugins/unrelated.js"
      adapter_link_target="$adapter_home/unmanaged-target.js"
      mkdir -p "$adapter_source" "$adapter_plugins"
      cat >"$adapter_source/agentguard.js" <<ADAPTER
$adapter_marker
export const AgentGuardPlugin = async () => ({})
ADAPTER
      printf '%s\n' 'export const unrelated = true' >"$adapter_other"

      _run_adapter_merge_for_test() (
        unset -f merge 2>/dev/null
        # shellcheck source=/dev/null
        . "$adapter_hook"
        eval "$adapter_agent() { :; }"
        # shellcheck disable=SC2329 # Invoked by the sourced merge hook.
        dot_agentguard_integration_file() {
          [[ "$1" == "$adapter_agent" && "$2" == "agentguard.js" ]] || return 1
          printf '%s\n' "$adapter_source/agentguard.js"
        }
        merge
      )

      HOME="$adapter_home" _run_adapter_merge_for_test
      _assert_eq "$adapter_label merge: installs the managed plugin" "yes" \
        "$(test -f "$adapter_target" && test ! -L "$adapter_target" && printf yes || printf no)"
      _assert_exit "$adapter_label merge: installed bytes match the source" 0 \
        "$(
          cmp -s "$adapter_source/agentguard.js" "$adapter_target"
          printf '%s' "$?"
        )"
      _assert_eq "$adapter_label merge: preserves unrelated plugins" \
        "export const unrelated = true" "$(cat "$adapter_other")"

      adapter_identity_before=$(
        stat -c '%i:%Y' "$adapter_target" 2>/dev/null ||
          stat -f '%i:%m' "$adapter_target"
      )
      adapter_listing_before=$(
        printf '%s\n' "$adapter_plugins"/* | sed 's#.*/##' | LC_ALL=C sort
      )
      HOME="$adapter_home" _run_adapter_merge_for_test
      adapter_identity_after=$(
        stat -c '%i:%Y' "$adapter_target" 2>/dev/null ||
          stat -f '%i:%m' "$adapter_target"
      )
      _assert_eq "$adapter_label merge: unchanged rerun preserves inode and mtime" \
        "$adapter_identity_before" "$adapter_identity_after"
      _assert_eq "$adapter_label merge: unchanged rerun creates no sibling or duplicate" \
        "$adapter_listing_before" \
        "$(printf '%s\n' "$adapter_plugins"/* | sed 's#.*/##' | LC_ALL=C sort)"

      cat >"$adapter_source/agentguard.js" <<ADAPTER
$adapter_marker
export const AgentGuardPlugin = async () => ({ event: async () => {} })
ADAPTER
      # A second name for the old file shows whether it is replaced or rewritten.
      ln "$adapter_target" "$adapter_home/old-inode"
      adapter_managed_before=$(cat "$adapter_target")
      HOME="$adapter_home" _run_adapter_merge_for_test
      _assert_eq "$adapter_label merge: an update never rewrites the file in place" \
        "$adapter_managed_before" "$(cat "$adapter_home/old-inode")"
      _assert_exit "$adapter_label merge: changed managed source updates the target" 0 \
        "$(
          cmp -s "$adapter_source/agentguard.js" "$adapter_target"
          printf '%s' "$?"
        )"

      adapter_managed_before=$(cat "$adapter_target")
      printf '%s\n' 'export const malformedSource = true' \
        >"$adapter_source/agentguard.js"
      HOME="$adapter_home" _run_adapter_merge_for_test >/dev/null 2>&1
      _assert_eq "$adapter_label merge: invalid source marker preserves the managed target" \
        "$adapter_managed_before" "$(cat "$adapter_target")"
      cat >"$adapter_source/agentguard.js" <<ADAPTER
$adapter_marker
export const AgentGuardPlugin = async () => ({ event: async () => {} })
ADAPTER

      printf '%s\n' 'export const userOwned = true' >"$adapter_target"
      HOME="$adapter_home" _run_adapter_merge_for_test >/dev/null 2>&1
      _assert_eq "$adapter_label merge: preserves an unmanaged regular target" \
        "export const userOwned = true" "$(cat "$adapter_target")"

      rm -f "$adapter_target"
      printf '%s\n' 'export const linkTarget = true' >"$adapter_link_target"
      ln -s "$adapter_link_target" "$adapter_target"
      HOME="$adapter_home" _run_adapter_merge_for_test >/dev/null 2>&1
      _assert_eq "$adapter_label merge: preserves an unmanaged target symlink" "yes" \
        "$(test -L "$adapter_target" && printf yes || printf no)"
      _assert_eq "$adapter_label merge: does not modify a symlink target" \
        "export const linkTarget = true" "$(cat "$adapter_link_target")"

      rm -f "$adapter_target" "$adapter_source/agentguard.js"
      cat >"$adapter_target" <<ADAPTER
$adapter_marker
export const AgentGuardPlugin = async () => ({})
ADAPTER
      adapter_missing_output=$(HOME="$adapter_home" \
        _run_adapter_merge_for_test 2>&1)
      adapter_missing_status=$?
      _assert_exit "$adapter_label merge: absent dependency is a failed refresh" \
        1 "$adapter_missing_status"
      _assert_contains "$adapter_label merge: absent dependency reports the failed refresh" \
        "AgentGuard $adapter_agent integration unavailable" "$adapter_missing_output"
      _assert_eq "$adapter_label merge: absent dependency preserves last known-good plugin" \
        "yes" "$(test -e "$adapter_target" && printf yes || printf no)"

      rm -f "$adapter_target"
      adapter_missing_output=$(HOME="$adapter_home" \
        _run_adapter_merge_for_test 2>&1)
      adapter_missing_status=$?
      _assert_exit "$adapter_label merge: cold bootstrap without provider fails visibly" \
        1 "$adapter_missing_status"
      _assert_eq "$adapter_label merge: cold bootstrap does not install a partial plugin" \
        "missing" "$(test -e "$adapter_target" && printf present || printf missing)"

      rm -f "$adapter_source/agentguard.js"
      printf '%s\n' 'export const userOwned = true' >"$adapter_target"
      adapter_missing_output=$(HOME="$adapter_home" \
        _run_adapter_merge_for_test 2>&1)
      adapter_missing_status=$?
      _assert_exit "$adapter_label merge: absent source with unmanaged target still fails refresh" \
        1 "$adapter_missing_status"
      _assert_eq "$adapter_label merge: absent source preserves an unmanaged target" \
        "export const userOwned = true" "$(cat "$adapter_target")"
      unset -f _run_adapter_merge_for_test merge 2>/dev/null
    fi
  done <<'ADAPTERS'
opencode|OpenCode|.config/opencode/plugins|// agentguard-managed:opencode-plugin
pi|Pi|.pi/agent/extensions|// agentguard-managed:pi-extension
ADAPTERS

  echo "=== Native AgentGuard JSON layers ==="

  agentguard_fixture="$TEST_HOME/agentguard-integration-assets"
  mkdir -p \
    "$agentguard_fixture/_shared" \
    "$agentguard_fixture/claude" \
    "$agentguard_fixture/grok" \
    "$agentguard_fixture/muse"

  # These fixtures intentionally use made-up events and commands. This suite
  # owns the consumer contract: dotfiles passes the live and incoming documents
  # to provider-owned reconciliation, commits its result atomically, and then
  # applies local policy. AgentGuard's own suite owns the real command-ownership
  # predicate and per-agent vocabulary.
  for json_agent in claude grok muse; do
    printf '{"hooks":{"ProviderEvent":[{"hooks":[{"type":"command","command":"provider-%s-v2"}]}]}}\n' \
      "$json_agent" >"$agentguard_fixture/$json_agent/hooks.json"
  done
  cat >"$agentguard_fixture/_shared/reconcile-hooks.jq" <<'JQ'
# Neutral provider fixture: replace the provider-owned event generation, retire
# a provider event, and preserve every other live setting. The production
# ownership rules belong to AgentGuard and are tested there.
($d[0] // {}) as $live |
$s[0] as $provider |
($live * ($provider | del(.hooks))) |
.hooks = (($live.hooks // {}) + ($provider.hooks // {})) |
del(.hooks.ProviderRetired)
JQ

  json_agent_home="$TEST_HOME/json-agent-merge-home"
  mkdir -p \
    "$json_agent_home/.config/dot/merge-hooks.d/claude/settings.d" \
    "$json_agent_home/.config/dot/merge-hooks.d/muse/settings.d"
  printf '{"permissions":{"allow":["LocalClaudePolicy"]}}\n' \
    >"$json_agent_home/.config/dot/merge-hooks.d/claude/settings.d/20-policy.json"
  printf '{"model":"LocalMuseModel","permissions":{"allow":["LocalMusePolicy"]}}\n' \
    >"$json_agent_home/.config/dot/merge-hooks.d/muse/settings.d/20-policy.json"

  _run_agentguard_json_merge_for_test() (
    local agent="$1" home="$2"
    unset -f merge 2>/dev/null
    # shellcheck source=/dev/null
    . "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/$agent.sh"
    eval "$agent() { :; }"
    # shellcheck disable=SC2329 # Invoked by the sourced merge hook.
    dot_agentguard_integration_file() {
      if [[ "$1" == "$agent" && "$2" == "hooks.json" ]]; then
        printf '%s/%s/hooks.json\n' "$agentguard_fixture" "$agent"
      elif [[ "$1" == "_shared" && "$2" == "reconcile-hooks.jq" ]]; then
        printf '%s/_shared/reconcile-hooks.jq\n' "$agentguard_fixture"
      else
        return 1
      fi
    }
    HOME="$home" merge
  )

  for json_agent in claude grok muse; do
    case "$json_agent" in
      claude) json_target="$json_agent_home/.claude/settings.json" ;;
      grok) json_target="$json_agent_home/.grok/hooks/agentguard.json" ;;
      muse) json_target="$json_agent_home/.config/muse/settings.json" ;;
    esac
    mkdir -p "${json_target%/*}"
    json_legacy="$json_agent_home/$json_agent-legacy-settings.json"
    cat >"$json_legacy" <<JSON
{
  "hooks": {
    "ProviderEvent": [{"hooks": [{"type": "command", "command": "provider-$json_agent-v1"}]}],
    "ProviderRetired": [{"hooks": [{"type": "command", "command": "provider-$json_agent-retired"}]}],
    "UserEvent": [{"hooks": [{"type": "command", "command": "user-$json_agent"}]}]
  },
  "userState": "$json_agent-state"
}
JSON
    cp "$json_legacy" "$json_target"

    json_merge_output=$(HOME="$json_agent_home" \
      _run_agentguard_json_merge_for_test "$json_agent" "$json_agent_home" 2>&1)
    json_merge_status=$?
    _assert_exit "$json_agent consumer: provider reconciliation succeeds" \
      0 "$json_merge_status"
    _assert_eq "$json_agent consumer: installs the current provider generation" \
      "provider-$json_agent-v2" \
      "$(jq -r '.hooks.ProviderEvent[0].hooks[0].command' "$json_target")"
    _assert_eq "$json_agent consumer: retires the previous provider event" \
      "false" "$(jq -r '.hooks | has("ProviderRetired")' "$json_target")"
    _assert_eq "$json_agent consumer: preserves user-owned hooks and state" \
      "user-$json_agent|$json_agent-state" \
      "$(jq -r '[.hooks.UserEvent[0].hooks[0].command, .userState] | join("|")' "$json_target")"
    _assert_eq "$json_agent consumer: does not mutate the source fixture" \
      "provider-$json_agent-v1" \
      "$(jq -r '.hooks.ProviderEvent[0].hooks[0].command' "$json_legacy")"
  done

  # An agent can read its config at any moment. It must find the old settings
  # or the new ones, never a file without the provider's guard hooks.
  for json_agent in claude muse; do
    case "$json_agent" in
      claude) json_target="$json_agent_home/.claude/settings.json" ;;
      muse) json_target="$json_agent_home/.config/muse/settings.json" ;;
    esac
    printf '{"hooks":{"ProviderEvent":[{"hooks":[{"type":"command","command":"provider-%s-v3"}]}]}}\n' \
      "$json_agent" >"$agentguard_fixture/$json_agent/hooks.json"
    live_log="$TEST_HOME/$json_agent-live.log"
    live_before=$(cksum <"$json_target")
    live_bin=$(_live_config_probe_bin "$json_target" "$live_log")
    PATH="$live_bin:$PATH" \
      _run_agentguard_json_merge_for_test "$json_agent" "$json_agent_home" >/dev/null 2>&1
    _assert_eq "$json_agent consumer: the probed update installs the new hooks" \
      "provider-$json_agent-v3" \
      "$(jq -r '.hooks.ProviderEvent[0].hooks[0].command' "$json_target")"
    _assert_live_config_two_states \
      "$json_agent consumer: an update never shows a partial config" \
      "$live_log" "$live_before" "$json_target"

    # A setting the agent saves while the update runs survives it.
    live_outside="$TEST_HOME/$json_agent-outside.json"
    jq '.savedMeanwhile = true' "$json_target" >"$live_outside"
    live_bin=$(_live_config_probe_bin "$json_target" "$live_log" "$live_outside")
    PATH="$live_bin:$PATH" \
      _run_agentguard_json_merge_for_test "$json_agent" "$json_agent_home" >/dev/null 2>&1
    _assert_eq "$json_agent consumer: a setting saved during the update is kept" \
      "consumed|true|provider-$json_agent-v3" \
      "$([[ -e $live_outside ]] && echo pending || echo consumed)|$(jq -r '[.savedMeanwhile, .hooks.ProviderEvent[0].hooks[0].command] | join("|")' "$json_target")"

    # A failed rebuild leaves the last good config, byte for byte.
    live_before=$(cksum <"$json_target")
    cp "$agentguard_fixture/_shared/reconcile-hooks.jq" "$TEST_HOME/reconcile.good"
    # shellcheck disable=SC2016 # jq variables, not shell expansions.
    printf 'if ($d[0] | has("savedMeanwhile")) then error("broken") else $d[0] * $s[0] end\n' \
      >"$agentguard_fixture/_shared/reconcile-hooks.jq"
    _run_agentguard_json_merge_for_test "$json_agent" "$json_agent_home" >/dev/null 2>&1
    live_status=$?
    cp "$TEST_HOME/reconcile.good" "$agentguard_fixture/_shared/reconcile-hooks.jq"
    _assert_eq "$json_agent consumer: a failed rebuild leaves the live config alone" \
      "1|$live_before" "$live_status|$(cksum <"$json_target")"

    # So does a layer that cannot be merged, such as a half-finished edit. If it
    # were left out, all its settings would disappear from the live config.
    live_layer="$json_agent_home/.config/dot/merge-hooks.d/$json_agent/settings.d/20-policy.json"
    cp "$live_layer" "$TEST_HOME/layer.good"
    for live_broken in '{"model":' '' '[]' '{"hooks":"none"}' '{"hooks":[]}'; do
      printf '%s' "$live_broken" >"$live_layer"
      live_output=$(_run_agentguard_json_merge_for_test "$json_agent" "$json_agent_home" 2>&1)
      _assert_eq "$json_agent consumer: a layer that reads '$live_broken' leaves the live config alone" \
        "1|$live_before" "$?|$(cksum <"$json_target")"
      _assert_contains "$json_agent consumer: a layer that reads '$live_broken' is named" \
        "$live_layer" "$live_output"
    done
    cp "$TEST_HOME/layer.good" "$live_layer"
    printf '{"hooks":{"ProviderEvent":[{"hooks":[{"type":"command","command":"provider-%s-v2"}]}]}}\n' \
      "$json_agent" >"$agentguard_fixture/$json_agent/hooks.json"
    cp "$json_agent_home/$json_agent-legacy-settings.json" "$json_target"
    _run_agentguard_json_merge_for_test "$json_agent" "$json_agent_home" >/dev/null 2>&1
  done
  _assert_eq "claude consumer: layers local policy after provider config" \
    "LocalClaudePolicy" \
    "$(jq -r '.permissions.allow[0]' "$json_agent_home/.claude/settings.json")"
  _assert_eq "muse consumer: layers valid local policy after provider config" \
    "LocalMuseModel" \
    "$(jq -r '.model' "$json_agent_home/.config/muse/settings.json")"
  _assert_eq "muse consumer: drops layer permissions the app rejects" \
    "false" \
    "$(jq -r '. | has("permissions")' "$json_agent_home/.config/muse/settings.json")"

  # A live target that still carries a legacy permissions block (written by
  # the retired allow-list layer) must converge to settings Muse accepts,
  # even when no layer provides permissions anymore.
  muse_stale_home="$TEST_HOME/muse-stale-home"
  mkdir -p \
    "$muse_stale_home/.config/dot/merge-hooks.d/muse/settings.d" \
    "$muse_stale_home/.config/muse"
  cat >"$muse_stale_home/.config/muse/settings.json" <<JSON
{
  "model": "stale-model",
  "permissions": {"additionalDirectories": ["~"], "allow": ["StaleRule"]},
  "schema_version": 1
}
JSON
  HOME="$muse_stale_home" \
    _run_agentguard_json_merge_for_test muse "$muse_stale_home" >/dev/null 2>&1
  muse_stale_status=$?
  _assert_exit "muse consumer: stale permissions converge succeeds" \
    0 "$muse_stale_status"
  _assert_eq "muse consumer: stale permissions block is removed" \
    "false" \
    "$(jq -r '. | has("permissions")' "$muse_stale_home/.config/muse/settings.json")"
  _assert_eq "muse consumer: stale converge preserves other user settings" \
    "stale-model" \
    "$(jq -r '.model' "$muse_stale_home/.config/muse/settings.json")"

  rm -f \
    "$agentguard_fixture/claude/hooks.json" \
    "$agentguard_fixture/grok/hooks.json" \
    "$agentguard_fixture/muse/hooks.json"
  for json_agent in claude grok muse; do
    case "$json_agent" in
      claude) json_target="$json_agent_home/.claude/settings.json" ;;
      grok) json_target="$json_agent_home/.grok/hooks/agentguard.json" ;;
      muse) json_target="$json_agent_home/.config/muse/settings.json" ;;
    esac
    if [[ "$json_agent" != "grok" ]]; then
      json_last_good="$json_agent_home/$json_agent-last-good.json"
      cp "$json_target" "$json_last_good"
      rm -f "$json_target"
      ln -s "$json_last_good" "$json_target"
    fi
    json_merge_output=$(HOME="$json_agent_home" \
      _run_agentguard_json_merge_for_test "$json_agent" "$json_agent_home" 2>&1)
    json_merge_status=$?
    _assert_exit "$json_agent consumer: missing required provider is a failed refresh" \
      1 "$json_merge_status"
    _assert_contains "$json_agent consumer: missing provider reports the failed refresh" \
      "AgentGuard $json_agent integration unavailable" "$json_merge_output"
  done
  _assert_eq "agent consumers: missing provider assets preserve live native hooks" \
    "provider-claude-v2|provider-grok-v2|provider-muse-v2" \
    "$(
      jq -r '.hooks.ProviderEvent[0].hooks[0].command' \
        "$json_agent_home/.claude/settings.json" \
        "$json_agent_home/.grok/hooks/agentguard.json" \
        "$json_agent_home/.config/muse/settings.json" |
        paste -sd '|' -
    )"
  _assert_eq "agent consumers: missing provider preserves legacy target symlinks" \
    "link|link" \
    "$(
      test -L "$json_agent_home/.claude/settings.json" && printf link || printf regular
      printf '|'
      test -L "$json_agent_home/.config/muse/settings.json" && printf link || printf regular
    )"
  unset -f _run_agentguard_json_merge_for_test merge 2>/dev/null

  echo "=== Git config merge hook ==="

  git_home="$TEST_HOME/git-merge-home"
  mkdir -p "$git_home/.config/git"
  cat >"$git_home/.config/git/config" <<'GIT_CONFIG'
[push]
	default = simple
GIT_CONFIG
  cat >"$git_home/.gitconfig" <<'GIT_CONFIG'
[user]
	name = Local User
GIT_CONFIG

  HOME="$git_home" GIT_CONFIG_GLOBAL="$git_home/.gitconfig" \
    bash -c '
      . "$2"
      _log() { printf "%s\n" "$*"; }
      _warn() { printf "%s\n" "$*" >&2; }
      . "$1"
      merge
      merge
    ' _ "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/zz-git.serial.sh" \
    "$REAL_HOME/.local/lib/dotfiles/tests/dev/load-merge-api.sh"

  _assert_eq "Git config merge: managed push policy becomes globally effective" \
    "simple" \
    "$(HOME="$git_home" GIT_CONFIG_GLOBAL="$git_home/.gitconfig" \
      git config --global --includes --get push.default)"
  _assert_eq "Git config merge: preserves host-specific global settings" \
    "Local User" \
    "$(HOME="$git_home" GIT_CONFIG_GLOBAL="$git_home/.gitconfig" \
      git config --global --get user.name)"
  # shellcheck disable=SC2088 # Assert the literal portable Git config path.
  _assert_eq "Git config merge: records one portable managed include" \
    '~/.config/git/config' \
    "$(HOME="$git_home" GIT_CONFIG_GLOBAL="$git_home/.gitconfig" \
      git config --global --get-all include.path)"

  # Without ~/.gitconfig Git writes --global settings through the link into the
  # overlay checkout. These cases need Git's own file lookup, so they run
  # without GIT_CONFIG_GLOBAL.
  _git_local_run() {
    env -u GIT_CONFIG_GLOBAL -u XDG_CONFIG_HOME HOME="$git_local_home" "$@"
  }
  _git_local_merge() {
    # shellcheck disable=SC2016 # The child shell expands its own arguments.
    _git_local_run "$@" bash -c '
      . "$2"
      _log() { printf "%s\n" "$*"; }
      _warn() { printf "%s\n" "$*" >&2; }
      . "$1"
      merge
    ' _ "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/zz-git.serial.sh" \
      "$REAL_HOME/.local/lib/dotfiles/tests/dev/load-merge-api.sh"
  }
  # A home whose managed config is a link into a checkout, as Dot installs it.
  _git_local_fixture() {
    git_local_home=$(_tmpdir)
    mkdir -p "$git_local_home/.config/git" "$git_local_home/checkout"
    printf '[push]\n\tdefault = simple\n[include]\n\tpath = ~/.config/git/more\n' \
      >"$git_local_home/checkout/config"
    printf '[demo]\n\tlist = one\n' >"$git_local_home/.config/git/more"
    ln -s ../../checkout/config "$git_local_home/.config/git/config"
    git_local_shared=$(<"$git_local_home/checkout/config")
  }

  _git_local_fixture
  git_local_before=$(_git_local_run git config --includes --list)
  (umask 022 && _git_local_merge)
  _assert_eq "Git local config: a missing file is created private" "600" \
    "$(stat -c %a "$git_local_home/.gitconfig" 2>/dev/null || stat -f %Lp "$git_local_home/.gitconfig")"
  _assert_eq "Git local config: the new file changes no effective setting" \
    "$git_local_before" "$(_git_local_run git config --includes --list)"
  _git_local_run git config --global push.default current
  _git_local_run git config --global --add demo.list two
  _assert_eq "Git local config: --global writes leave the checkout alone" \
    "$git_local_shared" "$(<"$git_local_home/checkout/config")"
  git_local_file=$(<"$git_local_home/.gitconfig")
  _git_local_merge
  _git_local_merge
  _assert_eq "Git local config: later merges never touch the created file" \
    "$git_local_file" "$(<"$git_local_home/.gitconfig")"
  _assert_eq "Git local config: a machine's own setting wins" "current" \
    "$(_git_local_run git config --get push.default)"
  _assert_eq "Git local config: shared settings are read once" "one,two" \
    "$(_git_local_run git config --get-all demo.list | paste -sd, -)"

  # The marker still counts below other lines.
  printf '# my note\n%s\n' "$git_local_file" >"$git_local_home/.gitconfig"
  _git_local_merge
  _assert_eq "Git local config: the marker counts on any line" "current" \
    "$(_git_local_run git config --get push.default)"

  _git_local_fixture
  : >"$git_local_home/.gitconfig"
  _git_local_merge
  _assert_eq "Git local config: an empty file stays empty" "" \
    "$(<"$git_local_home/.gitconfig")"

  _git_local_fixture
  printf '[user]\n\tname = Local\n' >"$git_local_home/.gitconfig"
  _git_local_merge >/dev/null
  # shellcheck disable=SC2088 # Assert the literal portable Git config path.
  _assert_eq "Git local config: another existing file still gets the include" \
    '~/.config/git/config' \
    "$(_git_local_run git config --global --get-all include.path)"
  git_local_file=$(<"$git_local_home/.gitconfig")
  _git_local_merge
  _assert_eq "Git local config: a file with the include is never rewritten" \
    "$git_local_file" "$(<"$git_local_home/.gitconfig")"

  # A linked file belongs to whoever made the link, even while it is empty.
  _git_local_fixture
  : >"$git_local_home/linked"
  ln -s linked "$git_local_home/.gitconfig"
  _git_local_merge >/dev/null
  # shellcheck disable=SC2088 # Assert the literal portable Git config path.
  _assert_eq "Git local config: a linked file is handled as before" \
    'linked|~/.config/git/config' \
    "$(readlink "$git_local_home/.gitconfig")|$(_git_local_run git config --global --get-all include.path)"

  _git_local_fixture
  ln -s missing-target "$git_local_home/.gitconfig"
  _git_local_merge
  _assert_eq "Git local config: a link without a target stays as it is" \
    "missing-target|absent" \
    "$(readlink "$git_local_home/.gitconfig")|$([[ -e $git_local_home/missing-target ]] || printf absent)"

  # Only a changed XDG_CONFIG_HOME keeps Git from the managed file; the created
  # file then needs the include after all.
  _git_local_fixture
  _git_local_merge
  mkdir "$git_local_home/other-xdg"
  _git_local_merge XDG_CONFIG_HOME="$git_local_home/other-xdg" >/dev/null
  _assert_eq "Git local config: the include returns when Git skips the shared file" \
    "simple" "$(_git_local_run XDG_CONFIG_HOME="$git_local_home/other-xdg" \
      git config --includes --get push.default)"

  _git_local_fixture
  _git_local_merge GIT_CONFIG_GLOBAL="$git_local_home/.config/git/config"
  _assert_eq "Git local config: nothing is created under GIT_CONFIG_GLOBAL" "absent" \
    "$([[ -e $git_local_home/.gitconfig ]] || printf absent)"

  if ((EUID != 0)); then
    _git_local_fixture
    chmod 500 "$git_local_home"
    git_local_status=0
    git_local_output=$(_git_local_merge 2>&1) || git_local_status=$?
    chmod 700 "$git_local_home"
    _assert_eq "Git local config: a home that takes no new file does not fail the update" "0" "$git_local_status"
    _assert_contains "Git local config: a failed creation says what it means" \
      'could not create ~/.gitconfig' "$git_local_output"
  fi

  echo "=== GitHub CLI merge hook ==="

  gh_yq_bin=$(_merge_hook_mikefarah_yq 2>/dev/null || true)
  if [[ -n "$gh_yq_bin" ]]; then
    gh_home=$(_tmpdir)
    mkdir -p \
      "$gh_home/.config/dot/merge-hooks.d/gh/config.d" \
      "$gh_home/.config/gh"
    cat >"$gh_home/.config/gh/config.yml" <<'YAML'
git_protocol: https
local_only: keep
browser:
http_unix_socket:
aliases:
  old: old command
YAML
    cat >"$gh_home/.config/gh/hosts.yml" <<'YAML'
github.com:
  user: fixture-user
  oauth_token: seeded-token
YAML
    cat >"$gh_home/.config/dot/merge-hooks.d/gh/config.d/10-config.yml" <<'YAML'
git_protocol: ssh
editor: nvim
aliases:
  co: pr checkout
YAML
    cat >"$gh_home/.config/dot/merge-hooks.d/gh/config.d/20-extra.yaml" <<'YAML'
pager: delta
aliases:
  view: pr view
YAML
    _run_gh_merge_for_test() {
      unset -f merge 2>/dev/null
      # shellcheck source=/dev/null
      . "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/gh.sh"
      merge
    }
    gh_mock_bin=$(_mock_bin)
    cat >"$gh_mock_bin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$HOME/.gh-calls.log"
exit 1
GH
    chmod +x "$gh_mock_bin/gh"
    HOME="$gh_home" PATH="$gh_mock_bin:$PATH" _run_gh_merge_for_test
    gh_output=$("$gh_yq_bin" eval -o=json '.' "$gh_home/.config/gh/config.yml")
    _assert_contains "gh merge: source overrides existing scalar" \
      '"git_protocol": "ssh"' "$gh_output"
    _assert_contains "gh merge: preserves local-only key" \
      '"local_only": "keep"' "$gh_output"
    _assert_not_contains "gh merge: removes null browser defaults" \
      '"browser"' "$gh_output"
    _assert_not_contains "gh merge: removes null Unix-socket defaults" \
      '"http_unix_socket"' "$gh_output"
    _assert_contains "gh merge: first config layer applied" \
      '"co": "pr checkout"' "$gh_output"
    _assert_contains "gh merge: later config layer applied" \
      '"view": "pr view"' "$gh_output"
    if [[ ! -e "$gh_home/.gh-calls.log" && ! -e "$gh_home/.config/gh/github-pat" ]]; then
      _pass "gh preferences merge leaves credential loading to base"
    else
      _fail "gh preferences merge leaves credential loading to base"
    fi

    # Every later update rebuilds the config. A `gh` that runs meanwhile, or an
    # update that is killed, must find it with its managed settings. The merge
    # calls yq at each step, so a yq that looks at the live file sees them all.
    {
      cat <<'YQ'
#!/usr/bin/env bash
if grep -q '^git_protocol: ssh' "$HOME/.config/gh/config.yml"; then
  echo whole
else
  echo stripped
fi >>"$HOME/.seen"
YQ
      printf 'exec %q "$@"\n' "$gh_yq_bin"
    } >"$gh_mock_bin/yq"
    chmod +x "$gh_mock_bin/yq"
    printf 'editor: vim\n' >"$gh_home/.config/dot/merge-hooks.d/gh/config.d/30-new.yml"
    HOME="$gh_home" PATH="$gh_mock_bin:$PATH" DOT_FORCE=1 _run_gh_merge_for_test
    _assert_eq "gh merge: the live config keeps its managed settings all along" \
      "whole" "$(sort -u "$gh_home/.seen")"
    _assert_eq "gh merge: a later layer replaces an earlier one" \
      "vim" "$("$gh_yq_bin" eval '.editor' "$gh_home/.config/gh/config.yml")"
    _assert_eq "gh merge: a later update keeps the local-only key" \
      "keep" "$("$gh_yq_bin" eval '.local_only' "$gh_home/.config/gh/config.yml")"
    gh_new_home=$(_tmpdir)
    mkdir -p "$gh_new_home/.config/dot/merge-hooks.d"
    cp -R "$gh_home/.config/dot/merge-hooks.d/gh" "$gh_new_home/.config/dot/merge-hooks.d/"
    HOME="$gh_new_home" PATH="$gh_mock_bin:$PATH" _run_gh_merge_for_test
    _assert_eq "gh merge: a new config gets every layer" "ssh|delta|vim" \
      "$("$gh_yq_bin" eval '.git_protocol + "|" + .pager + "|" + .editor' "$gh_new_home/.config/gh/config.yml")"

    # A layer that cannot be merged must not take its settings, or even the
    # user's, out of the live config. It is the first of three here.
    gh_before=$(cksum <"$gh_home/.config/gh/config.yml")
    gh_layer="$gh_home/.config/dot/merge-hooks.d/gh/config.d/10-config.yml"
    cp "$gh_layer" "$gh_home/layer.good"
    for gh_broken in 'editor: [' '' '# only a comment' 'null' '- editor' $'editor: a\n---\neditor: b'; do
      printf '%s\n' "$gh_broken" >"$gh_layer"
      gh_output=$(HOME="$gh_home" PATH="$gh_mock_bin:$PATH" DOT_FORCE=1 _run_gh_merge_for_test 2>&1)
      _assert_eq "gh merge: a layer that reads '$gh_broken' leaves the live config alone" \
        "1|$gh_before" "$?|$(cksum <"$gh_home/.config/gh/config.yml")"
      _assert_contains "gh merge: a layer that reads '$gh_broken' is named" "$gh_layer" "$gh_output"
    done
    cp "$gh_home/layer.good" "$gh_layer"
    unset -f _run_gh_merge_for_test merge 2>/dev/null
  else
    echo "  SKIP: GitHub CLI merge hook assertions (mikefarah/yq unavailable)"
  fi

  echo ""
  echo "=== Sapling hook merge ==="

  # Sley owns the executable and its behavior. These synthetic fragments
  # spell an arbitrary HOME-relative gate to exercise dot's generic `$HOME`
  # expansion, readiness, and block policy; the tracked fragment's shdeps
  # resolution is covered below, and Sley's own suite covers the gate.
  _install_sapling_gate_fixture() {
    local fixture_home="$1"
    local gate="$fixture_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate"
    mkdir -p "${gate%/*}"
    printf '#!/usr/bin/env bash\nexit 0\n' >"$gate"
    chmod +x "$gate"
  }

  sl_gate_bin=$(_tmpdir)/bin
  mkdir -p "$sl_gate_bin"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$sl_gate_bin/sl"
  chmod +x "$sl_gate_bin/sl"

  sl_missing_hook_home=$(_tmpdir)
  mkdir -p "$sl_missing_hook_home/.config/dot/merge-hooks.d/sapling/hgrc.d"
  cat >"$sl_missing_hook_home/.config/dot/merge-hooks.d/sapling/hgrc.d/10-sley.hgrc" <<'EOF'
[hooks]
precommit.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
EOF
  cat >"$sl_missing_hook_home/.hgrc" <<'EOF'
# dot-managed:hgrc:sley-legacy begin
# DO NOT EDIT: changes will be overwritten by dot update
# source: .config/dot/merge-hooks.d/legacy-sapling-hooks.sh
[hooks]
precommit.sley = /old/legacy/hook
# dot-managed:hgrc:sley-legacy end
EOF
  # shellcheck disable=SC2016 # The inner shell expands REAL_HOME from env.
  env HOME="$sl_missing_hook_home" REAL_HOME="$REAL_HOME" PATH="$sl_gate_bin:$PATH" bash -c '
    set -euo pipefail
    . "$REAL_HOME/.local/lib/dotfiles/tests/dev/load-merge-api.sh"
    _log() { :; }
    # shellcheck source=/dev/null
    . "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/sapling.sh"
    merge
  '
  _assert_contains "sapling hook merge: missing gate preserves legacy block" \
    "/old/legacy/hook" "$(cat "$sl_missing_hook_home/.hgrc")"
  _assert_not_contains "sapling hook merge: missing gate does not install broken hook" \
    "$sl_missing_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" \
    "$(cat "$sl_missing_hook_home/.hgrc")"

  sl_non_hook_home=$(_tmpdir)
  mkdir -p "$sl_non_hook_home/.config/dot/merge-hooks.d/sapling/hgrc.d"
  _install_sapling_gate_fixture "$sl_non_hook_home"
  cat >"$sl_non_hook_home/.config/dot/merge-hooks.d/sapling/hgrc.d/10-mixed.hgrc" <<'EOF'
[hooks]
precommit.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
[ui]
username = Test User <test@example.com>
EOF
  # shellcheck disable=SC2016 # The inner shell expands REAL_HOME from env.
  env HOME="$sl_non_hook_home" REAL_HOME="$REAL_HOME" PATH="$sl_gate_bin:$PATH" bash -c '
    set -euo pipefail
    . "$REAL_HOME/.local/lib/dotfiles/tests/dev/load-merge-api.sh"
    _log() { :; }
    # shellcheck source=/dev/null
    . "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/sapling.sh"
    merge
  '
  sl_non_hook_hgrc=$(cat "$sl_non_hook_home/.hgrc")
  _assert_contains "sapling hook merge: non-hook assignment preserved" \
    "username = Test User <test@example.com>" "$sl_non_hook_hgrc"
  _assert_contains "sapling hook merge: non-hook assignment does not block hooks" \
    "precommit.sley = $sl_non_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" \
    "$sl_non_hook_hgrc"

  sl_hook_home=$(_tmpdir)
  mkdir -p "$sl_hook_home/.config/dot/merge-hooks.d/sapling/hgrc.d"
  _install_sapling_gate_fixture "$sl_hook_home"
  cat >"$sl_hook_home/.config/dot/merge-hooks.d/sapling/hgrc.d/10-sley.ini" <<'EOF'
[hooks]
precommit.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
pre-amend.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
pre-absorb.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
pre-record.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
pre-continue.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
pre-backout.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
pre-graft.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
pre-import.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
pre-fold.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
pre-split.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
pre-rebase.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
pre-histedit.sley = $HOME/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate
EOF
  cat >"$sl_hook_home/.hgrc" <<'EOF'
# dot-managed:hgrc:sley-legacy begin
# DO NOT EDIT: changes will be overwritten by dot update
# source: .config/dot/merge-hooks.d/legacy-sapling-hooks.sh
[hooks]
precommit.sley = /old/legacy/hook
# dot-managed:hgrc:sley-legacy end
EOF
  # shellcheck disable=SC2016 # The inner shell expands REAL_HOME from env.
  env HOME="$sl_hook_home" REAL_HOME="$REAL_HOME" PATH="$sl_gate_bin:$PATH" bash -c '
    set -euo pipefail
    . "$REAL_HOME/.local/lib/dotfiles/tests/dev/load-merge-api.sh"
    _log() { :; }
    # shellcheck source=/dev/null
    . "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/sapling.sh"
    merge
  '
  sl_hook_hgrc=$(cat "$sl_hook_home/.hgrc")
  _assert_contains "sapling hook merge: installs precommit gate" \
    "precommit.sley = $sl_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" "$sl_hook_hgrc"
  _assert_contains "sapling hook merge: installs pre-amend gate" \
    "pre-amend.sley = $sl_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" "$sl_hook_hgrc"
  _assert_contains "sapling hook merge: installs pre-absorb gate" \
    "pre-absorb.sley = $sl_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" "$sl_hook_hgrc"
  _assert_contains "sapling hook merge: installs pre-record gate" \
    "pre-record.sley = $sl_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" "$sl_hook_hgrc"
  _assert_contains "sapling hook merge: installs pre-continue gate" \
    "pre-continue.sley = $sl_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" "$sl_hook_hgrc"
  _assert_contains "sapling hook merge: installs pre-backout gate" \
    "pre-backout.sley = $sl_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" "$sl_hook_hgrc"
  _assert_contains "sapling hook merge: installs pre-graft gate" \
    "pre-graft.sley = $sl_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" "$sl_hook_hgrc"
  _assert_contains "sapling hook merge: installs pre-import gate" \
    "pre-import.sley = $sl_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" "$sl_hook_hgrc"
  _assert_contains "sapling hook merge: installs pre-fold gate" \
    "pre-fold.sley = $sl_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" "$sl_hook_hgrc"
  _assert_contains "sapling hook merge: installs pre-split gate" \
    "pre-split.sley = $sl_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" "$sl_hook_hgrc"
  _assert_contains "sapling hook merge: installs pre-rebase gate" \
    "pre-rebase.sley = $sl_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" "$sl_hook_hgrc"
  _assert_contains "sapling hook merge: installs pre-histedit gate" \
    "pre-histedit.sley = $sl_hook_home/.local/share/cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate" "$sl_hook_hgrc"
  _assert_contains "sapling hook merge: uses renamed source label" \
    "# source: .config/dot/merge-hooks.d/sapling/hgrc.d" "$sl_hook_hgrc"
  _assert_not_contains "sapling hook merge: legacy hook absent" \
    "/old/legacy/hook" "$sl_hook_hgrc"

  # The user's own settings share the file with the managed blocks. A failed
  # write or a lost end line must leave every line of theirs in place.
  sl_keep_home=$(_tmpdir)
  mkdir -p "$sl_keep_home/.config/dot/merge-hooks.d/sapling/hgrc.d"
  _install_sapling_gate_fixture "$sl_keep_home"
  cp "$sl_hook_home/.config/dot/merge-hooks.d/sapling/hgrc.d/10-sley.ini" \
    "$sl_keep_home/.config/dot/merge-hooks.d/sapling/hgrc.d/10-sley.ini"
  # Run the merge with files limited to $1 512-byte or 1-KiB blocks, which stops
  # a write partway like a full disk does. The limit comes after the libraries.
  _run_sapling_keep_merge() {
    # shellcheck disable=SC2016 # The inner shell expands its own variables.
    env HOME="$sl_keep_home" REAL_HOME="$REAL_HOME" SL_FILE_LIMIT="$1" \
      PATH="$sl_gate_bin:$PATH" bash -c '
      . "$REAL_HOME/.local/lib/dotfiles/tests/dev/load-merge-api.sh"
      _log() { :; }
      # shellcheck source=/dev/null
      . "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/sapling.sh"
      trap "" XFSZ
      ulimit -f "$SL_FILE_LIMIT"
      merge
    ' 2>&1
  }

  {
    printf '%s\n' '# dot-managed:hgrc:repo-check begin' '[hooks]' \
      'precommit.old = /old/gate' '# dot-managed:hgrc:repo-check end' '[alias]'
    for ((sl_line = 1; sl_line <= 6000; sl_line++)); do
      printf 'own%d = log\n' "$sl_line"
    done
  } >"$sl_keep_home/.hgrc"
  cp "$sl_keep_home/.hgrc" "$sl_keep_home/before"
  sl_keep_rc=0
  sl_keep_output=$(_run_sapling_keep_merge 16) || sl_keep_rc=$?
  if [[ $sl_keep_rc -ne 0 ]] && [[ $(<"$sl_keep_home/before") == "$(<"$sl_keep_home/.hgrc")" ]]; then
    _pass "sapling hook merge: a failed write keeps the user's settings"
  else
    _fail "sapling hook merge: a failed write keeps the user's settings" \
      "status $sl_keep_rc, $(grep -c '^own' "$sl_keep_home/.hgrc") of 6000 lines left: $sl_keep_output"
  fi
  sl_keep_rc=0
  sl_keep_output=$(_run_sapling_keep_merge unlimited) || sl_keep_rc=$?
  _assert_eq "sapling hook merge: the next merge succeeds and keeps the settings" \
    "0 6000 0" "$sl_keep_rc $(grep -c '^own' "$sl_keep_home/.hgrc") $(grep -c '/old/gate' "$sl_keep_home/.hgrc")"

  printf '%s\n' '# dot-managed:hgrc:repo-check begin' '[hooks]' \
    'precommit.old = /old/gate' '[ui]' 'username = Test User <test@example.com>' \
    >"$sl_keep_home/.hgrc"
  cp "$sl_keep_home/.hgrc" "$sl_keep_home/before"
  sl_keep_rc=0
  sl_keep_output=$(_run_sapling_keep_merge unlimited) || sl_keep_rc=$?
  if [[ $sl_keep_rc -ne 0 ]] && [[ $(<"$sl_keep_home/before") == "$(<"$sl_keep_home/.hgrc")" ]]; then
    _pass "sapling hook merge: a lost end line leaves the file unchanged"
  else
    _fail "sapling hook merge: a lost end line leaves the file unchanged" \
      "status $sl_keep_rc: $sl_keep_output"
  fi
  _assert_contains "sapling hook merge: a lost end line is reported" \
    "without its end line" "$sl_keep_output"

  # A linked file belongs to whatever manages its target.
  printf '%s\n' '# dot-managed:hgrc:repo-check begin' 'old' \
    '# dot-managed:hgrc:repo-check end' '[ui]' >"$sl_keep_home/target"
  cp "$sl_keep_home/target" "$sl_keep_home/before"
  ln -sf target "$sl_keep_home/.hgrc"
  sl_keep_rc=0
  sl_keep_output=$(_run_sapling_keep_merge unlimited) || sl_keep_rc=$?
  _assert_contains "sapling hook merge: a linked file that needs a change is reported" \
    "is a symlink" "$sl_keep_output"
  sl_keep_left=$(find "$sl_keep_home" -maxdepth 1 -name '.hgrc.*')
  if [[ $sl_keep_rc -ne 0 && -L $sl_keep_home/.hgrc && -z $sl_keep_left &&
    $(<"$sl_keep_home/before") == "$(<"$sl_keep_home/target")" ]]; then
    _pass "sapling hook merge: a linked file stays as it is, without leftovers"
  else
    _fail "sapling hook merge: a linked file stays as it is, without leftovers" \
      "status $sl_keep_rc, left: $sl_keep_left"
  fi
  rm "$sl_keep_home/.hgrc"
  _run_sapling_keep_merge unlimited >/dev/null
  mv "$sl_keep_home/.hgrc" "$sl_keep_home/target"
  ln -s target "$sl_keep_home/.hgrc"
  sl_keep_rc=0
  sl_keep_output=$(_run_sapling_keep_merge unlimited) || sl_keep_rc=$?
  _assert_eq "sapling hook merge: a linked file that is up to date passes" \
    "0" "$sl_keep_rc"

  # The tracked fragment names Sley only by its shdeps coordinates. Serve the
  # gate from a provider root outside shdeps' default layout so only the
  # resolver, never a spelled install path, can produce the hgrc entries.
  sl_dep_home=$(_tmpdir)
  sl_dep_root=$(_tmpdir)/sley-dev-clone
  sl_dep_gate=$sl_dep_root/share/sley/hooks/sapling/sley-commit-gate
  mkdir -p "$sl_dep_home/.config/dot/merge-hooks.d/sapling/hgrc.d" "${sl_dep_gate%/*}"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$sl_dep_gate"
  chmod +x "$sl_dep_gate"
  cp "$REAL_HOME/.config/dot/merge-hooks.d/sapling/hgrc.d/10-sley.ini" \
    "$sl_dep_home/.config/dot/merge-hooks.d/sapling/hgrc.d/10-sley.ini"
  sl_dep_bin=$(_tmpdir)/bin
  mkdir -p "$sl_dep_bin"
  cat >"$sl_dep_bin/shdeps" <<'SHDEPS'
#!/usr/bin/env bash
[[ $1 == dep-file && $2 == cgraf78/sley && -f $SL_DEP_ROOT/$3 ]] || exit 1
printf '%s/%s\n' "$SL_DEP_ROOT" "$3"
SHDEPS
  chmod +x "$sl_dep_bin/shdeps"
  _run_sapling_dep_merge() {
    # shellcheck disable=SC2016 # The inner shell expands REAL_HOME from env.
    env HOME="$sl_dep_home" REAL_HOME="$REAL_HOME" SL_DEP_ROOT="$1" \
      PATH="$sl_dep_bin:$sl_gate_bin:$PATH" bash -c '
      set -euo pipefail
      . "$REAL_HOME/.local/lib/dotfiles/tests/dev/load-merge-api.sh"
      _log() { :; }
      # shellcheck source=/dev/null
      . "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/sapling.sh"
      merge
    '
  }

  cat >"$sl_dep_home/.hgrc" <<'HGRC'
# dot-managed:hgrc:sley begin
# DO NOT EDIT: changes will be overwritten by dot update
# source: .config/dot/merge-hooks.d/sapling/hgrc.d
[hooks]
precommit.sley = /previous/sley/gate
# dot-managed:hgrc:sley end
HGRC
  _run_sapling_dep_merge "$sl_dep_root/absent"
  sl_dep_hgrc=$(cat "$sl_dep_home/.hgrc")
  _assert_contains "sapling hook merge: absent provider keeps the previous block" \
    "precommit.sley = /previous/sley/gate" "$sl_dep_hgrc"
  # shellcheck disable=SC2016 # Literal token text, not an expansion.
  _assert_not_contains "sapling hook merge: absent provider writes no unresolved token" \
    '${shdeps:' "$sl_dep_hgrc"

  _run_sapling_dep_merge "$sl_dep_root"
  sl_dep_hgrc=$(cat "$sl_dep_home/.hgrc")
  # shellcheck disable=SC2016 # Literal token text, not an expansion.
  _assert_eq "sapling hook merge: every tracked hook resolves through shdeps" \
    "$(grep -cF '${shdeps:' "$REAL_HOME/.config/dot/merge-hooks.d/sapling/hgrc.d/10-sley.ini")" \
    "$(grep -cF ".sley = $sl_dep_gate" <<<"$sl_dep_hgrc")"
  # shellcheck disable=SC2016 # Literal token text, not an expansion.
  _assert_not_contains "sapling hook merge: resolved block keeps no token" \
    '${shdeps:' "$sl_dep_hgrc"
  _assert_not_contains "sapling hook merge: resolved block replaces the old gate" \
    "/previous/sley/gate" "$sl_dep_hgrc"
  # shellcheck disable=SC2016 # Literal token text, not an expansion.
  _assert_contains "sapling hook merge: tracked fragment names Sley by shdeps reference" \
    '${shdeps:cgraf78/sley/share/sley/hooks/sapling/sley-commit-gate}' \
    "$(cat "$REAL_HOME/.config/dot/merge-hooks.d/sapling/hgrc.d/10-sley.ini")"
  _assert_not_contains "sapling hook merge: tracked fragment spells no install layout" \
    ".local/share/cgraf78" \
    "$(cat "$REAL_HOME/.config/dot/merge-hooks.d/sapling/hgrc.d/10-sley.ini")"

  # Token expansion handles several tokens per line, keeps surrounding text,
  # and rejects a token without a relative path or a closing brace instead of
  # guessing or writing it through literally.
  # shellcheck disable=SC2016 # The inner shell expands REAL_HOME from env.
  sl_dep_expand=$(env HOME="$sl_dep_home" REAL_HOME="$REAL_HOME" \
    SL_DEP_ROOT="$sl_dep_root" PATH="$sl_dep_bin:$PATH" bash -c '
    set -euo pipefail
    . "$REAL_HOME/.local/lib/dotfiles/tests/dev/load-merge-api.sh"
    # shellcheck source=/dev/null
    . "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/sapling.sh"
    rel=share/sley/hooks/sapling/sley-commit-gate
    _sapling_expand_deps "a \${shdeps:cgraf78/sley/$rel} b \${shdeps:cgraf78/sley/$rel} c"
    printf "%s\n" "$REPLY"
    for malformed in "x \${shdeps:cgraf78/sley} y" "x \${shdeps:cgraf78/sley/$rel y"; do
      if _sapling_expand_deps "$malformed"; then
        printf "accepted\n"
      else
        printf "rejected\n"
      fi
    done
  ')
  _assert_eq "sapling hook merge: expands every token in a line" \
    "a $sl_dep_gate b $sl_dep_gate c"$'\n'"rejected"$'\n'"rejected" "$sl_dep_expand"

  echo ""
  unset -f jq
  echo "=== Claude config merge hook ==="

  CLAUDE_DIR="$TEST_HOME/.claude"
  CLAUDE_SETTINGS="$CLAUDE_DIR/settings.json"
  CLAUDE_AGENTGUARD_ASSETS="$TEST_HOME/agentguard-claude-assets"
  rm -rf "$CLAUDE_DIR"
  mkdir -p \
    "$CLAUDE_DIR" \
    "$CLAUDE_AGENTGUARD_ASSETS/_shared" \
    "$CLAUDE_AGENTGUARD_ASSETS/claude" \
    "$TEST_HOME/.config/dot/merge-hooks.d/claude/settings.d"
  printf '{"hooks": {}}\n' >"$CLAUDE_AGENTGUARD_ASSETS/claude/hooks.json"
  cat >"$CLAUDE_AGENTGUARD_ASSETS/_shared/reconcile-hooks.jq" <<'JQ'
# This section tests dotfiles' later Claude policy merge, not AgentGuard's
# provider semantics. Preserve the live fixture so the local layer remains the
# only variable under test.
($d[0] // {})
JQ

  _CLAUDE_HOOK="$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/claude.sh"

  _run_claude_merge() (
    unset -f merge _merge_claude_settings 2>/dev/null
    # shellcheck source=/dev/null
    . "$_CLAUDE_HOOK"
    # shellcheck disable=SC2329 # Detected indirectly by command -v.
    claude() { :; }
    # shellcheck disable=SC2329 # Invoked by the sourced merge hook.
    dot_agentguard_integration_file() {
      if [[ "$1" == "claude" && "$2" == "hooks.json" ]]; then
        printf '%s/claude/hooks.json\n' "$CLAUDE_AGENTGUARD_ASSETS"
      elif [[ "$1" == "_shared" && "$2" == "reconcile-hooks.jq" ]]; then
        printf '%s/_shared/reconcile-hooks.jq\n' "$CLAUDE_AGENTGUARD_ASSETS"
      else
        return 1
      fi
    }
    merge
  )

  rm -rf "$TEST_HOME/.config/dot/merge-hooks.d/claude/settings.d"
  mkdir -p "$TEST_HOME/.config/dot/merge-hooks.d/claude/settings.d"
  cat >"$CLAUDE_SETTINGS" <<'JSON'
{
  "permissions": {
    "allow": [
      "Glob(*)",
      "Read(*)",
      "Bash(npm test:*)"
    ]
  }
}
JSON
  cat >"$TEST_HOME/.config/dot/merge-hooks.d/claude/settings.d/10-settings.json" <<'JSON'
{
  "permissions": {
    "allow": [
      "Glob",
      "Read"
    ]
  }
}
JSON

  _run_claude_merge 2>/dev/null
  claude_allow=$(jq -r '.permissions.allow[]' "$CLAUDE_SETTINGS")
  _assert_contains "claude hook: bare glob permission kept" "Glob" "$claude_allow"
  _assert_contains "claude hook: bare read permission kept" "Read" "$claude_allow"
  _assert_contains "claude hook: scoped bash permission kept" "Bash(npm test:*)" "$claude_allow"
  _assert_not_contains "claude hook: stale glob wildcard normalized" "Glob(*)" "$claude_allow"
  _assert_not_contains "claude hook: stale read wildcard normalized" "Read(*)" "$claude_allow"

  rm -rf "$CLAUDE_DIR"
  rm -rf "$TEST_HOME/.local/state/dot/overlays/dev"
  rm -rf "$TEST_HOME/.config/dot/merge-hooks.d/claude/settings.d"
  mkdir -p "$TEST_HOME/.config/dot/merge-hooks.d/claude/settings.d"

  # Hook-array dedup: a prior version of this merge concatenated every event's
  # hook groups without deduplicating, so each `dot update` run appended
  # another full copy forever (a real incident: 107 duplicate UserPromptSubmit
  # groups accumulated in a live settings.json, each one a separate hook
  # process Claude had to run per prompt). These cases lock in idempotency,
  # self-healing of already-corrupted files, and correct replace-not-duplicate
  # behavior when a hook's own config (e.g. timeout) changes.
  mkdir -p "$CLAUDE_DIR" "$TEST_HOME/.config/dot/merge-hooks.d/claude/settings.d"
  cat >"$TEST_HOME/.config/dot/merge-hooks.d/claude/settings.d/10-settings.json" <<'JSON'
{
  "hooks": {
    "UserPromptSubmit": [
      {
        "hooks": [{"command": "agent-hook-prompt-submit", "timeout": 10, "type": "command"}],
        "matcher": ""
      }
    ]
  }
}
JSON

  # Repeat merges against a clean start must not grow the array.
  printf '{}\n' >"$CLAUDE_SETTINGS"
  _run_claude_merge 2>/dev/null
  _run_claude_merge 2>/dev/null
  _run_claude_merge 2>/dev/null
  claude_ups_count=$(jq '.hooks.UserPromptSubmit | length' "$CLAUDE_SETTINGS")
  _assert_eq "claude hook: repeat merges do not accumulate duplicate hook groups" \
    "1" "$claude_ups_count"

  # Self-healing: a file already corrupted by the old accretive-merge bug
  # (multiple byte-identical groups) must collapse to one canonical copy.
  jq -n '{hooks: {UserPromptSubmit: [
    {hooks: [{command: "agent-hook-prompt-submit", timeout: 10, type: "command"}], matcher: ""},
    {hooks: [{command: "agent-hook-prompt-submit", timeout: 10, type: "command"}], matcher: ""},
    {hooks: [{command: "agent-hook-prompt-submit", timeout: 10, type: "command"}], matcher: ""}
  ]}}' >"$CLAUDE_SETTINGS"
  claude_self_heal_output=$(_run_claude_merge 2>&1)
  claude_self_heal_status=$?
  _assert_exit "claude hook: duplicate self-heal merge succeeds" \
    0 "$claude_self_heal_status"
  [[ $claude_self_heal_status -eq 0 ]] || printf '%s\n' "$claude_self_heal_output"
  claude_ups_count=$(jq '.hooks.UserPromptSubmit | length' "$CLAUDE_SETTINGS")
  _assert_eq "claude hook: an already-duplicated settings.json self-heals to one copy" \
    "1" "$claude_ups_count"

  # Genuinely distinct groups for the same event (different matcher) must both
  # survive — dedup is by identity, not a blunt "collapse everything" pass.
  rm -rf "$TEST_HOME/.local/state/dot/overlays/dev"
  printf '{}\n' >"$CLAUDE_SETTINGS"
  cat >"$TEST_HOME/.config/dot/merge-hooks.d/claude/settings.d/10-settings.json" <<'JSON'
{
  "hooks": {
    "PreToolUse": [
      {"hooks": [{"command": "agent-hook-pre-bash", "timeout": 600, "type": "command"}], "matcher": "Bash"},
      {"hooks": [{"command": "agent-hook-pre-edit", "timeout": 10, "type": "command"}], "matcher": "Edit|Write"}
    ]
  }
}
JSON
  _run_claude_merge 2>/dev/null
  claude_pre_count=$(jq '.hooks.PreToolUse | length' "$CLAUDE_SETTINGS")
  _assert_eq "claude hook: distinct matcher groups for the same event both survive" \
    "2" "$claude_pre_count"

  # A config-only change (new timeout, same matcher+command) must replace the
  # stale group in place, not sit duplicated alongside it.
  rm -rf "$TEST_HOME/.local/state/dot/overlays/dev"
  jq -n '{hooks: {UserPromptSubmit: [
    {hooks: [{command: "agent-hook-prompt-submit", timeout: 10, type: "command"}], matcher: ""}
  ]}}' >"$CLAUDE_SETTINGS"
  cat >"$TEST_HOME/.config/dot/merge-hooks.d/claude/settings.d/10-settings.json" <<'JSON'
{
  "hooks": {
    "UserPromptSubmit": [
      {
        "hooks": [{"command": "agent-hook-prompt-submit", "timeout": 20, "type": "command"}],
        "matcher": ""
      }
    ]
  }
}
JSON
  _run_claude_merge 2>/dev/null
  claude_ups_count=$(jq '.hooks.UserPromptSubmit | length' "$CLAUDE_SETTINGS")
  _assert_eq "claude hook: a timeout-only config change replaces the stale group" \
    "1" "$claude_ups_count"
  claude_ups_timeout=$(jq '.hooks.UserPromptSubmit[0].hooks[0].timeout' "$CLAUDE_SETTINGS")
  _assert_eq "claude hook: the replaced group carries the new timeout value" \
    "20" "$claude_ups_timeout"

  rm -rf "$CLAUDE_DIR"
  rm -rf "$TEST_HOME/.config/dot/merge-hooks.d/claude/settings.d"
  mkdir -p "$TEST_HOME/.config/dot/merge-hooks.d/claude/settings.d"

  echo "=== Grok config merge hook ==="

  grok_config_home="$TEST_HOME/grok-config-merge-home"
  grok_config_dst="$grok_config_home/.grok/config.toml"
  grok_config_user_hooks="$grok_config_home/.grok/hooks/user.json"
  grok_config_native_hooks="$grok_config_home/.grok/hooks/agentguard.json"
  grok_config_native_rules="$grok_config_home/.grok/rules/agent-rules.md"
  grok_config_family="$grok_config_home/.config/dot/merge-hooks.d/grok-config/config.d"
  mkdir -p \
    "$grok_config_family" \
    "$grok_config_home/.grok/hooks" \
    "$grok_config_home/.grok/rules"
  cp "$REAL_HOME/.config/dot/merge-hooks.d/grok-config/config.d/"*.toml \
    "$grok_config_family/"
  grok_sandbox_family="$grok_config_home/.config/dot/merge-hooks.d/grok-config/sandbox.d"
  grok_sandbox_dst="$grok_config_home/.grok/sandbox.toml"
  grok_sandbox_grant="$grok_config_home/.local/state/agentguard"
  mkdir -p "$grok_sandbox_family"
  cp "$REAL_HOME/.config/dot/merge-hooks.d/grok-config/sandbox.d/"*.toml \
    "$grok_sandbox_family/"
  _grok_config_seed_toml() {
    cat >"$grok_config_dst" <<'TOML'
[cli]
installer = "internal"

[marketplace]
default_skills_installs_purged = true

[[marketplace.sources]]
name = "xAI Official"
git = "https://example.test/marketplace.git"

[ui]
permission_mode = "always-approve"

[compat.claude]
hooks = true
skills = true
TOML
  }

  _grok_config_probe() {
    python3 - "$grok_config_dst" <<'PY'
import sys, tomllib
from pathlib import Path
data = tomllib.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
claude = data.get("compat", {}).get("claude", {})
sources = data["marketplace"]["sources"]
disabled = data.get("plugins", {}).get("disabled", [])
deny = data.get("permission", {}).get("deny", [])
status_line = data.get("ui", {}).get("status_line", {})
skill_disabled = data.get("skills", {}).get("disabled", [])
print(
    "|".join(
        [
            str(claude.get("hooks", "<unset>")).lower(),
            str(claude.get("rules", "<unset>")).lower(),
            str(claude.get("agents", "<unset>")).lower(),
            str(claude.get("skills", "<unset>")).lower(),
            str(claude.get("mcps", "<unset>")).lower(),
            data["ui"]["permission_mode"],
            sources[0]["name"],
            "security-guidance"
            if "security-guidance" in disabled
            else "<no-plugin-disable>",
            data.get("sandbox", {}).get("profile", "<unset>"),
            "Bash(rm -rf *)" if "Bash(rm -rf *)" in deny else "<no-rm-deny>",
            status_line.get("type", "<unset>"),
            ",".join(status_line.get("items", [])),
            "gstack-autoplan"
            if "gstack-autoplan" in skill_disabled
            else "<no-autoplan>",
            "keep-investigate"
            if "gstack-investigate" not in skill_disabled
            else "<investigate-disabled>",
        ]
    )
)
PY
  }

  _run_grok_config_merge() (
    unset -f merge 2>/dev/null
    # shellcheck source=/dev/null
    . "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/grok-config.sh"
    HOME="$grok_config_home" merge
  )

  grok_config_gate_output=$(
    # shellcheck disable=SC2329 # Invoked by the sourced merge hook.
    _dot_tool_any_command() { return 1; }
    export -f _dot_tool_any_command
    printf '{"keep":true}\n' >"$grok_config_user_hooks"
    printf 'theme="dark"\n' >"$grok_config_dst"
    _run_grok_config_merge 2>&1
  )
  grok_config_gate_status=$?
  _assert_exit "Grok config merge: absent grok is a successful no-op" \
    0 "$grok_config_gate_status"
  _assert_eq "Grok config merge: absent grok emits no output" \
    "" "$grok_config_gate_output"
  _assert_eq "Grok config merge: absent grok preserves config.toml" \
    'theme="dark"' "$(cat "$grok_config_dst")"

  grok_yq_bin=$(_merge_hook_mikefarah_yq 2>/dev/null || true)
  if [[ -n $grok_yq_bin ]]; then
    _grok_config_seed_toml
    printf '{"keep":true}\n' >"$grok_config_user_hooks"
    grok_config_output=$(_run_grok_config_merge 2>&1)
    grok_config_status=$?
    _assert_exit "Grok config merge: no native targets is a successful skip" \
      0 "$grok_config_status"
    _assert_eq "Grok config merge: no native targets leaves mcps unset" \
      "true|<unset>|<unset>|true|<unset>|always-approve|xAI Official|<no-plugin-disable>|workspace-agent-state|Bash(rm -rf *)|builtin|cwd,model,context,session-name|<no-autoplan>|keep-investigate" \
      "$(_grok_config_probe)"
    grok_config_deny=$(
      python3 - "$grok_config_dst" <<'PY'
import sys, tomllib
from pathlib import Path
data = tomllib.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
print("\n".join(data.get("permission", {}).get("deny", [])))
PY
    )
    _assert_contains "Grok config merge: denies ~/.ssh credential reads" \
      "Read(~/.ssh/**)" "$grok_config_deny"
    _assert_not_contains "Grok config merge: deny rules do not embed a home path" \
      "/home/" "$grok_config_deny"

    printf '{"hooks":{}}\n' >"$grok_config_native_hooks"
    grok_config_output=$(_run_grok_config_merge 2>&1)
    grok_config_status=$?
    _assert_exit "Grok config merge: native hooks only refreshes config.toml" \
      0 "$grok_config_status"
    _assert_contains "Grok config merge: logs the Grok config layer" \
      "Grok config" "$grok_config_output"
    _assert_eq "Grok config merge: native hooks only disables hooks; mcps stay unset" \
      "false|<unset>|<unset>|true|<unset>|always-approve|xAI Official|<no-plugin-disable>|workspace-agent-state|Bash(rm -rf *)|builtin|cwd,model,context,session-name|<no-autoplan>|keep-investigate" \
      "$(_grok_config_probe)"

    _grok_config_seed_toml
    rm -f "$grok_config_native_hooks"
    printf '# grok rules\n' >"$grok_config_native_rules"
    _run_grok_config_merge >/dev/null
    _assert_eq "Grok config merge: native rules only disables rules/agents" \
      "true|false|false|true|<unset>|always-approve|xAI Official|<no-plugin-disable>|workspace-agent-state|Bash(rm -rf *)|builtin|cwd,model,context,session-name|<no-autoplan>|keep-investigate" \
      "$(_grok_config_probe)"

    _grok_config_seed_toml
    printf '{"hooks":{}}\n' >"$grok_config_native_hooks"
    printf '{"keep":true}\n' >"$grok_config_user_hooks"
    # Snapshot exact bytes with POSIX od: capability CI runs this suite with an
    # audited command allowlist that has no sha256sum, and a missing hasher
    # turned both snapshots empty so the comparison below passed vacuously.
    grok_config_hooks_bytes=$(od -An -tx1 -v "$grok_config_user_hooks")
    _assert_contains "Grok config merge: sibling hooks snapshot holds the opening brace byte" \
      "7b" "$grok_config_hooks_bytes"
    _run_grok_config_merge >/dev/null
    _assert_eq "Grok config merge: both native targets disable Claude-compat cells" \
      "false|false|false|true|<unset>|always-approve|xAI Official|<no-plugin-disable>|workspace-agent-state|Bash(rm -rf *)|builtin|cwd,model,context,session-name|<no-autoplan>|keep-investigate" \
      "$(_grok_config_probe)"
    grok_config_hooks_bytes_after=$(od -An -tx1 -v "$grok_config_user_hooks")
    _assert_eq "Grok config merge: leaves sibling ~/.grok/hooks/user.json unchanged" \
      "$grok_config_hooks_bytes" "$grok_config_hooks_bytes_after"

    grok_config_again_status=0
    _run_grok_config_merge >/dev/null || grok_config_again_status=$?
    _assert_exit "Grok config merge: second run is idempotent" \
      0 "$grok_config_again_status"
    _assert_eq "Grok config merge: second run keeps the same Claude-compat cells" \
      "false|false|false|true|<unset>|always-approve|xAI Official|<no-plugin-disable>|workspace-agent-state|Bash(rm -rf *)|builtin|cwd,model,context,session-name|<no-autoplan>|keep-investigate" \
      "$(_grok_config_probe)"

    _grok_config_seed_toml
    rm -f "$grok_config_native_hooks" "$grok_config_native_rules"
    cat >"$grok_config_family/99-gated.toml" <<'TOML'
[compat.claude]
hooks = false

[relay]
enabled = true
TOML
    _run_grok_config_merge >/dev/null
    grok_config_relay=$(
      python3 - "$grok_config_dst" <<'PY'
import sys, tomllib
from pathlib import Path
data = tomllib.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
print(str(data.get("relay", {}).get("enabled", "<unset>")).lower())
PY
    )
    _assert_eq "Grok config merge: ungated tables survive empty compat.claude" \
      "true" "$grok_config_relay"
    _assert_eq "Grok config merge: gated-empty compat.claude leaves user hooks" \
      "true|<unset>|<unset>|true|<unset>|always-approve|xAI Official|<no-plugin-disable>|workspace-agent-state|Bash(rm -rf *)|builtin|cwd,model,context,session-name|<no-autoplan>|keep-investigate" \
      "$(_grok_config_probe)"
    rm -f "$grok_config_family/99-gated.toml"

    _grok_sandbox_probe() {
      python3 - "$grok_sandbox_dst" <<'PY'
import sys, tomllib
from pathlib import Path
profiles = tomllib.loads(Path(sys.argv[1]).read_text(encoding="utf-8")).get("profiles", {})
agent = profiles.get("workspace-agent-state", {})
print(
    "|".join(
        [
            ",".join(sorted(profiles)),
            agent.get("extends", "<unset>"),
            ",".join(agent.get("read_write", [])),
        ]
    )
)
PY
    }

    # Grok creates sandbox.toml as an empty file. The profile grants an
    # absolute path because Grok reads `~/...` as a path under CWD.
    _grok_config_seed_toml
    rm -rf "$grok_config_home/.local"
    : >"$grok_sandbox_dst"
    grok_sandbox_status=0
    _run_grok_config_merge >/dev/null 2>&1 || grok_sandbox_status=$?
    _assert_exit "Grok sandbox merge: empty sandbox.toml merges" \
      0 "$grok_sandbox_status"
    _assert_eq "Grok sandbox merge: defines the AgentGuard state profile" \
      "workspace-agent-state|workspace|$grok_sandbox_grant" \
      "$(_grok_sandbox_probe)"
    _assert_eq "Grok sandbox merge: creates the grant directory privately" \
      "700" "$(stat -c '%a' "$grok_sandbox_grant" 2>/dev/null ||
        stat -f '%Lp' "$grok_sandbox_grant")"
    mkdir "$grok_config_home/umask-probe"
    _assert_eq "Grok sandbox merge: missing parents get the normal umask" \
      "$(stat -c '%a' "$grok_config_home/umask-probe" 2>/dev/null ||
        stat -f '%Lp' "$grok_config_home/umask-probe")" \
      "$(stat -c '%a' "${grok_sandbox_grant%/*}" 2>/dev/null ||
        stat -f '%Lp' "${grok_sandbox_grant%/*}")"
    rmdir "$grok_config_home/umask-probe"

    # User profiles survive, and an existing grant keeps its own mode.
    chmod 750 "$grok_sandbox_grant"
    cat >"$grok_sandbox_dst" <<'TOML'
[profiles.mine]
extends = "strict"
TOML
    _run_grok_config_merge >/dev/null
    _assert_eq "Grok sandbox merge: keeps user-defined profiles" \
      "mine,workspace-agent-state|workspace|$grok_sandbox_grant" \
      "$(_grok_sandbox_probe)"
    # The overlay owns its profile whole: keys a user or an older layer added
    # (a wider extends, extra grants) must not survive and widen the policy.
    cat >"$grok_sandbox_dst" <<'TOML'
[profiles.mine]
extends = "strict"

[profiles.workspace-agent-state]
extends = "devbox"
read_write = ["/"]
restrict_network = false
TOML
    _run_grok_config_merge >/dev/null
    _assert_eq "Grok sandbox merge: replaces a drifted owned profile whole" \
      "mine,workspace-agent-state|workspace|$grok_sandbox_grant|extends,read_write|strict" \
      "$(
        python3 - "$grok_sandbox_dst" <<'PY'
import sys, tomllib
from pathlib import Path
profiles = tomllib.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))["profiles"]
agent = profiles["workspace-agent-state"]
print("|".join([
    ",".join(sorted(profiles)),
    agent["extends"],
    ",".join(agent["read_write"]),
    ",".join(sorted(agent)),
    profiles["mine"]["extends"],
]))
PY
      )"
    _assert_eq "Grok sandbox merge: leaves an existing grant's mode alone" \
      "750" "$(stat -c '%a' "$grok_sandbox_grant" 2>/dev/null ||
        stat -f '%Lp' "$grok_sandbox_grant")"

    # Without a sandbox layer the profile is undefined, and Grok refuses to
    # start under an undefined profile. The fallback is built-in workspace,
    # never a weaker current profile such as `off`.
    _grok_config_seed_toml
    printf '[sandbox]\nprofile = "off"\n' >>"$grok_config_dst"
    : >"$grok_sandbox_dst"
    mv "$grok_sandbox_family" "$grok_sandbox_family.off"
    _run_grok_config_merge >/dev/null
    _assert_contains "Grok config merge: undefined profile falls back to workspace, not off" \
      "|workspace|Bash(rm -rf *)|" "$(_grok_config_probe)"

    # A corrupt sandbox.toml is preserved and fails the refresh, but
    # config.toml still converges. A current profile that is itself no
    # longer defined is replaced too, or Grok would refuse to start.
    mv "$grok_sandbox_family.off" "$grok_sandbox_family"
    _grok_config_seed_toml
    printf '[sandbox]\nprofile = "workspace-agent-state"\n' >>"$grok_config_dst"
    printf 'not toml {' >"$grok_sandbox_dst"
    grok_sandbox_corrupt_status=0
    grok_sandbox_corrupt_output=$(_run_grok_config_merge 2>&1) ||
      grok_sandbox_corrupt_status=$?
    _assert_exit "Grok sandbox merge: corrupt sandbox.toml fails the refresh" \
      1 "$grok_sandbox_corrupt_status"
    _assert_contains "Grok sandbox merge: reports a corrupt sandbox.toml" \
      "corrupt" "$grok_sandbox_corrupt_output"
    _assert_eq "Grok sandbox merge: corrupt sandbox.toml bytes are unchanged" \
      "not toml {" "$(cat "$grok_sandbox_dst")"
    _assert_contains "Grok sandbox merge: corrupt sandbox.toml falls back to workspace" \
      "|workspace|Bash(rm -rf *)|" "$(_grok_config_probe)"
    # A fresh config must never end up without a profile: Grok's default is
    # unsandboxed. A grant that cannot be created fails the sandbox merge.
    rm -f "$grok_config_dst"
    : >"$grok_sandbox_dst"
    rm -rf "$grok_config_home/.local"
    mkdir -p "$grok_config_home/.local/state"
    ln -s "$grok_config_home/missing/dir" "$grok_sandbox_grant"
    grok_sandbox_fresh_status=0
    _run_grok_config_merge >/dev/null 2>&1 || grok_sandbox_fresh_status=$?
    rm -f "$grok_sandbox_grant"
    _assert_exit "Grok sandbox merge: uncreatable grant fails the refresh" \
      1 "$grok_sandbox_fresh_status"
    grok_sandbox_fresh_profile=$(
      python3 - "$grok_config_dst" <<'PY'
import sys, tomllib
from pathlib import Path
data = tomllib.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
print(data.get("sandbox", {}).get("profile", "<unset>"))
PY
    )
    _assert_eq "Grok config merge: fresh config falls back to workspace" \
      "workspace" "$grok_sandbox_fresh_profile"

    # A symlinked sandbox.toml is preserved and named as a symlink.
    : >"$grok_config_home/sandbox-target.toml"
    ln -sfn "$grok_config_home/sandbox-target.toml" "$grok_sandbox_dst"
    grok_sandbox_link_status=0
    grok_sandbox_link_output=$(_run_grok_config_merge 2>&1) ||
      grok_sandbox_link_status=$?
    _assert_exit "Grok sandbox merge: symlinked sandbox.toml fails the refresh" \
      1 "$grok_sandbox_link_status"
    _assert_contains "Grok sandbox merge: reports a symlinked sandbox.toml" \
      "symlink" "$grok_sandbox_link_output"
    _assert_eq "Grok sandbox merge: symlink target stays empty" \
      "" "$(cat "$grok_config_home/sandbox-target.toml")"
    rm -f "$grok_sandbox_dst"
    : >"$grok_sandbox_dst"

    _grok_config_profile() {
      python3 - "$grok_config_dst" <<'PY'
import sys, tomllib
from pathlib import Path
data = tomllib.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
print(data.get("sandbox", {}).get("profile", "<unset>"))
PY
    }

    # Grok type-checks the whole [profiles] map: one malformed entry makes
    # every custom profile unresolvable. A malformed layer is refused, so it
    # cannot break the file, and the config falls back to workspace.
    cat >"$grok_sandbox_family/05-malformed.toml" <<'TOML'
[profiles]
scalar = 1

[profiles.stringgrant]
read_write = "~/not-an-array"
TOML
    _grok_config_seed_toml
    : >"$grok_sandbox_dst"
    grok_sandbox_malformed_status=0
    grok_sandbox_malformed_output=$(_run_grok_config_merge 2>&1) ||
      grok_sandbox_malformed_status=$?
    rm -f "$grok_sandbox_family/05-malformed.toml"
    _assert_exit "Grok sandbox merge: malformed layer fails the refresh" \
      1 "$grok_sandbox_malformed_status"
    _assert_contains "Grok sandbox merge: names the invalid layer" \
      "invalid Grok sandbox layer" "$grok_sandbox_malformed_output"
    _assert_eq "Grok sandbox merge: malformed layer is not written" \
      "" "$(cat "$grok_sandbox_dst")"
    _assert_eq "Grok config merge: malformed layer falls back to workspace" \
      "workspace" "$(_grok_config_profile)"

    # A user's own malformed profile already in sandbox.toml makes Grok drop
    # ours too, so the gate must not select it even though it is defined.
    _grok_config_seed_toml
    cat >"$grok_sandbox_dst" <<'TOML'
[profiles.mine]
read_write = "/not-an-array"
TOML
    _run_grok_config_merge >/dev/null 2>&1
    _assert_contains "Grok sandbox merge: still defines our profile beside a bad one" \
      "workspace-agent-state" "$(cat "$grok_sandbox_dst")"
    _assert_eq "Grok config merge: schema-invalid sandbox.toml falls back to workspace" \
      "workspace" "$(_grok_config_profile)"
    : >"$grok_sandbox_dst"

    # An empty or comment-only sandbox layer (yq reads it as null) is a
    # no-op, not a failed merge.
    printf '# placeholder\n' >"$grok_sandbox_family/00-empty.toml"
    grok_sandbox_empty_status=0
    _run_grok_config_merge >/dev/null 2>&1 || grok_sandbox_empty_status=$?
    rm -f "$grok_sandbox_family/00-empty.toml"
    _assert_exit "Grok sandbox merge: comment-only layer is a no-op" \
      0 "$grok_sandbox_empty_status"
    _assert_eq "Grok sandbox merge: comment-only layer keeps the profile" \
      "workspace-agent-state|workspace|$grok_sandbox_grant" \
      "$(_grok_sandbox_probe)"
    : >"$grok_sandbox_dst"

    # A non-table `sandbox` value must not empty the whole layer.
    _grok_config_seed_toml
    cat >"$grok_config_family/99-scalar-sandbox.toml" <<'TOML'
sandbox = "x"

[relay]
enabled = true
TOML
    _run_grok_config_merge >/dev/null 2>&1
    rm -f "$grok_config_family/99-scalar-sandbox.toml"
    _assert_eq "Grok config merge: scalar sandbox keeps the rest of its layer" \
      "true" \
      "$(
        python3 - "$grok_config_dst" <<'PY'
import sys, tomllib
from pathlib import Path
data = tomllib.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
print(str(data.get("relay", {}).get("enabled", "<unset>")).lower())
PY
      )"
    unset -f _grok_sandbox_probe _grok_config_profile

    # Native hooks make the gated layer non-empty so dest is parsed. With
    # no ungated tables, an empty gated layer would skip without seeing
    # the corrupt file.
    printf '{"hooks":{}}\n' >"$grok_config_native_hooks"
    printf 'not toml {' >"$grok_config_dst"
    grok_config_corrupt_output=$(_run_grok_config_merge 2>&1)
    grok_config_corrupt_status=$?
    _assert_exit "Grok config merge: preserves a corrupt destination" \
      1 "$grok_config_corrupt_status"
    _assert_contains "Grok config merge: reports a corrupt destination" \
      "corrupt" "$grok_config_corrupt_output"
    _assert_eq "Grok config merge: corrupt destination bytes are unchanged" \
      "not toml {" "$(cat "$grok_config_dst")"
  else
    echo "SKIP: Grok config merge tests require mikefarah yq"
  fi
  unset -f _run_grok_config_merge _grok_config_seed_toml _grok_config_probe merge 2>/dev/null

  # ---------------------------------------------------------------------------
  # Tests: hive-memory merge hook
  # ---------------------------------------------------------------------------

  echo ""
  echo "=== Hive Memory merge hook ==="

  _HIVE_HOOK="$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/hive-memory.sh"
  _HIVE_BIN=$(_mock_bin)
  _HIVE_LOG=$(_tmpdir)/hm.log
  # The hook finds the real hm only through shdeps. Model dep-file at a
  # location outside shdeps' default layout so no fixed path can satisfy it.
  _HIVE_CORE=$(_tmpdir)/provider/hive-memory/hm
  export _HIVE_CORE
  cat >"$_HIVE_BIN/shdeps" <<'SHDEPS'
#!/usr/bin/env bash
if [[ "$*" == "dep-file cgraf78/hive-memory hm" && -f $_HIVE_CORE ]]; then
  printf '%s\n' "$_HIVE_CORE"
  exit 0
fi
exit 1
SHDEPS
  chmod +x "$_HIVE_BIN/shdeps"

  cat >"$_HIVE_BIN/hm" <<'HM'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$HIVE_MEMORY_HM_LOG"
if [[ "${1:-}" == "--config" ]]; then
  shift 2
fi
case "$1 $2" in
  "stores show")
    if [[ "${HIVE_MEMORY_STORES_SHOW_RC:-0}" != 0 ]]; then
      # A failing hm can still print a parsable report first.
      [[ "${HIVE_MEMORY_STORES_SHOW_JSON_ON_FAILURE:-0}" != 1 ]] ||
        printf '%s\n' "$HIVE_MEMORY_STORES_SHOW_JSON"
      exit "$HIVE_MEMORY_STORES_SHOW_RC"
    fi
    if [[ -n ${HIVE_MEMORY_STORES_SHOW_JSON:-} ]]; then
      printf '%s\n' "$HIVE_MEMORY_STORES_SHOW_JSON"
    else
      printf '{}\n'
    fi
    ;;
  "stores init")
    root=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --root)
          shift
          root=$1
          ;;
      esac
      shift || break
    done
    mkdir -p "$root"
    printf '%s\n' 'schema_version = 1' >"$root/manifest.toml"
    ;;
  "stores list")
    exit "${HIVE_MEMORY_STORES_LIST_RC:-0}"
    ;;
esac
HM
  chmod +x "$_HIVE_BIN/hm"

  _run_hive_merge() {
    local old_path="$PATH" rc
    unset -f merge _hive_memory_config _hive_memory_effective_store_spec \
      _hive_memory_cloud_root_for _hive_memory_cloud_root_named \
      _hive_memory_warn _hive_memory_init_default_store \
      _hive_memory_check_config \
      _hive_memory_core_path _hive_memory_core_installed hm 2>/dev/null
    # shellcheck source=/dev/null
    . "$_HIVE_HOOK"
    # shellcheck disable=SC2329 # merge resolves this fixture through command lookup.
    hm() {
      "$_HIVE_BIN/hm" "$@"
    }
    export HIVE_MEMORY_HM_LOG="$_HIVE_LOG"
    export HIVE_MEMORY_STORES_LIST_RC="${HIVE_MEMORY_STORES_LIST_RC:-}"
    export HIVE_MEMORY_STORES_SHOW_RC="${HIVE_MEMORY_STORES_SHOW_RC:-}"
    export HIVE_MEMORY_STORES_SHOW_JSON="${HIVE_MEMORY_STORES_SHOW_JSON:-}"
    export PATH="$_HIVE_BIN:$PATH"
    hash -r
    # Callers that inspect the hook row set _HIVE_MERGE_STDOUT to a file.
    merge >"${_HIVE_MERGE_STDOUT:-/dev/null}"
    rc=$?
    export PATH="$old_path"
    hash -r
    unset -f hm
    return "$rc"
  }

  _write_hive_personal_config() {
    local config="${1:-$TEST_HOME/.config/hive-memory/config.toml}"
    mkdir -p "$(dirname "$config")"
    cat >"$config" <<'TOML'
default_store = "personal"

[stores.personal]
root = "${HOME}/gdrive/hive-memory/personal"
description = "Personal memory"
sensitivity = "private"
TOML
  }

  _hive_show_json() {
    local name="$1" root="$2" description="$3" sensitivity="$4" available="$5"
    printf '{"name":"%s","config":{"root":"%s","expected_id":null,"description":"%s","sensitivity":"%s"},"manifest":null,"available":%s,"effective_agent_policy":null}' \
      "$name" "$root" "$description" "$sensitivity" "$available"
  }

  _hive_default_config=$(
    unset HIVE_MEMORY_CONFIG XDG_CONFIG_HOME
    HOME="$TEST_HOME"
    # shellcheck source=/dev/null
    . "$_HIVE_HOOK"
    _hive_memory_config || exit $?
    printf '%s' "$REPLY"
  )
  _assert_eq "hive hook config: unset XDG uses HOME fallback" \
    "$TEST_HOME/.config/hive-memory/config.toml" "$_hive_default_config"

  _hive_empty_xdg_config=$(
    unset HIVE_MEMORY_CONFIG
    HOME="$TEST_HOME"
    XDG_CONFIG_HOME=""
    # shellcheck source=/dev/null
    . "$_HIVE_HOOK"
    _hive_memory_config
    printf '%s' "$REPLY"
  )
  _assert_eq "hive hook config: empty XDG uses HOME fallback" \
    "$TEST_HOME/.config/hive-memory/config.toml" "$_hive_empty_xdg_config"

  _hive_relative_xdg_config=$(
    unset HIVE_MEMORY_CONFIG
    HOME="$TEST_HOME"
    XDG_CONFIG_HOME="relative/config"
    # shellcheck source=/dev/null
    . "$_HIVE_HOOK"
    _hive_memory_config
    printf '%s' "$REPLY"
  )
  _assert_eq "hive hook config: relative XDG uses HOME fallback" \
    "$TEST_HOME/.config/hive-memory/config.toml" "$_hive_relative_xdg_config"

  _hive_absolute_xdg_config=$(
    unset HIVE_MEMORY_CONFIG HOME
    XDG_CONFIG_HOME="/var/lib/example-config"
    # shellcheck source=/dev/null
    . "$_HIVE_HOOK"
    _hive_memory_config
    printf '%s' "$REPLY"
  )
  _assert_eq "hive hook config: absolute XDG works without HOME" \
    "/var/lib/example-config/hive-memory/config.toml" "$_hive_absolute_xdg_config"

  _hive_missing_root_rc=0
  _hive_missing_root_config=$(
    unset HIVE_MEMORY_CONFIG XDG_CONFIG_HOME HOME
    # shellcheck source=/dev/null
    . "$_HIVE_HOOK"
    _hive_memory_config || exit $?
    printf '%s' "$REPLY"
  ) || _hive_missing_root_rc=$?
  _assert_eq "hive hook config: missing XDG and HOME fails closed" \
    "1" "$_hive_missing_root_rc"
  _assert_eq "hive hook config: missing roots do not invent a path" \
    "" "$_hive_missing_root_config"

  _hive_explicit_config=$(
    HOME="$TEST_HOME"
    HIVE_MEMORY_CONFIG="relative/explicit.toml"
    XDG_CONFIG_HOME="/var/lib/example-config"
    # shellcheck source=/dev/null
    . "$_HIVE_HOOK"
    _hive_memory_config
    printf '%s' "$REPLY"
  )
  _assert_eq "hive hook config: explicit override wins unchanged" \
    "relative/explicit.toml" "$_hive_explicit_config"

  _hive_empty_explicit_config=$(
    # shellcheck disable=SC2030 # This fixture is intentionally subshell-local.
    HOME="$TEST_HOME"
    HIVE_MEMORY_CONFIG=""
    # shellcheck disable=SC2030 # This fixture is intentionally subshell-local.
    XDG_CONFIG_HOME="/var/lib/example-config"
    export HOME HIVE_MEMORY_CONFIG XDG_CONFIG_HOME
    # shellcheck source=/dev/null
    . "$_HIVE_HOOK"
    _hive_memory_config
    printf '%s' "$REPLY"
  )
  _assert_eq "hive hook config: empty explicit override still wins" \
    "" "$_hive_empty_explicit_config"

  unset HIVE_MEMORY_CONFIG XDG_CONFIG_HOME
  mkdir -p "$TEST_HOME/.config/hive-memory"
  _write_hive_personal_config
  export HIVE_MEMORY_STORES_SHOW_JSON
  HIVE_MEMORY_STORES_SHOW_JSON=$(_hive_show_json personal \
    "$TEST_HOME/hive-store/personal" "Personal memory" private false)
  : >"$_HIVE_LOG"
  _run_hive_merge 2>/dev/null
  _assert_file_exists "hive hook: initializes configured default store" \
    "$TEST_HOME/hive-store/personal/manifest.toml"
  _assert_contains "hive hook: checks managed config cheaply" \
    "--config $TEST_HOME/.config/hive-memory/config.toml stores list --json" \
    "$(cat "$_HIVE_LOG")"
  _assert_not_contains "hive hook: skips update-time doctor" \
    "doctor --quick" "$(cat "$_HIVE_LOG")"

  rm -rf "$TEST_HOME/hive-store/personal"
  cat >"$TEST_HOME/.config/hive-memory/config.local.toml" <<'TOML'
[stores.personal]
root = "${HOME}/hive-store/personal"
TOML
  HIVE_MEMORY_STORES_SHOW_JSON=$(_hive_show_json personal \
    "$TEST_HOME/hive-store/personal" "Personal memory" private false)
  : >"$_HIVE_LOG"
  _run_hive_merge 2>/dev/null
  _assert_file_exists "hive hook: initializes effective layered store root" \
    "$TEST_HOME/hive-store/personal/manifest.toml"
  _assert_contains "hive hook: asks Hive for effective layered store config" \
    "--config $TEST_HOME/.config/hive-memory/config.toml stores show --json" \
    "$(cat "$_HIVE_LOG")"

  _HIVE_LITERAL_ROOT="$TEST_HOME/provider-\$HOME"
  HIVE_MEMORY_STORES_SHOW_JSON=$(_hive_show_json personal \
    "$_HIVE_LITERAL_ROOT" "Personal memory" private false)
  : >"$_HIVE_LOG"
  _run_hive_merge 2>/dev/null
  _assert_contains "hive hook: preserves provider-resolved root bytes" \
    "stores init personal --root $_HIVE_LITERAL_ROOT" "$(cat "$_HIVE_LOG")"

  rm -rf "$TEST_HOME/hive-store"
  export HIVE_MEMORY_STORES_SHOW_RC=7
  : >"$_HIVE_LOG"
  _hive_invalid_layer_output=$(_run_hive_merge 2>&1)
  unset HIVE_MEMORY_STORES_SHOW_RC
  _assert_contains "hive hook: invalid layered config warns without initializing" \
    "effective config unavailable" "$_hive_invalid_layer_output"
  _assert_not_contains "hive hook: invalid layered config skips store init" \
    "stores init" "$(cat "$_HIVE_LOG")"

  # Dot runs hooks under pipefail, so hm failing after printing a parsable
  # report always meant "unavailable"; the merge harness runs without it, so
  # the outcome is asserted explicitly rather than inherited.
  export HIVE_MEMORY_STORES_SHOW_RC=1 HIVE_MEMORY_STORES_SHOW_JSON_ON_FAILURE=1
  : >"$_HIVE_LOG"
  _hive_failed_report_output=$(_run_hive_merge 2>&1)
  unset HIVE_MEMORY_STORES_SHOW_RC HIVE_MEMORY_STORES_SHOW_JSON_ON_FAILURE
  _assert_contains "hive hook: failing hm with a parsable report warns" \
    "effective config unavailable" "$_hive_failed_report_output"
  _assert_not_contains "hive hook: failing hm with a parsable report skips store init" \
    "stores init" "$(cat "$_HIVE_LOG")"

  # The tracked launcher exits 127 for every call when the real hm is not
  # installed (Android, or a client without a dependency provider).
  _hive_absent_core_stdout=$(_tmpfile)
  export HIVE_MEMORY_STORES_SHOW_RC=127 HIVE_MEMORY_STORES_LIST_RC=127
  : >"$_HIVE_LOG"
  _hive_absent_core_output=$(_HIVE_MERGE_STDOUT=$_hive_absent_core_stdout \
    _run_hive_merge 2>&1)
  _hive_absent_core_rc=$?
  _assert_exit "hive hook: absent hm core is a successful no-op" \
    0 "$_hive_absent_core_rc"
  _assert_eq "hive hook: absent hm core emits no warning" \
    "" "$_hive_absent_core_output"
  _assert_eq "hive hook: absent hm core prints no Hive Memory row" \
    "" "$(cat "$_hive_absent_core_stdout")"
  _assert_not_contains "hive hook: absent hm core skips the config check" \
    "stores list" "$(cat "$_HIVE_LOG")"

  # The launcher also exits 127 for an unavailable AgentGuard. With the core
  # installed, that is a broken install, not an absent tool.
  mkdir -p "${_HIVE_CORE%/*}"
  printf '#!/bin/sh\nexit 0\n' >"$_HIVE_CORE"
  chmod +x "$_HIVE_CORE"
  : >"$_HIVE_LOG"
  _hive_broken_launcher_output=$(_run_hive_merge 2>&1)
  rm -f "$_HIVE_CORE"
  unset HIVE_MEMORY_STORES_SHOW_RC HIVE_MEMORY_STORES_LIST_RC
  _assert_contains "hive hook: 127 with an installed core still warns" \
    "effective config unavailable" "$_hive_broken_launcher_output"
  _assert_contains "hive hook: 127 with an installed core reports the config check" \
    "config check reported issues" "$_hive_broken_launcher_output"
  unset HIVE_MEMORY_STORES_SHOW_JSON

  _HIVE_XDG_CONFIG=$(_tmpdir)/config
  _HIVE_XDG_STORE=$(_tmpdir)/store
  mkdir -p "$_HIVE_XDG_CONFIG/hive-memory"
  cat >"$_HIVE_XDG_CONFIG/hive-memory/config.toml" <<TOML
default_store = "xdg"

[stores.xdg]
  root = "$_HIVE_XDG_STORE"
TOML
  HIVE_MEMORY_STORES_SHOW_JSON=$(_hive_show_json xdg \
    "$_HIVE_XDG_STORE" "" private false)
  export HIVE_MEMORY_STORES_SHOW_JSON
  : >"$_HIVE_LOG"
  _hive_xdg_no_home_rc=0
  _hive_xdg_no_home_output=$(
    set -u
    unset HIVE_MEMORY_CONFIG HOME
    # shellcheck disable=SC2031 # The earlier fixture assignment cannot escape its subshell.
    export XDG_CONFIG_HOME="$_HIVE_XDG_CONFIG"
    _run_hive_merge
  ) 2>&1 || _hive_xdg_no_home_rc=$?
  _assert_eq "hive hook: absolute XDG merge works without HOME under nounset" \
    "0" "$_hive_xdg_no_home_rc"
  _assert_eq "hive hook: HOME-less XDG merge emits no path diagnostic" \
    "" "$_hive_xdg_no_home_output"
  _assert_file_exists "hive hook: absolute XDG config initializes its store" \
    "$_HIVE_XDG_STORE/manifest.toml"
  _assert_contains "hive hook: absolute XDG config drives initialization" \
    "stores init xdg --root $_HIVE_XDG_STORE" "$(cat "$_HIVE_LOG")"
  _assert_contains "hive hook: validates the selected XDG config" \
    "--config $_HIVE_XDG_CONFIG/hive-memory/config.toml stores list --json" \
    "$(cat "$_HIVE_LOG")"

  _HIVE_NEWLINE_CONFIG=$(_tmpdir)/config$'\n'
  _HIVE_NEWLINE_STORE=$(_tmpdir)/newline-store
  mkdir -p "$(dirname "$_HIVE_NEWLINE_CONFIG")"
  cat >"$_HIVE_NEWLINE_CONFIG" <<TOML
default_store = "newline"

[stores.newline]
root = "$_HIVE_NEWLINE_STORE"
TOML
  HIVE_MEMORY_STORES_SHOW_JSON=$(_hive_show_json newline \
    "$_HIVE_NEWLINE_STORE" "" private false)
  export HIVE_MEMORY_STORES_SHOW_JSON
  : >"$_HIVE_LOG"
  HIVE_MEMORY_CONFIG="$_HIVE_NEWLINE_CONFIG" _run_hive_merge 2>/dev/null
  _assert_file_exists "hive hook: explicit config preserves trailing newline bytes" \
    "$_HIVE_NEWLINE_STORE/manifest.toml"
  _assert_file_exists "hive hook: explicit newline config remains at the exact path" \
    "$_HIVE_NEWLINE_CONFIG"

  : >"$_HIVE_LOG"
  _run_hive_merge 2>/dev/null
  _init_count=$(grep -c 'stores init personal' "$_HIVE_LOG" || true)
  _assert_eq "hive hook: existing manifest skips init" "0" "$_init_count"
  _assert_contains "hive hook: existing manifest still checks config" \
    "--config $TEST_HOME/.config/hive-memory/config.toml stores list --json" \
    "$(cat "$_HIVE_LOG")"

  rm -rf "$TEST_HOME/.config/hive-memory" "$TEST_HOME/gdrive"

  mkdir -p "$TEST_HOME/.config/hive-memory"
  _write_hive_personal_config
  HIVE_MEMORY_STORES_SHOW_JSON=$(_hive_show_json personal \
    "$TEST_HOME/gdrive/hive-memory/personal" "Personal memory" private false)
  export HIVE_MEMORY_STORES_SHOW_JSON
  : >"$_HIVE_LOG"
  _hive_missing_cloud_log=$(_tmpdir)/hook-row
  _hive_missing_cloud_output=$(
    _HIVE_MERGE_STDOUT=$_hive_missing_cloud_log _run_hive_merge 2>&1
  )
  _assert_eq "hive hook: a machine without the drive gets no warning" \
    "" "$_hive_missing_cloud_output"
  _assert_contains "hive hook: a machine without the drive is logged" \
    "no $TEST_HOME/gdrive on this machine" "$(cat "$_hive_missing_cloud_log")"
  _assert_not_contains "hive hook: a machine without the drive gets no store" \
    "stores init" "$(cat "$_HIVE_LOG")"
  _assert_contains "hive hook: missing cloud root still checks config" \
    "--config $TEST_HOME/.config/hive-memory/config.toml stores list --json" \
    "$(cat "$_HIVE_LOG")"

  # A drive that was set up and is gone leaves its link behind.
  ln -s "$TEST_HOME/no-such-drive" "$TEST_HOME/gdrive"
  : >"$_HIVE_LOG"
  _hive_dangling_output=$(_run_hive_merge 2>&1)
  rm -f "$TEST_HOME/gdrive"
  _assert_contains "hive hook: a drive whose target is gone warns" \
    "warning: Hive Memory cloud root not available: $TEST_HOME/gdrive" \
    "$_hive_dangling_output"
  _assert_not_contains "hive hook: a drive whose target is gone gets no store" \
    "stores init" "$(cat "$_HIVE_LOG")"

  # The folder of an unmounted drive is there and empty.
  mkdir -p "$TEST_HOME/gdrive"
  : >"$_HIVE_LOG"
  _hive_unmounted_output=$(_run_hive_merge 2>&1)
  _assert_contains "hive hook: unmounted drive folder warns" \
    "no store at $TEST_HOME/gdrive/hive-memory/personal" "$_hive_unmounted_output"
  _assert_not_contains "hive hook: unmounted drive folder gets no store" \
    "stores init" "$(cat "$_HIVE_LOG")"
  # By glob, because this suite's PATH has no `ls`: a listing that cannot run
  # looks like an empty folder.
  _assert_eq "hive hook: unmounted drive folder stays empty" "" "$(
    cd "$TEST_HOME/gdrive" || {
      printf 'no folder'
      exit
    }
    shopt -s dotglob nullglob
    entries=(*)
    printf '%s' "${entries[*]-}"
  )"

  : >"$_HIVE_LOG"
  export HIVE_MEMORY_STORES_LIST_RC=7
  _hive_config_fail_output=$(_run_hive_merge 2>&1)
  unset HIVE_MEMORY_STORES_LIST_RC
  _assert_contains "hive hook: config check failure warns" \
    "config check reported issues" "$_hive_config_fail_output"
  _assert_not_contains "hive hook: config failure does not run doctor" \
    "doctor --quick" "$(cat "$_HIVE_LOG")"

  rm -rf "$TEST_HOME/.config/hive-memory" "$TEST_HOME/gdrive"

  mkdir -p "$TEST_HOME/.config/hive-memory"
  cat >"$TEST_HOME/.config/hive-memory/config.toml" <<'TOML'
default_store = "local"

[stores.local]
root = "${HOME}/.local/share/hive-memory/local"
description = "Local memory"
sensitivity = "private"
TOML
  HIVE_MEMORY_STORES_SHOW_JSON=$(_hive_show_json local \
    "$TEST_HOME/.local/share/hive-memory/local" "Local memory" private false)
  export HIVE_MEMORY_STORES_SHOW_JSON
  : >"$_HIVE_LOG"
  _hive_local_output=$(_run_hive_merge 2>&1)
  _assert_not_contains "hive hook: local root does not require gdrive" \
    "cloud root not available" "$_hive_local_output"
  _assert_file_exists "hive hook: local root initializes without cloud root" \
    "$TEST_HOME/.local/share/hive-memory/local/manifest.toml"

  rm -rf "$TEST_HOME/.config/hive-memory" "$TEST_HOME/gdrive"

  mkdir -p "$TEST_HOME/.config/hive-memory"
  cat >"$TEST_HOME/.config/hive-memory/config.toml" <<'TOML'
default_store = "local"

[stores.local]
root = "${HOME}/.local/share/hive-memory/sensitivity-only"
sensitivity = "private"
TOML
  HIVE_MEMORY_STORES_SHOW_JSON=$(_hive_show_json local \
    "$TEST_HOME/.local/share/hive-memory/sensitivity-only" "" private false)
  export HIVE_MEMORY_STORES_SHOW_JSON
  : >"$_HIVE_LOG"
  _run_hive_merge 2>/dev/null
  _hive_sensitivity_args=$(cat "$_HIVE_LOG")
  _assert_contains "hive hook: omitted description preserves sensitivity flag" \
    "--sensitivity private" "$_hive_sensitivity_args"
  _assert_not_contains "hive hook: sensitivity is not shifted into description" \
    "--description private" "$_hive_sensitivity_args"

  rm -rf "$TEST_HOME/.config/hive-memory" "$TEST_HOME/.local/share/hive-memory"

  echo "=== Mise merge hook ==="
  _MISE_HOOK="$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/mise.sh"
  mise_home=$(_tmpdir)
  mise_bin=$(_mock_bin)
  mise_log=$mise_home/mise.log
  mkdir -p "$mise_home/.config/mise"
  cat >"$mise_bin/mise" <<'MISE'
#!/usr/bin/env bash
printf 'token=%s args=%s ignored=%s lockfile_mode=%s\n' "${MISE_GITHUB_TOKEN:-}" "$*" \
  "${MISE_IGNORED_CONFIG_PATHS:-}" "${MISE_LOCKFILE_MODE:-}" >>"$MISE_TEST_LOG"
[[ "${MISE_FAIL_INSTALL:-0}" != 1 || "$1" != install ]] || exit 1
[[ "${MISE_FAIL_PRUNE:-0}" != 1 || "$1" != prune ]]
MISE
  cat >"$mise_bin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$MISE_GH_LOG"
printf '%s\n' gh-token
GH
  chmod +x "$mise_bin/mise" "$mise_bin/gh"
  mise_gh_log=$mise_home/gh.log
  _run_mise_merge() (
    local interactive=${1:-0}
    unset -f merge 2>/dev/null
    . "$_MISE_HOOK"
    # shellcheck disable=SC2329 # The sourced hook invokes this override.
    _mise_interactive() { [[ $interactive -eq 1 ]]; }
    merge
  )
  unset MISE_GITHUB_TOKEN GITHUB_TOKEN DOT_TEST_GH MISE_IGNORED_CONFIG_PATHS \
    MISE_LOCKFILE_MODE
  : >"$mise_log"
  # shellcheck disable=SC2031 # PATH assignments below are command-scoped fixtures.
  PREFIX=/data/data/com.termux/files/usr HOME="$mise_home" PATH="$mise_bin:$PATH" \
    MISE_TEST_LOG="$mise_log" _run_mise_merge
  _assert_file_content 'Mise merge: Android skips unsupported release tooling' '' "$mise_log"

  : >"$mise_log"
  rm -f "$mise_home/.config/mise/config.toml"
  # shellcheck disable=SC2031 # PATH assignments below are command-scoped fixtures.
  HOME="$mise_home" PATH="$mise_bin:$PATH" MISE_TEST_LOG="$mise_log" _run_mise_merge
  _assert_file_content 'Mise merge: absent config is a no-op' '' "$mise_log"

  printf '[tools]\n' >"$mise_home/.config/mise/config.toml"
  : >"$mise_log"
  # shellcheck disable=SC2031 # PATH assignments below are command-scoped fixtures.
  HOME="$mise_home" PATH="$mise_bin:$PATH" MISE_TEST_LOG="$mise_log" \
    GITHUB_TOKEN=actions-token _run_mise_merge
  _assert_contains 'Mise merge: trusts the tracked config' \
    'args=trust ' "$(<"$mise_log")"
  _assert_contains 'Mise merge: installs only the lockfile graph' \
    'token=actions-token args=install --locked' "$(<"$mise_log")"
  _assert_contains 'Mise merge: prunes unused tool versions after success' \
    "args=prune --yes ignored=$mise_home/.dot-backup:$mise_home/.dotfiles-backup" \
    "$(<"$mise_log")"
  _assert_not_contains 'Mise merge: install does not ignore backup configs' \
    'args=install --locked ignored=/' "$(<"$mise_log")"
  _assert_contains 'Mise merge: install runs in merge lockfile mode' \
    'args=install --locked ignored= lockfile_mode=merge' "$(<"$mise_log")"
  _assert_contains 'Mise merge: prune runs in merge lockfile mode' \
    "args=prune --yes ignored=$mise_home/.dot-backup:$mise_home/.dotfiles-backup lockfile_mode=merge" \
    "$(<"$mise_log")"

  : >"$mise_log"
  # shellcheck disable=SC2031 # PATH assignments below are command-scoped fixtures.
  HOME="$mise_home" PATH="$mise_bin:$PATH" MISE_TEST_LOG="$mise_log" \
    GITHUB_TOKEN=actions-token MISE_LOCKFILE_MODE=generate _run_mise_merge
  _assert_not_contains 'Mise merge: a caller lockfile mode cannot rewrite the lock' \
    'lockfile_mode=generate' "$(<"$mise_log")"
  _assert_contains 'Mise merge: the hook forces merge mode over a caller setting' \
    'args=install --locked ignored= lockfile_mode=merge' "$(<"$mise_log")"

  : >"$mise_log"
  # shellcheck disable=SC2031 # PATH assignments below are command-scoped fixtures.
  HOME="$mise_home" PATH="$mise_bin:$PATH" MISE_TEST_LOG="$mise_log" \
    GITHUB_TOKEN=actions-token MISE_IGNORED_CONFIG_PATHS=/srv/scratch \
    _run_mise_merge
  _assert_contains 'Mise merge: prune keeps a caller ignore list' \
    "args=prune --yes ignored=/srv/scratch:$mise_home/.dot-backup:$mise_home/.dotfiles-backup" \
    "$(<"$mise_log")"

  : >"$mise_log"
  # shellcheck disable=SC2031 # PATH assignments below are command-scoped fixtures.
  if HOME="$mise_home" PATH="$mise_bin:$PATH" MISE_TEST_LOG="$mise_log" \
    GITHUB_TOKEN=actions-token MISE_FAIL_PRUNE=1 _run_mise_merge; then
    _pass 'Mise merge: failed prune is advisory'
  else
    _fail 'Mise merge: failed prune is advisory'
  fi

  : >"$mise_log"
  rm -f "$mise_gh_log"
  # shellcheck disable=SC2031 # PATH assignments below are command-scoped fixtures.
  HOME="$mise_home" PATH="$mise_bin:$PATH" MISE_TEST_LOG="$mise_log" \
    MISE_GH_LOG="$mise_gh_log" MISE_GITHUB_TOKEN=existing-token \
    GITHUB_TOKEN=actions-token _run_mise_merge
  _assert_contains 'Mise merge: preserves an existing dedicated token' \
    'token=existing-token args=install --locked' "$(<"$mise_log")"
  _assert_file_missing 'Mise merge: an existing token skips gh' "$mise_gh_log"

  : >"$mise_log"
  rm -f "$mise_gh_log"
  # shellcheck disable=SC2031 # PATH assignments below are command-scoped fixtures.
  HOME="$mise_home" PATH="$mise_bin:$PATH" MISE_TEST_LOG="$mise_log" \
    MISE_GH_LOG="$mise_gh_log" GITHUB_TOKEN=actions-token _run_mise_merge
  _assert_contains 'Mise merge: GitHub Actions token feeds Mise' \
    'token=actions-token args=install --locked' "$(<"$mise_log")"
  _assert_file_missing 'Mise merge: GitHub Actions token skips gh' "$mise_gh_log"

  : >"$mise_log"
  rm -f "$mise_gh_log"
  # shellcheck disable=SC2031 # PATH assignments below are command-scoped fixtures.
  interactive_output=$(HOME="$mise_home" PATH="$mise_bin:$PATH" \
    MISE_TEST_LOG="$mise_log" MISE_GH_LOG="$mise_gh_log" \
    _run_mise_merge 1 2>&1 || true)
  _assert_contains 'Mise merge: interactive tests require an explicit gh double' \
    'test gh' "$interactive_output"
  _assert_file_missing 'Mise merge: missing interactive double cannot reach gh' \
    "$mise_gh_log"

  : >"$mise_log"
  rm -f "$mise_gh_log"
  # shellcheck disable=SC2031 # PATH assignments below are command-scoped fixtures.
  interactive_output=$(DOT_TEST=0 HOME="$mise_home" PATH="$mise_bin:$PATH" \
    MISE_TEST_LOG="$mise_log" MISE_GH_LOG="$mise_gh_log" \
    _run_mise_merge 1 2>&1 || true)
  _assert_contains 'Mise merge: interactive non-account HOME is rejected' \
    "HOME is not the account home: $mise_home" "$interactive_output"
  _assert_file_missing 'Mise merge: non-account HOME cannot reach gh' "$mise_gh_log"

  : >"$mise_log"
  rm -f "$mise_gh_log"
  # shellcheck disable=SC2031 # PATH assignments below are command-scoped fixtures.
  HOME="$mise_home" PATH="$mise_bin:$PATH" MISE_TEST_LOG="$mise_log" \
    MISE_GH_LOG="$mise_gh_log" DOT_TEST_GH="$mise_bin/gh" \
    _run_mise_merge 1
  _assert_file_content 'Mise merge: explicit interactive gh double is invoked' \
    'auth token' "$mise_gh_log"
  _assert_contains 'Mise merge: interactive gh token feeds Mise' \
    'token=gh-token args=install --locked' "$(<"$mise_log")"

  : >"$mise_log"
  # shellcheck disable=SC2031 # PATH assignments below are command-scoped fixtures.
  if HOME="$mise_home" PATH="$mise_bin:$PATH" MISE_TEST_LOG="$mise_log" \
    MISE_FAIL_INSTALL=1 _run_mise_merge; then
    _fail 'Mise merge: failed install fails the hook'
  else
    _pass 'Mise merge: failed install fails the hook'
  fi
  _assert_not_contains 'Mise merge: failed install does not prune tool state' \
    'args=prune' "$(<"$mise_log")"

  unset -f _run_mise_merge _mise_interactive merge 2>/dev/null

  # ---------------------------------------------------------------------------
  # Tests: checkrun-nvim merge hook
  # ---------------------------------------------------------------------------

  echo ""
  echo "=== Checkrun Neovim metadata merge hook ==="

  local checkrun_nvim_hook checkrun_nvim_bin checkrun_nvim_state
  local checkrun_nvim_target checkrun_nvim_output checkrun_nvim_before
  # shellcheck disable=SC2031 # Earlier fixture assignments cannot escape their subshells.
  checkrun_nvim_hook="$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/checkrun-nvim.sh"
  checkrun_nvim_bin=$(_mock_bin)
  checkrun_nvim_state=$(_tmpdir)/state
  checkrun_nvim_target=$checkrun_nvim_state/dot/overlays/dev/checkrun-editor-metadata.json
  # The fixture prints CHECKRUN_NVIM_OUTPUT verbatim, or fails, and records
  # each invocation so tests can tell a skipped hook from a quiet one.
  cat >"$checkrun_nvim_bin/checkrun" <<'CHECKRUN'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CHECKRUN_NVIM_LOG"
[[ $* == "editor-metadata --json" ]] || exit 2
[[ -z ${CHECKRUN_NVIM_SLEEP:-} ]] || sleep "$CHECKRUN_NVIM_SLEEP"
if [[ ${CHECKRUN_NVIM_FAIL:-0} == 1 ]]; then
  printf 'Traceback (most recent call last):\n  frame\nValueError: broken policy\n\n' >&2
  exit 1
fi
printf '%s\n' "$CHECKRUN_NVIM_OUTPUT"
CHECKRUN
  chmod +x "$checkrun_nvim_bin/checkrun"
  export CHECKRUN_NVIM_LOG
  CHECKRUN_NVIM_LOG=$(_tmpdir)/checkrun.log

  _run_checkrun_nvim_merge() {
    local rc
    unset -f merge 2>/dev/null
    # shellcheck source=/dev/null
    . "$checkrun_nvim_hook"
    # shellcheck disable=SC2031 # PATH is a command-scoped fixture.
    PATH="$checkrun_nvim_bin:$PATH" XDG_STATE_HOME=$checkrun_nvim_state merge 2>&1
    rc=$?
    unset -f merge
    return "$rc"
  }

  # GNU and BSD stat spell the modification-time format differently.
  _checkrun_nvim_mtime() {
    stat -c %Y "$checkrun_nvim_target" 2>/dev/null || stat -f %m "$checkrun_nvim_target"
  }

  _checkrun_nvim_tmp_count() {
    local staged count=0
    for staged in "$checkrun_nvim_target".tmp.*; do
      [[ -e $staged ]] && count=$((count + 1))
    done
    printf '%s\n' "$count"
  }

  # Shapes follow `checkrun editor-metadata --json`: a JSON schema list and
  # YAML/TOML association maps.
  local valid_v1='{"version":1,"capabilities":{"version":2},"schemas":{"json":[],"yaml":{},"toml":{}}}'
  local valid_v2='{"version":1,"capabilities":{"version":2},"schemas":{"json":[{"fileMatch":["x.json"],"url":"file:///x"}],"yaml":{},"toml":{}}}'

  CHECKRUN_NVIM_OUTPUT=$valid_v1 _run_checkrun_nvim_merge >/dev/null
  _assert_file_content 'Checkrun Neovim hook publishes generated metadata' \
    "$valid_v1" "$checkrun_nvim_target"
  _assert_eq 'Checkrun Neovim hook publishes a readable file' '644' \
    "$(stat -c '%a' "$checkrun_nvim_target" 2>/dev/null || stat -f '%Lp' "$checkrun_nvim_target")"

  # Unchanged output must not rewrite the destination.
  touch -t 200101010000 "$checkrun_nvim_target"
  checkrun_nvim_before=$(_checkrun_nvim_mtime)
  # An empty reading would make the comparison below vacuous.
  if [[ $checkrun_nvim_before =~ ^[0-9]+$ ]]; then
    _pass 'Checkrun Neovim hook test reads the metadata timestamp'
  else
    _fail "Checkrun Neovim hook test reads the metadata timestamp (got '$checkrun_nvim_before')"
  fi
  checkrun_nvim_output=$(CHECKRUN_NVIM_OUTPUT=$valid_v1 _run_checkrun_nvim_merge)
  _assert_eq 'Checkrun Neovim hook leaves unchanged metadata untouched' \
    "$checkrun_nvim_before" "$(_checkrun_nvim_mtime)"
  _assert_eq 'Checkrun Neovim hook is quiet when nothing changed' '' "$checkrun_nvim_output"

  CHECKRUN_NVIM_OUTPUT=$valid_v2 _run_checkrun_nvim_merge >/dev/null
  _assert_file_content 'Checkrun Neovim hook replaces changed metadata' \
    "$valid_v2" "$checkrun_nvim_target"

  # Failed or invalid generation keeps the last good projection.
  checkrun_nvim_output=$(CHECKRUN_NVIM_FAIL=1 CHECKRUN_NVIM_OUTPUT=$valid_v1 _run_checkrun_nvim_merge)
  _assert_exit 'Checkrun Neovim hook does not fail dot update on a Checkrun error' 0 "$?"
  _assert_contains 'Checkrun Neovim hook reports a Checkrun error' \
    'keeping the previous Neovim metadata' "$checkrun_nvim_output"
  _assert_contains 'Checkrun Neovim hook names the last Checkrun error line' \
    'exit 1: ValueError: broken policy' "$checkrun_nvim_output"
  _assert_file_content 'Checkrun Neovim hook keeps metadata after a Checkrun error' \
    "$valid_v2" "$checkrun_nvim_target"
  local invalid
  for invalid in '' 'not json' \
    '{"version":2,"capabilities":{},"schemas":{"json":[],"yaml":{},"toml":{}}}' \
    '{"version":1,"capabilities":[],"schemas":{"json":[],"yaml":{},"toml":{}}}' \
    '{"version":1,"capabilities":{}}' \
    '{"version":1,"capabilities":{},"schemas":{"json":{},"yaml":{},"toml":{}}}'; do
    CHECKRUN_NVIM_OUTPUT=$invalid _run_checkrun_nvim_merge >/dev/null
    _assert_file_content "Checkrun Neovim hook rejects invalid metadata: ${invalid:-empty}" \
      "$valid_v2" "$checkrun_nvim_target"
  done
  _assert_eq 'Checkrun Neovim hook leaves no staging files behind' '0' "$(_checkrun_nvim_tmp_count)"
  checkrun_nvim_output=$(CHECKRUN_NVIM_OUTPUT='{"version":1}' _run_checkrun_nvim_merge)
  _assert_contains 'Checkrun Neovim hook reports invalid output distinctly' \
    'output failed validation' "$checkrun_nvim_output"

  # A wedged Checkrun is bounded, where a timeout command exists.
  if { command -v timeout || command -v gtimeout; } >/dev/null 2>&1 &&
    command -v sleep >/dev/null 2>&1; then
    checkrun_nvim_output=$(DOT_CHECKRUN_NVIM_TIMEOUT_SECONDS=1 CHECKRUN_NVIM_SLEEP=10 \
      CHECKRUN_NVIM_OUTPUT=$valid_v1 _run_checkrun_nvim_merge)
    _assert_contains 'Checkrun Neovim hook bounds a wedged Checkrun' \
      'checkrun editor-metadata failed (exit 124' "$checkrun_nvim_output"
    _assert_file_content 'Checkrun Neovim hook keeps metadata after a timeout' \
      "$valid_v2" "$checkrun_nvim_target"
  fi

  # Staging files an interrupted run left behind are swept on the next run.
  printf 'partial' >"$checkrun_nvim_target.tmp.AbC123"
  CHECKRUN_NVIM_OUTPUT=$valid_v2 _run_checkrun_nvim_merge >/dev/null
  _assert_file_missing 'Checkrun Neovim hook sweeps interrupted staging files' \
    "$checkrun_nvim_target.tmp.AbC123"

  # Only a regular file is replaced: a directory or symlink at the destination
  # is refused with a warning instead of being written into or replaced.
  local checkrun_nvim_link_target
  rm -f -- "$checkrun_nvim_target"
  mkdir "$checkrun_nvim_target"
  checkrun_nvim_output=$(CHECKRUN_NVIM_OUTPUT=$valid_v1 _run_checkrun_nvim_merge)
  _assert_contains 'Checkrun Neovim hook refuses a directory destination' \
    'cannot publish Checkrun Neovim metadata' "$checkrun_nvim_output"
  local checkrun_nvim_entries=("$checkrun_nvim_target"/* "$checkrun_nvim_target"/.[!.]*)
  local checkrun_nvim_entry checkrun_nvim_found=''
  for checkrun_nvim_entry in "${checkrun_nvim_entries[@]}"; do
    [[ -e $checkrun_nvim_entry ]] && checkrun_nvim_found+=" ${checkrun_nvim_entry##*/}"
  done
  _assert_eq 'Checkrun Neovim hook writes nothing into a directory destination' '' \
    "$checkrun_nvim_found"
  rmdir "$checkrun_nvim_target"
  checkrun_nvim_link_target=$(_tmpdir)/elsewhere.json
  printf 'theirs\n' >"$checkrun_nvim_link_target"
  ln -s "$checkrun_nvim_link_target" "$checkrun_nvim_target"
  checkrun_nvim_output=$(CHECKRUN_NVIM_OUTPUT=$valid_v1 _run_checkrun_nvim_merge)
  _assert_contains 'Checkrun Neovim hook refuses a symlink destination' \
    'cannot publish Checkrun Neovim metadata' "$checkrun_nvim_output"
  if [[ -L $checkrun_nvim_target ]]; then
    _pass 'Checkrun Neovim hook keeps a symlink destination'
  else
    _fail 'Checkrun Neovim hook keeps a symlink destination'
  fi
  _assert_file_content 'Checkrun Neovim hook leaves a symlink target alone' \
    'theirs' "$checkrun_nvim_link_target"
  rm -f -- "$checkrun_nvim_target"
  CHECKRUN_NVIM_OUTPUT=$valid_v2 _run_checkrun_nvim_merge >/dev/null
  _assert_eq 'Checkrun Neovim hook leaves no staging files after refusals' '0' \
    "$(_checkrun_nvim_tmp_count)"

  # An unwritable state directory warns without failing or touching anything.
  chmod 0555 "${checkrun_nvim_target%/*}"
  checkrun_nvim_output=$(CHECKRUN_NVIM_OUTPUT=$valid_v1 _run_checkrun_nvim_merge)
  _assert_exit 'Checkrun Neovim hook survives an unwritable state directory' 0 "$?"
  chmod 0755 "${checkrun_nvim_target%/*}"
  if [[ $(id -u) != 0 ]]; then
    _assert_contains 'Checkrun Neovim hook reports an unwritable state directory' \
      'cannot stage Checkrun Neovim metadata' "$checkrun_nvim_output"
    _assert_file_content 'Checkrun Neovim hook keeps metadata it cannot replace' \
      "$valid_v2" "$checkrun_nvim_target"
  fi

  unset -f _run_checkrun_nvim_merge _checkrun_nvim_tmp_count _checkrun_nvim_mtime \
    merge 2>/dev/null
  _test_summary
}
