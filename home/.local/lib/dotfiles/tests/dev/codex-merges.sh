# shellcheck shell=bash
# Codex config merge-hook behavior, split from merges.sh because it is the
# longest remaining block: as a separate suite `dot test` runs it in parallel
# with the rest of the development merge hooks.

# shellcheck source=merges-setup.sh
. "${BASH_SOURCE[0]%/*}/merges-setup.sh"

dot_dev_codex_merges_test() {
  _dev_merges_setup || return

  # ---------------------------------------------------------------------------
  # Tests: codex merge hook
  # ---------------------------------------------------------------------------

  echo ""
  echo "=== Codex config merge hook ==="

  if _merge_hook_mikefarah_yq >/dev/null 2>&1; then
    if [[ -n ${DOT_TEST_YQ_MERGE_BLOCK_MARKER:-} ]]; then
      printf 'executed\n' >"$DOT_TEST_YQ_MERGE_BLOCK_MARKER"
    fi

    CODEX_DIR="$TEST_HOME/.codex"
    CODEX_CONFIG="$CODEX_DIR/config.toml"
    CODEX_AGENTGUARD_ASSETS="$TEST_HOME/agentguard-codex-assets"
    rm -rf "$CODEX_DIR"
    mkdir -p "$CODEX_DIR" \
      "$CODEX_AGENTGUARD_ASSETS/_shared" \
      "$CODEX_AGENTGUARD_ASSETS/codex" \
      "$TEST_HOME/.config/dot/merge-hooks.d/codex/config.d/50-environment.replace" \
      "$TEST_HOME/.config/dot/merge-hooks.d/codex/profiles/layered.d/50-environment.replace" \
      "$TEST_HOME/.config/dot/merge-hooks.d/codex/profiles/experimental.d"

    _CODEX_HOOK="$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/codex.sh"
    _CODEX_BIN=$(_mock_bin)
    _CODEX_VERSION_PROBE="$TEST_HOME/.codex-version-probe"
    export DOT_TEST_CODEX_VERSION_PROBE="$_CODEX_VERSION_PROBE"
    cat >"$_CODEX_BIN/codex" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "--version" ]]; then
  if [[ -n "${DOT_TEST_CODEX_VERSION_PROBE:-}" ]]; then
    printf 'version-probed\n' >>"$DOT_TEST_CODEX_VERSION_PROBE"
  fi
  printf 'codex version should not be queried\n' >&2
  exit 0
fi
exit 2
MOCK
    chmod +x "$_CODEX_BIN/codex"

    _run_codex_merge() (
      unset -f merge _merge_codex_config _trust_codex_dotfile_hooks 2>/dev/null
      # shellcheck source=/dev/null
      . "$_CODEX_HOOK"
      # shellcheck disable=SC2329 # Invoked by Codex source discovery.
      dot_agentguard_integration_file() {
        if [[ "$1" == "codex" && "$2" == "hooks.toml" ]]; then
          printf '%s/codex/hooks.toml\n' "$CODEX_AGENTGUARD_ASSETS"
        elif [[ "$1" == "_shared" && "$2" == "reconcile-hooks.jq" ]]; then
          printf '%s/_shared/reconcile-hooks.jq\n' "$CODEX_AGENTGUARD_ASSETS"
        else
          return 1
        fi
      }
      if [[ -n ${CODEX_MERGED_LOG:-} ]]; then
        eval "_real$(declare -f _codex_converge)"
        # shellcheck disable=SC2329 # Replaces the function of the hook.
        _codex_converge() {
          printf '%s ' "${1##*/}" >>"$CODEX_MERGED_LOG"
          ${CODEX_MERGE_MEANWHILE:-:}
          _real_codex_converge "$@"
        }
      fi
      PATH="$_CODEX_BIN:$PATH" merge
    )

    _codex_config_identity() {
      stat -c '%i:%Y' "$CODEX_CONFIG" 2>/dev/null || stat -f '%i:%m' "$CODEX_CONFIG"
    }

    # A neutral provider fixture proves the dependency layer participates in
    # merge, cache, and trust handling without copying AgentGuard's real Codex
    # compatibility map into this consumer suite.
    cat >"$CODEX_AGENTGUARD_ASSETS/_shared/reconcile-hooks.jq" <<'JQ'
# Neutral provider contract fixture. Replace incoming provider event arrays,
# retire one provider event, and preserve consumer-owned hook metadata/state.
($d[0] // {}) as $live |
$s[0] as $provider |
($live * ($provider | del(.hooks))) |
.hooks = (($live.hooks // {}) + ($provider.hooks // {})) |
del(.hooks.ProviderRetired)
JQ
    cat >"$CODEX_AGENTGUARD_ASSETS/codex/hooks.toml" <<'TOML'
[features]
hooks = true

[[hooks.PreToolUse]]
matcher = "ProviderShell"
[[hooks.PreToolUse.hooks]]
type = "command"
command = "provider-pre-shell"
timeout = 120

[[hooks.PreToolUse]]
matcher = "ProviderEdit"
[[hooks.PreToolUse.hooks]]
type = "command"
command = "provider-pre-edit"
timeout = 10

[[hooks.PostToolUse]]
matcher = "ProviderEdit"
[[hooks.PostToolUse.hooks]]
type = "command"
command = "provider-post-edit"
timeout = 60

# Events whose trust identity differs from the tool events: subagent events
# carry their matcher, Interrupt never does, and SessionEnd/Interrupt use a
# 1 s default timeout capped at 3 s instead of the 600 s default.
[[hooks.SubagentStart]]
matcher = "ProviderAgent"
[[hooks.SubagentStart.hooks]]
type = "command"
command = "provider-subagent-start"
timeout = 10

[[hooks.SubagentStop]]
[[hooks.SubagentStop.hooks]]
type = "command"
command = "provider-subagent-stop"
timeout = 10

[[hooks.Interrupt]]
[[hooks.Interrupt.hooks]]
type = "command"
command = "provider-interrupt"
timeout = 2

[[hooks.SessionEnd]]
[[hooks.SessionEnd.hooks]]
type = "command"
command = "provider-session-end"
TOML

    cat >"$TEST_HOME/.config/dot/merge-hooks.d/codex/config.d/10-settings.toml" <<'TOML'
model = "common-model"
project_doc_fallback_filenames = ["AGENTS.md", "CLAUDE.md"]

[projects."/home/testuser"]
trust_level = "trusted"

[tui]
status_line = ["model-with-reasoning"]
TOML

    cat >"$TEST_HOME/.config/dot/merge-hooks.d/codex/config.d/50-environment.replace/80-work.toml" <<'TOML'
[projects."/work/project"]
trust_level = "trusted"

[mcp_servers.example]
command = "true"

[mcp_servers.example.tools.lookup]
approval_mode = "approve"
TOML

    # Pre-existing config.toml carries a legacy [profiles.default] table (CLI state
    # from before the overlay migration); the merge must strip it from config.toml.
    cat >"$CODEX_CONFIG" <<'TOML'
[profiles.default]
model = "local-default"

[notice.model_migrations]
"gpt-5.3-codex" = "gpt-5.4"

[tui.model_availability_nux]
"gpt-5.5" = 2

[mcp_servers.pr_watch]
enabled = false

[[hooks.PreToolUse]]
matcher = "RetiredProviderShell"
[[hooks.PreToolUse.hooks]]
type = "command"
command = "provider-pre-shell-v1"

[[hooks.ProviderRetired]]
[[hooks.ProviderRetired.hooks]]
type = "command"
command = "provider-retired"
TOML

    _CODEX_ALIAS_PARENT=$(_tmpdir)
    ln -s "$TEST_HOME" "$_CODEX_ALIAS_PARENT/home-link"
    cat >>"$CODEX_CONFIG" <<TOML

[hooks.state."$_CODEX_ALIAS_PARENT/home-link/.codex/config.toml:pre_tool_use:0:0"]
enabled = false
trusted_hash = "sha256:old"
TOML

    # Named profiles render as standalone ~/.codex/<name>.config.toml overlays.
    # Layer a common + work profile fragment and seed the overlay with local CLI
    # state to verify merge order and state preservation below.
    cat >"$TEST_HOME/.config/dot/merge-hooks.d/codex/profiles/layered.d/10-settings.toml" <<'TOML'
approval_policy = "never"
model_reasoning_effort = "high"

[features]
web_search_request = true
TOML

    cat >"$TEST_HOME/.config/dot/merge-hooks.d/codex/profiles/layered.d/50-environment.replace/80-work.toml" <<'TOML'
model_reasoning_effort = "low"
sandbox_mode = "danger-full-access"
TOML

    cat >"$CODEX_DIR/layered.config.toml" <<'TOML'
model = "local-allow"
approval_policy = "on-request"
TOML

    # These profiles were previously dot-managed. Removing their source families
    # must also retire generated outputs instead of leaving stale policy behind.
    printf 'sandbox_mode = "danger-full-access"\n' >"$CODEX_DIR/allow_all.config.toml"
    printf 'sandbox_mode = "workspace-write"\n' >"$CODEX_DIR/no_prompt.config.toml"

    cat >"$TEST_HOME/.config/dot/merge-hooks.d/codex/profiles/experimental.d/10-settings.toml" <<'TOML'
model = "experimental-model"
model_reasoning_effort = "high"
TOML

    _run_codex_merge 2>/dev/null
    _assert_file_exists "codex hook: config created" "$CODEX_CONFIG"
    codex_receipt_root=$TEST_HOME/.local/state/dot/overlays/dev/merge-receipts-v1
    codex_receipt_key=$(printf '%s\n%s\n' codex "$CODEX_CONFIG" | git hash-object --stdin)
    _assert_file_exists "codex hook: records reversible main config ownership" \
      "$codex_receipt_root/$codex_receipt_key.json"
    layered_receipt_key=$(printf '%s\n%s\n' codex \
      "$CODEX_DIR/layered.config.toml" | git hash-object --stdin)
    _assert_file_exists "codex hook: records reversible named-profile ownership" \
      "$codex_receipt_root/$layered_receipt_key.json"
    _assert_file_missing "codex hook: merge does not probe installed Codex version" "$_CODEX_VERSION_PROBE"
    codex_content=$(cat "$CODEX_CONFIG")
    _assert_contains "codex hook: emits hook array tables" "[[hooks.PreToolUse]]" "$codex_content"

    if python3 - "$CODEX_CONFIG" "$REAL_HOME/.local/lib/dotfiles/merge-hooks.d/lib/codex/refresh-trust.py" <<'PY'
import importlib.util
import pathlib
import sys
import tomllib

# Hash with the refresh helper itself so this suite never carries a second
# copy of Codex's event tables; the installed-Codex check below is the
# independent oracle for the hash rules.
spec = importlib.util.spec_from_file_location("refresh_trust", sys.argv[2])
refresh_trust = importlib.util.module_from_spec(spec)
spec.loader.exec_module(refresh_trust)


def current_hash(event_name, group, hook):
    matcher = group.get("matcher") if event_name in refresh_trust.MATCHER_EVENTS else None
    return refresh_trust.command_hook_hash(event_name, matcher, hook)


with open(sys.argv[1], "rb") as f:
    data = tomllib.load(f)
assert data["model"] == "common-model"
assert data["features"]["hooks"] is True
assert "profiles" not in data, "legacy [profiles.*] tables must be stripped from config.toml"
assert "profile" not in data, "legacy top-level profile selector must be stripped"
assert data["projects"]["/home/testuser"]["trust_level"] == "trusted"
assert data["projects"]["/work/project"]["trust_level"] == "trusted"
assert data["mcp_servers"]["example"]["tools"]["lookup"]["approval_mode"] == "approve"
pr_watch = data["mcp_servers"]["pr_watch"]
assert pr_watch["command"] == "git-pr-watch"
assert pr_watch["args"] == ["--mcp"]
assert pr_watch["enabled"] is False, "the merge must preserve local opt-out"
assert pr_watch["required"] is False
assert pr_watch["tool_timeout_sec"] == 21900
assert data["notice"]["model_migrations"]["gpt-5.3-codex"] == "gpt-5.4"
assert data["tui"]["model_availability_nux"]["gpt-5.5"] == 2
assert data["hooks"]["PreToolUse"][0]["matcher"] == "ProviderShell"
assert data["hooks"]["PreToolUse"][0]["hooks"][0]["command"] == "provider-pre-shell"
assert data["hooks"]["PreToolUse"][1]["matcher"] == "ProviderEdit"
assert data["hooks"]["PreToolUse"][1]["hooks"][0]["command"] == "provider-pre-edit"
assert data["hooks"]["PostToolUse"][0]["matcher"] == "ProviderEdit"
assert data["hooks"]["PostToolUse"][0]["hooks"][0]["command"] == "provider-post-edit"
assert "ProviderRetired" not in data["hooks"]
assert "provider-pre-shell-v1" not in str(data["hooks"])
state = data["hooks"]["state"]
config_path = pathlib.Path(sys.argv[1]).resolve()
shell_key = f"{config_path}:pre_tool_use:0:0"
edit_key = f"{config_path}:pre_tool_use:1:0"
post_edit_key = f"{config_path}:post_tool_use:0:0"
assert state[shell_key]["enabled"] is False
assert state[shell_key]["trusted_hash"] == current_hash(
    "PreToolUse",
    data["hooks"]["PreToolUse"][0],
    data["hooks"]["PreToolUse"][0]["hooks"][0],
)
assert state[edit_key]["trusted_hash"] == current_hash(
    "PreToolUse",
    data["hooks"]["PreToolUse"][1],
    data["hooks"]["PreToolUse"][1]["hooks"][0],
)
assert state[post_edit_key]["trusted_hash"] == current_hash(
    "PostToolUse",
    data["hooks"]["PostToolUse"][0],
    data["hooks"]["PostToolUse"][0]["hooks"][0],
)
# Every event Codex accepts gets a trust entry; a missing label would leave
# that handler untrusted, and Codex skips untrusted handlers silently.
for event_name, label in (
    ("SubagentStart", "subagent_start"),
    ("SubagentStop", "subagent_stop"),
    ("Interrupt", "interrupt"),
    ("SessionEnd", "session_end"),
):
    key = f"{config_path}:{label}:0:0"
    assert key in state, key
    assert state[key]["trusted_hash"] == current_hash(
        event_name, data["hooks"][event_name][0], data["hooks"][event_name][0]["hooks"][0]
    ), key

# Codex hashes normalized identities: SessionEnd and Interrupt default to 1 s
# and clamp to 3 s, other events default to 600 s; Interrupt, Stop, and
# UserPromptSubmit ignore matchers while subagent and SessionEnd events keep them.
h = refresh_trust.command_hook_hash
cmd = {"type": "command", "command": "x"}
assert h("SessionEnd", None, {**cmd, "timeout": 10}) == h("SessionEnd", None, {**cmd, "timeout": 3})
assert h("Interrupt", None, cmd) == h("Interrupt", None, {**cmd, "timeout": 1})
assert h("SubagentStop", None, cmd) == h("SubagentStop", None, {**cmd, "timeout": 600})
assert h("SessionEnd", None, {**cmd, "timeout": 10}) != h("SubagentStop", None, {**cmd, "timeout": 10})
assert "Interrupt" not in refresh_trust.MATCHER_EVENTS
assert {"SessionEnd", "SubagentStart", "SubagentStop"} <= refresh_trust.MATCHER_EVENTS

# Pinned hashes reported by Codex 0.159.3 (hooks/list currentHash), so the
# default run, which cannot launch Codex, still checks the hash rules
# against Codex rather than against this helper. Hashes do not include the
# config path.
codex_vectors = [
    ("SessionEnd", {"matcher": "clear"},
     {"type": "command", "command": "se-async", "async": True, "timeout": 10},
     "477abbfb64df4ddb7121a7654d3615ccd255fb1b4da9067d494e28dcad34ff21"),
    ("Interrupt", {"matcher": "ignored"},
     {"type": "command", "command": "int", "timeout": 0},
     "d0a548ce24020215b3b64edbc8a01e422f98ba783bac3538a4870d9cf3b4bf4c"),
    ("PostToolUse", {},
     # "echo café" (split so the spellchecker does not read it as a word).
     {"type": "command", "command": "echo ca" "f\u00e9", "statusMessage": "L\u00e4uft\u2026"},
     "2dedaf96decd4c76d7cb4d77f1f7189ea494fce2080bfa2bc9b1592e189c57d2"),
    ("SubagentStart", {"matcher": "A"},
     {"type": "command", "command": "sa-limit", "additionalContextLimit": 100},
     "15c12a1a24407358dc3f49ce2443139281a7ca2d085243313c9d0badf7413b2a"),
    ("PreToolUse", {"matcher": "Bash"},
     {"type": "command", "command": "pre-limit", "additionalContextLimit": 100},
     "0b33bceafd9ea93a2ad640d86b795dd1eb3ed660a15e014b5e364f52274730e8"),
    ("Stop", {},
     {"type": "command", "command": "stop-limit-ignored", "additionalContextLimit": 100},
     "4ea0c01796b6f852a3578ff5a9e18fae46aa30d4c0380a6e17572a73f398cda0"),
    ("UserPromptSubmit", {},
     {"type": "command", "command": "ups-default-limit", "additionalContextLimit": 2500},
     "07957cf6d990ee6af80d643e0ba997fa26b4633c4852bf5ea5337c4c5f8c06e2"),
]
for event_name, group, hook, expected in codex_vectors:
    actual = current_hash(event_name, group, hook)
    assert actual == "sha256:" + expected, (event_name, hook, actual)
PY
    then
      _pass "codex hook: merges common/work, preserves local state, and trusts managed hooks"
    else
      _fail "codex hook: merges common/work, preserves local state, and trusts managed hooks"
    fi

    # Codex skips a hook whose trust hash does not match, without a word. A
    # session that starts during an update must therefore see the old commands
    # with the old hashes or the new ones with the new hashes, nothing between.
    codex_live_log="$TEST_HOME/codex-live.log"
    codex_provider="$CODEX_AGENTGUARD_ASSETS/codex/hooks.toml"
    cp "$codex_provider" "$TEST_HOME/codex-provider.toml"
    cp "$CODEX_CONFIG" "$TEST_HOME/codex-before-change.toml"
    codex_live_before=$(cksum <"$CODEX_CONFIG")
    sed 's/provider-pre-shell/provider-pre-shell-next/' \
      "$TEST_HOME/codex-provider.toml" >"$codex_provider"
    codex_live_bin=$(_live_config_probe_bin "$CODEX_CONFIG" "$codex_live_log")
    PATH="$codex_live_bin:$PATH" _run_codex_merge >/dev/null 2>&1
    _assert_contains "codex hook: the probed update installs the new command" \
      "provider-pre-shell-next" "$(cat "$CODEX_CONFIG")"
    _assert_live_config_two_states \
      "codex hook: an update never shows a partial or untrusted config" \
      "$codex_live_log" "$codex_live_before" "$CODEX_CONFIG"

    # When the hashes cannot be refreshed, the old trusted hooks stay.
    codex_live_before=$(cksum <"$CODEX_CONFIG")
    cp "$TEST_HOME/codex-provider.toml" "$codex_provider"
    printf 'raise SystemExit(1)\n' >"$TEST_HOME/broken-trust.py"
    DOT_CODEX_TRUST_HELPER="$TEST_HOME/broken-trust.py" \
      _run_codex_merge >/dev/null 2>&1
    codex_untrusted_status=$?
    _assert_eq "codex hook: a failed trust refresh keeps the trusted hooks" \
      "1|$codex_live_before" \
      "$codex_untrusted_status|$(cksum <"$CODEX_CONFIG")"
    _run_codex_merge >/dev/null 2>&1
    _assert_eq "codex hook: the next update converges again" \
      "$(cat "$TEST_HOME/codex-before-change.toml")" "$(cat "$CODEX_CONFIG")"

    # An update with nothing to change must not rewrite the live file: that is
    # another moment to lose a setting Codex is saving.
    codex_identity=$(_codex_config_identity)
    _run_codex_merge >/dev/null 2>&1
    _assert_eq "codex hook: an unchanged config is not rewritten" \
      "$codex_identity" "$(_codex_config_identity)"

    # An emptied file is rebuilt, and the user's own settings come back.
    codex_whole_main=$(cat "$CODEX_CONFIG")
    codex_whole_profile=$(cat "$CODEX_DIR/layered.config.toml")
    : >"$CODEX_CONFIG"
    : >"$CODEX_DIR/layered.config.toml"
    _run_codex_merge >/dev/null 2>&1
    codex_empty_status=$?
    _assert_exit "codex hook: empty config files do not fail the update" \
      0 "$codex_empty_status"
    _assert_eq "codex hook: an emptied main config is rebuilt whole" \
      "$codex_whole_main" "$(cat "$CODEX_CONFIG")"
    _assert_eq "codex hook: an emptied profile is rebuilt whole" \
      "$codex_whole_profile" "$(cat "$CODEX_DIR/layered.config.toml")"

    # This profile did not exist before the first update. A setting added to it
    # later stays, and removing it again leaves a profile that still updates.
    codex_later="$CODEX_DIR/experimental.config.toml"
    codex_later_before=$(cat "$codex_later")
    printf 'added_later = "mine"\n%s\n' "$codex_later_before" >"$codex_later"
    _run_codex_merge >/dev/null 2>&1
    _run_codex_merge >/dev/null 2>&1
    _assert_contains "codex hook: a setting added to a generated profile is kept" \
      'added_later = "mine"' "$(cat "$codex_later")"
    printf '%s\n' "$codex_later_before" >"$codex_later"
    _run_codex_merge >/dev/null 2>&1
    codex_later_status=$?
    _assert_eq "codex hook: a profile without own settings still updates" \
      "0|$codex_later_before" "$codex_later_status|$(cat "$codex_later")"

    # Codex can write back an older config right after the update. The cache
    # must not vouch for it, or the new hooks would never arrive.
    sed 's/provider-pre-shell/provider-pre-shell-next/' \
      "$TEST_HOME/codex-provider.toml" >"$codex_provider"
    codex_revert_bin=$(_mock_bin)
    codex_cksum=$(type -P cksum)
    cat >"$codex_revert_bin/cksum" <<REVERT
#!/bin/sh
if grep -q provider-pre-shell-next "$CODEX_CONFIG" && [ ! -e "$TEST_HOME/codex-reverted" ]; then
  : >"$TEST_HOME/codex-reverted"
  cat "$TEST_HOME/codex-before-change.toml" >"$CODEX_CONFIG"
fi
exec "$codex_cksum" "\$@"
REVERT
    chmod +x "$codex_revert_bin/cksum"
    PATH="$codex_revert_bin:$PATH" _run_codex_merge >/dev/null 2>&1
    _run_codex_merge >/dev/null 2>&1
    _assert_eq "codex hook: the cache never certifies a config written by Codex" \
      "reverted|1" \
      "$([[ -e $TEST_HOME/codex-reverted ]] && echo reverted)|$(grep -c 'command = "provider-pre-shell-next"' "$CODEX_CONFIG")"
    cp "$TEST_HOME/codex-provider.toml" "$codex_provider"
    _run_codex_merge >/dev/null 2>&1

    mv \
      "$CODEX_AGENTGUARD_ASSETS/codex/hooks.toml" \
      "$CODEX_AGENTGUARD_ASSETS/codex/hooks.toml.unavailable"
    # Recreate the former generated outputs after a successful merge. Even a
    # provider failure must still perform the independent retirement cleanup.
    printf 'sandbox_mode = "danger-full-access"\n' >"$CODEX_DIR/allow_all.config.toml"
    printf 'sandbox_mode = "workspace-write"\n' >"$CODEX_DIR/no_prompt.config.toml"
    codex_before_missing=$(cat "$CODEX_CONFIG")
    codex_missing_output=$(_run_codex_merge 2>&1)
    codex_missing_status=$?
    _assert_exit "codex consumer: missing provider asset is a failed refresh" \
      1 "$codex_missing_status"
    _assert_contains "codex consumer: missing provider asset reports the failed refresh" \
      "AgentGuard codex integration unavailable" "$codex_missing_output"
    _assert_eq "codex consumer: missing provider asset preserves the whole live config" \
      "$codex_before_missing" "$(cat "$CODEX_CONFIG")"
    _assert_eq "codex consumer: missing provider asset preserves live hook tables" \
      "provider-pre-shell" \
      "$(
        python3 - "$CODEX_CONFIG" <<'PY'
import sys
import tomllib

with open(sys.argv[1], "rb") as f:
    print(tomllib.load(f)["hooks"]["PreToolUse"][0]["hooks"][0]["command"])
PY
      )"
    mv \
      "$CODEX_AGENTGUARD_ASSETS/codex/hooks.toml.unavailable" \
      "$CODEX_AGENTGUARD_ASSETS/codex/hooks.toml"

    _assert_file_missing "codex hook: retires generated allow_all profile" \
      "$CODEX_DIR/allow_all.config.toml"
    _assert_file_missing "codex hook: retires generated no_prompt profile" \
      "$CODEX_DIR/no_prompt.config.toml"

    # Profile overlays: common + work fragments merge into the per-profile file,
    # later layers win, source layers override pre-existing local keys, and local
    # CLI-owned keys without a source counterpart survive.
    if python3 - "$CODEX_DIR/layered.config.toml" <<'PY'
import sys
import tomllib

with open(sys.argv[1], "rb") as f:
    data = tomllib.load(f)
assert data["model_reasoning_effort"] == "low", data       # work overrides common
assert data["sandbox_mode"] == "danger-full-access", data  # work-only key lands
assert data["approval_policy"] == "never", data            # source beats local state
assert data["model"] == "local-allow", data                # local-only key preserved
assert data["features"]["web_search_request"] is True, data  # nested profile tables survive
PY
    then
      _pass "codex hook: renders profile overlays, layering work over common and preserving local state"
    else
      _fail "codex hook: renders profile overlays, layering work over common and preserving local state"
    fi

    if python3 - "$CODEX_DIR/experimental.config.toml" <<'PY'
import sys
import tomllib

with open(sys.argv[1], "rb") as f:
    data = tomllib.load(f)
assert data["model"] == "experimental-model", data
assert data["model_reasoning_effort"] == "high", data
PY
    then
      _pass "codex hook: renders dynamically discovered profile families"
    else
      _fail "codex hook: renders dynamically discovered profile families"
    fi

    _run_codex_merge 2>/dev/null
    if python3 - "$CODEX_CONFIG" <<'PY'
import sys
import tomllib

with open(sys.argv[1], "rb") as f:
    data = tomllib.load(f)
assert "profiles" not in data, "new Codex config should not keep legacy inline profiles"
PY
    then
      _pass "codex hook: keeps config.toml free of legacy inline profiles"
    else
      _fail "codex hook: keeps config.toml free of legacy inline profiles"
    fi
    _assert_file_missing "codex hook: repeat merge does not probe installed Codex version" "$_CODEX_VERSION_PROBE"

    # _codex_github_server URL VARIABLE: what a merge leaves of that server, and
    # whether every other setting survives.
    _codex_github_server() {
      python3 - "$CODEX_CONFIG" "$1" "$2" <<'PY'
import sys
import tomllib

path, url, variable = sys.argv[1:]
with open(path, "rb") as f:
    data = tomllib.load(f)
assert "github" not in data["mcp_servers"], "the fixture has a server of its own"
with open(path, "a") as f:
    f.write(f'\n[mcp_servers.github]\nurl = "{url}"\nbearer_token_env_var = "{variable}"\n')
PY
      cp "$CODEX_CONFIG" "$CODEX_DIR/before.toml"
      _run_codex_merge >/dev/null 2>&1
      python3 - "$CODEX_DIR/before.toml" "$CODEX_CONFIG" <<'PY'
import sys
import tomllib

before, after = (tomllib.load(open(p, "rb")) for p in sys.argv[1:])
server = after["mcp_servers"].pop("github", None)
before["mcp_servers"].pop("github")
print("kept" if server else "removed", "others same" if before == after else "others changed")
PY
      rm -f "$CODEX_DIR/before.toml"
    }
    codex_config_without_server=$(cat "$CODEX_CONFIG")
    _assert_eq "codex hook: removes the retired GitHub server and nothing else" \
      "removed others same" \
      "$(_codex_github_server https://api.githubcopilot.com/mcp/ CODEX_GITHUB_PERSONAL_ACCESS_TOKEN)"
    _assert_eq "codex hook: keeps a GitHub server at another address" \
      "kept others same" \
      "$(_codex_github_server https://github.example.com/mcp/ CODEX_GITHUB_PERSONAL_ACCESS_TOKEN)"
    # An update that finds nothing to remove must not replace the live file:
    # Codex may be saving it.
    codex_file_id=$(python3 -c 'import os, sys; print(os.stat(sys.argv[1]).st_ino)' "$CODEX_CONFIG")
    _run_codex_merge >/dev/null 2>&1
    _assert_eq "codex hook: a server that stays does not cause rewrites" "$codex_file_id" \
      "$(python3 -c 'import os, sys; print(os.stat(sys.argv[1]).st_ino)' "$CODEX_CONFIG")"
    printf '%s\n' "$codex_config_without_server" >"$CODEX_CONFIG"
    _assert_eq "codex hook: keeps a GitHub server with a token of the user's" \
      "kept others same" \
      "$(_codex_github_server https://api.githubcopilot.com/mcp/ MY_TOKEN)"
    printf '%s\n' "$codex_config_without_server" >"$CODEX_CONFIG"
    _run_codex_merge 2>/dev/null

    codex_content_before_cache_probe=$(cat "$CODEX_CONFIG")
    saved_path=$PATH
    codex_cache_output=""
    codex_cache_status=0
    codex_cache_output=$(_run_codex_merge 2>&1) || codex_cache_status=$?
    PATH=$saved_path
    _assert_exit "codex hook: warm cache succeeds without merge dependencies" \
      0 "$codex_cache_status"
    _assert_not_contains "codex hook: warm cache emits no missing-dependency warning" \
      "mikefarah/yq not found" "$codex_cache_output"
    _assert_eq "codex hook: warm cache skips yq when inputs are unchanged" \
      "$codex_content_before_cache_probe" "$(cat "$CODEX_CONFIG")"

    # New merge code must reach a machine by itself. Each copy differs from the
    # real file only in a comment, so the merge it causes writes the same config
    # and shows only in its log line.
    codex_code_dir="$TEST_HOME/codex-code"
    mkdir -p "$codex_code_dir/lib/codex"
    cp "$_CODEX_HOOK" "$codex_code_dir/"
    cp "${_CODEX_HOOK%/*}"/lib/{agentguard.sh,profile-state.sh,profile-state.py} \
      "$codex_code_dir/lib/"
    cp "${_CODEX_HOOK%/*}"/lib/codex/{api.sh,refresh-trust.py,toml-render.py} \
      "$codex_code_dir/lib/codex/"
    _codex_copy_merge_state() {
      local log
      log=$(_CODEX_HOOK="$codex_code_dir/codex.sh" \
        _DEV_PROFILE_STATE_ENGINE="$codex_code_dir/lib/profile-state.py" \
        _run_codex_merge 2>&1) || log=failed
      case $'\n'"$log"$'\n' in
        *$'\n  Codex\n'*) printf 'merged\n' ;;
        $'\n\n') printf 'cached\n' ;;
        *) printf '%s\n' "$log" ;;
      esac
    }
    _codex_copy_merge_state >/dev/null
    for codex_code_file in codex.sh lib/agentguard.sh lib/profile-state.sh \
      lib/profile-state.py lib/codex/{api.sh,refresh-trust.py,toml-render.py}; do
      printf '\n# changed\n' >>"$codex_code_dir/$codex_code_file"
      _assert_eq "codex hook: a changed $codex_code_file causes one merge" \
        'merged|cached' "$(_codex_copy_merge_state)|$(_codex_copy_merge_state)"
    done
    _run_codex_merge >/dev/null 2>&1

    # Each config is merged only when it, one of its layers, or the merge code
    # changed: Codex saves its main config often, and that says nothing about
    # the profiles. _codex_merged runs an update and prints what it merged.
    codex_layers="$TEST_HOME/.config/dot/merge-hooks.d/codex"
    codex_cache="$CODEX_DIR/.dotfiles-config-merge-cache-v1"
    codex_profiles=$(cd "$codex_layers/profiles" && LC_ALL=C && printf '%s\n' *.d |
      sed 's/\.d$/.config.toml/' | tr '\n' ' ')
    _codex_merged() {
      : >"$TEST_HOME/codex-merged.log"
      CODEX_MERGED_LOG="$TEST_HOME/codex-merged.log" _run_codex_merge >/dev/null 2>&1 ||
        printf 'failed '
      cat "$TEST_HOME/codex-merged.log"
    }
    # _codex_assert_merges NAME EXPECTED: EXPECTED now, and nothing after it.
    _codex_assert_merges() {
      _assert_eq "codex hook: $1" "$2|" "$(_codex_merged)|$(_codex_merged)"
    }
    codex_main_before=$(cat "$CODEX_CONFIG")
    codex_layered_before=$(cat "$CODEX_DIR/layered.config.toml")
    codex_experimental_before=$(cat "$CODEX_DIR/experimental.config.toml")

    printf 'saved_by_codex = 1\n%s\n' "$codex_main_before" >"$CODEX_CONFIG"
    _codex_assert_merges 'a setting that Codex saves merges the main config only' 'config.toml '
    _assert_contains 'codex hook: the saved setting stays' 'saved_by_codex = 1' "$(cat "$CODEX_CONFIG")"
    printf '%s\n' "$codex_main_before" >"$CODEX_CONFIG"
    _codex_merged >/dev/null

    printf '%s\n' "${codex_layered_before/'"never"'/'"on-request"'}" >"$CODEX_DIR/layered.config.toml"
    _codex_assert_merges 'an edited profile is repaired alone' 'layered.config.toml '
    _assert_eq 'codex hook: the edited profile has its managed setting again' \
      "$codex_layered_before" "$(cat "$CODEX_DIR/layered.config.toml")"
    rm -f "$CODEX_DIR/experimental.config.toml"
    _codex_assert_merges 'a removed profile is rendered again, alone' 'experimental.config.toml '
    _assert_eq 'codex hook: the removed profile is back' \
      "$codex_experimental_before" "$(cat "$CODEX_DIR/experimental.config.toml")"

    rm -f "$codex_receipt_root/$layered_receipt_key.json"
    _codex_assert_merges 'a profile without its receipt is merged' 'layered.config.toml '
    _assert_file_exists 'codex hook: the lost receipt is written again' \
      "$codex_receipt_root/$layered_receipt_key.json"

    printf '\n# changed\n' >>"$codex_layers/config.d/10-settings.toml"
    _codex_assert_merges 'a changed main layer merges the main config only' 'config.toml '
    printf '\n# changed\n' >>"$CODEX_AGENTGUARD_ASSETS/_shared/reconcile-hooks.jq"
    _codex_assert_merges 'a changed reconciler merges the main config only' 'config.toml '
    printf 'model_verbosity = "low"\n' >"$codex_layers/profiles/experimental.d/20-more.toml"
    _codex_assert_merges 'a new profile layer merges that profile only' 'experimental.config.toml '
    _assert_contains 'codex hook: the new profile layer arrives' 'model_verbosity = "low"' \
      "$(cat "$CODEX_DIR/experimental.config.toml")"
    rm -f "$codex_layers/profiles/experimental.d/20-more.toml"
    _codex_assert_merges 'a removed profile layer merges that profile only' 'experimental.config.toml '
    _assert_eq 'codex hook: the setting of the removed layer is gone' \
      "$codex_experimental_before" "$(cat "$CODEX_DIR/experimental.config.toml")"

    # `main` is an ordinary profile name.
    mkdir -p "$codex_layers/profiles/main.d"
    printf 'model = "a-profile"\n' >"$codex_layers/profiles/main.d/10-settings.toml"
    _codex_assert_merges 'a profile called main is a config of its own' 'main.config.toml '
    _assert_eq 'codex hook: the profile called main does not reach the main config' \
      "model = \"a-profile\"|$codex_main_before" \
      "$(cat "$CODEX_DIR/main.config.toml")|$(cat "$CODEX_CONFIG")"
    rm -rf "$codex_layers/profiles/main.d"
    _codex_assert_merges 'a retired profile family causes no merge' ''
    rm -f "$CODEX_DIR/main.config.toml"

    # A cache from another version, or a damaged one, proves nothing.
    printf 'config\tfile\t%s\t1 2\n' "$CODEX_CONFIG" >"$codex_cache"
    _codex_assert_merges 'an unknown cache merges everything once' "config.toml $codex_profiles"
    sed -n 1p "$codex_cache" >"$TEST_HOME/codex-cache-line"
    cp "$TEST_HOME/codex-cache-line" "$codex_cache"
    _codex_assert_merges 'a cut cache still covers the lines it has' "$codex_profiles"

    # A layer that changes during the merge may or may not be in the result.
    # shellcheck disable=SC2329 # Called through CODEX_MERGE_MEANWHILE.
    _codex_change_layer() {
      printf '[projects."/meanwhile"]\ntrust_level = "trusted"\n' \
        >"$codex_layers/config.d/90-meanwhile.toml"
    }
    printf '\n# changed\n' >>"$codex_layers/config.d/10-settings.toml"
    _assert_eq 'codex hook: a layer that appears during a merge causes one more' \
      'config.toml |config.toml |' \
      "$(CODEX_MERGE_MEANWHILE=_codex_change_layer _codex_merged)|$(_codex_merged)|$(_codex_merged)"
    _assert_contains 'codex hook: the layer that appeared during a merge arrives' \
      '/meanwhile' "$(cat "$CODEX_CONFIG")"
    rm -f "$codex_layers/config.d/90-meanwhile.toml"
    _codex_merged >/dev/null

    # One that changes and is back before the next update leaves no trace but the
    # result: a branch switch during an update does that.
    cp "$codex_provider" "$TEST_HOME/codex-provider-whole.toml"
    # shellcheck disable=SC2329 # Called through CODEX_MERGE_MEANWHILE.
    _codex_cut_provider() {
      sed 's/provider-pre-shell/provider-of-a-moment/' \
        "$TEST_HOME/codex-provider-whole.toml" >"$codex_provider"
    }
    printf 'saved_by_codex = 2\n%s\n' "$(cat "$CODEX_CONFIG")" >"$CODEX_CONFIG"
    CODEX_MERGE_MEANWHILE=_codex_cut_provider _codex_merged >/dev/null
    codex_moment=$(grep -c provider-of-a-moment "$CODEX_CONFIG")
    cp "$TEST_HOME/codex-provider-whole.toml" "$codex_provider"
    _codex_assert_merges 'a layer that was another one during a merge causes one more' 'config.toml '
    _assert_eq 'codex hook: the result of the other layer does not stay' '1|0' \
      "$codex_moment|$(grep -c provider-of-a-moment "$CODEX_CONFIG")"

    # The same for the merge code. Codex skips a hook with a wrong hash without a
    # word, so a wrong one must not stay.
    codex_trust="$TEST_HOME/codex-trust.py"
    cp "${_CODEX_HOOK%/*}/lib/codex/refresh-trust.py" "$codex_trust"
    # shellcheck disable=SC2329 # Called through CODEX_MERGE_MEANWHILE.
    _codex_break_trust() {
      sed 's/sha256:/sha256:wrong-/' \
        "${_CODEX_HOOK%/*}/lib/codex/refresh-trust.py" >"$codex_trust"
    }
    DOT_CODEX_TRUST_HELPER=$codex_trust CODEX_MERGE_MEANWHILE=_codex_break_trust \
      _codex_merged >/dev/null
    codex_moment=$(grep -c 'sha256:wrong-' "$CODEX_CONFIG")
    cp "${_CODEX_HOOK%/*}/lib/codex/refresh-trust.py" "$codex_trust"
    _assert_eq 'codex hook: code that was another one during a merge causes one more' \
      "config.toml $codex_profiles|" \
      "$(DOT_CODEX_TRUST_HELPER=$codex_trust _codex_merged)|$(DOT_CODEX_TRUST_HELPER=$codex_trust _codex_merged)"
    _assert_eq 'codex hook: hashes from the other code do not stay' 'written|0' \
      "$([[ $codex_moment -gt 0 ]] && echo written)|$(grep -c 'sha256:wrong-' "$CODEX_CONFIG")"
    _codex_merged >/dev/null

    # The list of layers can be cut off, for example by a killed `sort`.
    codex_no_sort=$(_mock_bin)
    printf '#!/bin/sh\nkill -KILL $$\n' >"$codex_no_sort/sort"
    chmod +x "$codex_no_sort/sort"
    # shellcheck disable=SC2329 # Called through CODEX_MERGE_MEANWHILE.
    _codex_break_sort() { PATH=$codex_no_sort:$PATH; }
    codex_layered_before=$(cat "$CODEX_DIR/layered.config.toml")
    printf 'mine = 1\n%s\n' "$codex_layered_before" >"$CODEX_DIR/layered.config.toml"
    codex_layered_edited=$(cat "$CODEX_DIR/layered.config.toml")
    _assert_eq 'codex hook: a profile whose layers cannot be listed fails and stays' \
      'failed layered.config.toml |same' \
      "$(CODEX_MERGE_MEANWHILE=_codex_break_sort _codex_merged)|$([[ $(cat "$CODEX_DIR/layered.config.toml") == "$codex_layered_edited" ]] && echo same)"
    _codex_assert_merges 'the next update merges that profile' 'layered.config.toml '
    printf '%s\n' "$codex_layered_before" >"$CODEX_DIR/layered.config.toml"
    _codex_merged >/dev/null

    # A failed merge is not remembered, and leaves the config as it was.
    codex_layered_before=$(cat "$CODEX_DIR/layered.config.toml")
    printf 'model = = "broken"\n' >"$codex_layers/profiles/layered.d/99-broken.toml"
    _assert_eq 'codex hook: a broken profile layer fails every update' \
      'failed layered.config.toml |failed layered.config.toml |same' \
      "$(_codex_merged)|$(_codex_merged)|$([[ $(cat "$CODEX_DIR/layered.config.toml") == "$codex_layered_before" ]] && echo same)"
    rm -f "$codex_layers/profiles/layered.d/99-broken.toml"
    _codex_assert_merges 'the profile without the broken layer is current again' ''

    cat >>"$TEST_HOME/.config/dot/merge-hooks.d/codex/config.d/50-environment.replace/80-work.toml" <<'TOML'

[projects."/cache-source-change"]
trust_level = "trusted"
TOML
    saved_path=$PATH
    _codex_no_yq_bin=$(_mock_bin)
    ln -s "$(command -v python3)" "$_codex_no_yq_bin/python3"
    # The system PATH can hold mikefarah's yq (Termux's $PREFIX/bin, or a
    # distribution package), so shadow it with one the lookup rejects.
    printf '#!/bin/sh\necho "yq 0.0 (stub)"\n' >"$_codex_no_yq_bin/yq"
    chmod +x "$_codex_no_yq_bin/yq"
    PATH="$_codex_no_yq_bin:$DOT_TEST_SYSTEM_PATH" _run_codex_merge 2>/dev/null
    PATH=$saved_path
    _assert_not_contains "codex hook: merge is skipped without mikefarah/yq" \
      cache-source-change "$(cat "$CODEX_CONFIG")"
    _run_codex_merge 2>/dev/null
    if python3 - "$CODEX_CONFIG" <<'PY'
import sys
import tomllib

with open(sys.argv[1], "rb") as f:
    data = tomllib.load(f)
assert data["projects"]["/cache-source-change"]["trust_level"] == "trusted"
PY
    then
      _pass "codex hook: skipped merge does not cache stale config"
    else
      _fail "codex hook: skipped merge does not cache stale config"
    fi

    if [[ -n "${CI:-}" ]]; then
      _pass "codex hook: installed Codex trust check skipped in CI"
    elif [[ "${DOT_TEST_INSTALLED_CODEX:-0}" != "1" ]]; then
      # The config merge behavior above is deterministic; this probe exercises the
      # user's installed Codex binary, which may depend on host-specific wrappers,
      # downloads, or cache permissions. Keep base dotfiles tests hermetic unless
      # someone explicitly opts into that integration check.
      _pass "codex hook: installed Codex trust check skipped (set DOT_TEST_INSTALLED_CODEX=1)"
    elif command -v codex >/dev/null 2>&1; then
      _CODEX_TEST_DOTSLASH_CACHE="${DOTSLASH_CACHE:-}"
      if [[ -z "$_CODEX_TEST_DOTSLASH_CACHE" && "$(uname -s)" == "Darwin" && "$HOME" != "$REAL_HOME" ]]; then
        _CODEX_TEST_DOTSLASH_CACHE="$REAL_HOME/Library/Caches/dotslash"
      fi

      _codex_check_status=0
      CODEX_HOME="$CODEX_DIR" CODEX_TEST_DOTSLASH_CACHE="$_CODEX_TEST_DOTSLASH_CACHE" python3 - "$CODEX_CONFIG" <<'PY' || _codex_check_status=$?
import json
import os
import pathlib
import select
import subprocess
import sys
import time
import tomllib

config_path = pathlib.Path(sys.argv[1])
with config_path.open("rb") as f:
    config = tomllib.load(f)
state = config["hooks"]["state"]

env = os.environ.copy()
env["CODEX_HOME"] = str(config_path.parent)
if env.get("CODEX_TEST_DOTSLASH_CACHE"):
    env.setdefault("DOTSLASH_CACHE", env["CODEX_TEST_DOTSLASH_CACHE"])
proc = subprocess.Popen(
    ["codex", "app-server", "--listen", "stdio://"],
    cwd=str(config_path.parent),
    env=env,
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    text=True,
)
for message in [
    {
        "jsonrpc": "2.0",
        "id": 1,
        "method": "initialize",
        "params": {"clientInfo": {"name": "dot-core-test", "title": None, "version": "0"}},
    },
    {
        "jsonrpc": "2.0",
        "id": 2,
        "method": "hooks/list",
        "params": {"cwds": [str(config_path.parent.parent)]},
    },
]:
    proc.stdin.write(json.dumps(message) + "\n")
    proc.stdin.flush()

result = None
stderr = []
# The vendor Codex wrapper can install plugins on first launch, which has
# taken longer than 8 s; the bound only guards against a hung app-server.
deadline = time.time() + 30
while time.time() < deadline:
    ready, _, _ = select.select([proc.stdout, proc.stderr], [], [], 0.2)
    for stream in ready:
        line = stream.readline()
        if not line:
            continue
        if stream is proc.stderr:
            stderr.append(line.rstrip())
            continue
        payload = json.loads(line)
        if payload.get("id") == 2:
            result = payload
            deadline = time.time()
            break

proc.terminate()
try:
    proc.wait(timeout=2)
except subprocess.TimeoutExpired:
    proc.kill()

if result is None:
    if any(
        "sandbox-exec: sandbox_apply: Operation not permitted" in line
        or "failed to create CAS artifact directory" in line
        for line in stderr
    ):
        print(
            "codex app-server trust check skipped: host Codex wrapper is unavailable",
            file=sys.stderr,
        )
        sys.exit(77)
    raise AssertionError("codex hooks/list did not return; stderr=" + "\n".join(stderr))

entry = result["result"]["data"][0]
assert entry["warnings"] == [], entry["warnings"]
assert entry["errors"] == [], entry["errors"]
generated_hooks = [
    hook for hook in entry["hooks"]
    if pathlib.Path(hook.get("sourcePath", "")).resolve() == config_path.resolve()
]
assert generated_hooks, entry["hooks"]
for hook in generated_hooks:
    assert hook["key"] in state, hook
    if "trustStatus" in hook:
        assert hook["trustStatus"] == "trusted", hook
    if "currentHash" in hook:
        assert state[hook["key"]]["trusted_hash"] == hook["currentHash"], hook
PY
      if [[ "$_codex_check_status" -eq 0 ]]; then
        _pass "codex hook: installed Codex reports generated hooks trusted"
      elif [[ "$_codex_check_status" -eq 77 ]]; then
        _pass "codex hook: installed Codex trust check skipped (macOS sandbox unavailable)"
      else
        _fail "codex hook: installed Codex reports generated hooks trusted"
      fi
    else
      _pass "codex hook: installed Codex trust check skipped (codex unavailable)"
    fi

    # Bootstrap: no existing config.toml
    rm -f "$CODEX_CONFIG"
    _run_codex_merge 2>/dev/null
    if [[ -s "$CODEX_CONFIG" ]] && python3 -c "
import pathlib, sys, tomllib
with open(sys.argv[1], 'rb') as f: data = tomllib.load(f)
assert data['model'] == 'common-model'
assert data['features']['hooks'] is True
assert data['projects']['/work/project']['trust_level'] == 'trusted'
key = str(pathlib.Path(sys.argv[1]).resolve()) + ':pre_tool_use:0:0'
assert data['hooks']['state'][key]['trusted_hash'].startswith('sha256:')
" "$CODEX_CONFIG" 2>/dev/null; then
      _pass "codex hook: bootstrap from scratch (no existing config) with trusted hooks"
    else
      _fail "codex hook: bootstrap from scratch (no existing config) with trusted hooks"
    fi

    # The merge passes the user's text through three programs that write TOML.
    # A locale that is not UTF-8 must not change it either.
    _codex_text_probe() {
      python3 - "$CODEX_CONFIG" <<'PY'
import pathlib, sys, tomllib
data = tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
print(ascii([data.get("my_note"), data.get("my \u00fcber"), data.get("model")]))
PY
    }
    for _codex_locale in C.UTF-8 en_US.ISO-8859-1; do
      rm -f "$CODEX_CONFIG"
      printf 'my_note = "keep \360\237\232\200"\n"my \303\274ber" = "a\\u007fb"\n' >"$CODEX_CONFIG"
      LC_ALL=$_codex_locale _run_codex_merge >/dev/null 2>&1
      _assert_exit "codex hook: a config with an emoji converges ($_codex_locale)" 0 $?
      _assert_eq "codex hook: an emoji and other text survive ($_codex_locale)" \
        "['keep \\U0001f680', 'a\\x7fb', 'common-model']" "$(_codex_text_probe 2>&1 | tail -n 1)"
    done

    # Corrupt config recovery
    printf 'this is [[[not valid toml' >"$CODEX_CONFIG"
    _run_codex_merge 2>/dev/null
    if [[ -s "$CODEX_CONFIG" ]] && python3 -c "
import sys, tomllib
with open(sys.argv[1], 'rb') as f: tomllib.load(f)
" "$CODEX_CONFIG" 2>/dev/null; then
      _pass "codex hook: recovers from corrupt config"
    else
      _fail "codex hook: recovers from corrupt config"
    fi

    # Codex or an editor can leave a half-written file, and an update may run at
    # that moment. The rebuild is only safe if the user's text is kept.
    _codex_damaged_copies() {
      local copy
      for copy in "$CODEX_CONFIG".damaged.*; do
        [[ ! -e "$copy" ]] || printf '%s\n' "$copy"
      done
    }
    rm -f "$CODEX_CONFIG".damaged.*
    _codex_damaged_text=$'my_setting = "kept"\nadded_today = true\nbroken = [1,'
    printf '%s' "$_codex_damaged_text" >"$CODEX_CONFIG"
    chmod 0600 "$CODEX_CONFIG"
    _codex_damaged_output=$(_run_codex_merge 2>&1)
    _assert_exit "codex hook: a damaged config still converges" 0 $?
    _codex_damaged_copy=$(_codex_damaged_copies)
    _assert_file_content "codex hook: a damaged config is kept beside the rebuilt one" \
      "$_codex_damaged_text" "$_codex_damaged_copy"
    _assert_contains "codex hook: says where the damaged config is" \
      "${_codex_damaged_copy:-no copy}" "$_codex_damaged_output"
    _assert_eq "codex hook: the kept copy is private" "600" \
      "$(stat -c '%a' "$_codex_damaged_copy" 2>/dev/null || stat -f '%Lp' "$_codex_damaged_copy" 2>/dev/null)"

    # Every update retries a file it could not rebuild; one copy is enough.
    printf '%s' "$_codex_damaged_text" >"$CODEX_CONFIG"
    _run_codex_merge >/dev/null 2>&1
    _assert_eq "codex hook: the same damage is kept once" "$_codex_damaged_copy" \
      "$(_codex_damaged_copies)"
    printf 'other = [' >"$CODEX_CONFIG"
    _run_codex_merge >/dev/null 2>&1
    _assert_eq "codex hook: different damage gets its own copy" 2 \
      "$(_codex_damaged_copies | grep -c .)"

    # No copy, no rebuild. A directory without write permission stops the copy,
    # except for root.
    if [[ $(id -u) != 0 ]]; then
      rm -f "$CODEX_CONFIG".damaged.*
      printf '%s' "$_codex_damaged_text" >"$CODEX_CONFIG"
      chmod 0500 "$CODEX_DIR"
      _run_codex_merge >/dev/null 2>&1
      _assert_exit "codex hook: a damaged config that cannot be kept fails" 1 $?
      chmod 0700 "$CODEX_DIR"
      _assert_file_content "codex hook: and is left as it was" \
        "$_codex_damaged_text" "$CODEX_CONFIG"
    fi

    # Later steps read what an earlier one staged. If that is not TOML, one of
    # our own writers is broken, and starting over would drop every setting.
    _codex_staged="$TEST_HOME/codex-staged.toml"
    _codex_run_step() (
      # shellcheck source=/dev/null
      . "$_CODEX_HOOK"
      "$@"
    )
    for _codex_step in _merge_codex_agentguard_config _merge_codex_config; do
      printf 'mine = [' >"$_codex_staged"
      _codex_run_step "$_codex_step" "$CODEX_AGENTGUARD_ASSETS/codex/hooks.toml" \
        "$_codex_staged" "$CODEX_AGENTGUARD_ASSETS/_shared/reconcile-hooks.jq" >/dev/null 2>&1
      _assert_exit "codex hook: $_codex_step stops at unreadable staged text" 1 $?
      _assert_file_content "codex hook: $_codex_step keeps that text" \
        'mine = [' "$_codex_staged"
    done

    # An intact or missing config is no damage.
    rm -f "$CODEX_CONFIG".damaged.* "$CODEX_CONFIG"
    _assert_not_contains "codex hook: a first run reports no corrupt file" \
      "corrupt" "$(_run_codex_merge 2>&1)"
    printf 'my_setting = "fine"\n' | cat - "$CODEX_CONFIG" >"$CODEX_CONFIG.new"
    mv "$CODEX_CONFIG.new" "$CODEX_CONFIG"
    _assert_not_contains "codex hook: a full merge of an intact config reports none" \
      "corrupt" "$(_run_codex_merge 2>&1)"
    _assert_eq "codex hook: an intact config leaves no damaged copy" "" \
      "$(_codex_damaged_copies)"

    rm -rf "$CODEX_DIR"
    rm -rf "$TEST_HOME/.config/dot/merge-hooks.d/codex"
  else
    echo "  SKIP: Codex merge hook assertions (mikefarah/yq unavailable)"
  fi
  _test_summary
}
