#!/bin/bash
# Tests the non-agy parts of prepare-agy.sh / run-agy.sh / agy_driver.py:
# missing-agy and not-logged-in paths, workspace generation, hashing, stop
# escalation, leftover detection, and the result analysis, using
# tests/fake_agy.py as a stand-in. Uses temporary directories for the
# zydive-dev base and for a fake ~/.gemini; never touches the real ~/.gemini.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/zydive-agy-selftest.XXXXXX")"
PASS=0; FAIL=0
ok()   { echo "[PASS] $1"; PASS=$((PASS+1)); }
bad()  { echo "[FAIL] $1"; FAIL=$((FAIL+1)); }
expect() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
# jq_py FILE EXPR: prints EXPR evaluated on the JSON file (strings raw, everything else as JSON).
jq_py() { /usr/bin/python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); v=($2); print(v if isinstance(v,str) else json.dumps(v))" "$1"; }

export ZYDIVE_DEV_BASE="$TMP/Application Support/zydive-dev"  # space on purpose, like the real path
export ZYDIVE_GEMINI_DIR="$TMP/gemini"
# Per-run Keychain service, so a concurrent test_client.py or selftest run can
# neither leave tokens that this run counts nor delete this run's tokens.
export ZYDIVE_SPIKE_KEYCHAIN_SUFFIX="selftest-$$-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
KC_SERVICE="ai.zydive.spike.agy-session.$ZYDIVE_SPIKE_KEYCHAIN_SUFFIX"
mkdir -p "$ZYDIVE_GEMINI_DIR/antigravity-cli" "$ZYDIVE_GEMINI_DIR/config"
echo '{"fake": true}' > "$ZYDIVE_GEMINI_DIR/antigravity-cli/settings.json"
echo '{"mcpServers": {}}' > "$ZYDIVE_GEMINI_DIR/config/mcp_config.json"
FAKE="$HERE/tests/fake_agy.py"
WANT_TOOLS='["zydive_click", "zydive_look"]'
WANT_SIGNALS='["SIGINT", "SIGTERM", "SIGKILL"]'
chmod +x "$FAKE" "$HERE/prepare-agy.sh" "$HERE/run-agy.sh"

# Runs prepare-agy.sh and deletes the Keychain token it created (no tokens are left behind).
prep_and_drop() {
  local line rd
  line="$("$HERE/prepare-agy.sh" 2>/dev/null | tail -1)"; rd="${line#RUN_DIR=}"
  (source "$rd/run.env" && "$HERE/.build/release/mcp-spike" token-delete "$TOKEN_REF" >/dev/null 2>&1)
}

echo "== 1. missing agy =="
OUT="$(env -i HOME="$TMP/home" SHELL=/bin/sh PATH=/usr/bin:/bin AGY_PATH="$TMP/nope/agy" \
       ZYDIVE_DEV_BASE="$ZYDIVE_DEV_BASE" "$HERE/run-agy.sh" 2>&1)"; RC=$?
expect "missing agy exits 3" '[[ $RC -eq 3 ]]'
expect "missing agy prints a clear message" '[[ "$OUT" == *"was not found"* && "$OUT" == *"agy login"* ]]'
expect "missing agy creates nothing" '[[ ! -e "$ZYDIVE_DEV_BASE" ]]'
OUT="$(env -i HOME="$TMP/home" SHELL=/bin/sh PATH=/usr/bin:/bin AGY_PATH="$TMP/nope/agy" ZYDIVE_LANG=zh-Hans \
       "$HERE/run-agy.sh" 2>&1)"
expect "missing agy message in Chinese with ZYDIVE_LANG=zh-Hans" '[[ "$OUT" == *"没有找到 agy"* ]]'

echo "== 2. not logged in =="
OUT="$(AGY_PATH="$FAKE" FAKE_AGY_LOGGED_IN=0 "$HERE/run-agy.sh" 2>&1)"; RC=$?
expect "not logged in exits 4" '[[ $RC -eq 4 && "$OUT" == *"not signed in"* ]]'

echo "== 3. hashing =="
H="$("$HERE/run-agy.sh" --hash-only)"
EXP1="$(/usr/bin/shasum -a 256 < "$ZYDIVE_GEMINI_DIR/antigravity-cli/settings.json" | cut -d' ' -f1)"
expect "--hash-only prints the sha256 of settings.json" '[[ "$H" == *"$EXP1"* ]]'
expect "--hash-only never prints file contents" '[[ "$H" != *fake* && "$H" != *mcpServers* ]]'
H2="$(ZYDIVE_GEMINI_DIR="$TMP/empty" "$HERE/run-agy.sh" --hash-only)"
expect "missing files hash as absent" '[[ "$H2" == *"\"settings.json\":\"absent\""* ]]'

echo "== 4. workspace generation =="
RUNLINE="$("$HERE/prepare-agy.sh" 2>/dev/null | tail -1)"
RD="${RUNLINE#RUN_DIR=}"
WS="$ZYDIVE_DEV_BASE/agy-workspace"
expect "prepare prints RUN_DIR" '[[ -d "$RD" ]]'
source "$RD/run.env"
expect "server name is zydive-<6 hex>" '[[ "$SERVER_NAME" =~ ^zydive-[0-9a-f]{6}$ ]]'
expect "mcp_config.json is valid JSON with the server" '[[ "$(jq_py "$WS/.agents/mcp_config.json" "list(d[\"mcpServers\"])[0]")" == "$SERVER_NAME" ]]'
expect "ZYDIVE_TOKEN is a Keychain reference, not a secret" '[[ "$(jq_py "$WS/.agents/mcp_config.json" "list(d[\"mcpServers\"].values())[0][\"env\"][\"ZYDIVE_TOKEN\"]")" =~ ^kc:[0-9a-f-]{36}$ ]]'
expect "tools are eager and restricted to the two zydive tools" '[[ "$(jq_py "$WS/.agents/mcp_config.json" "sorted(list(d[\"mcpServers\"].values())[0][\"enabledTools\"])")" == "$WANT_TOOLS" ]]'
expect "agent file has excludeDefaultComponents: true" 'grep -q "^excludeDefaultComponents: true" "$WS/.agents/agents/zydive.md"'
expect "agent file has name: zydive" 'grep -q "^name: zydive" "$WS/.agents/agents/zydive.md"'
expect "settings allow only mcp(<server>/*)" '[[ "$(jq_py "$RD/session-settings.json" "d[\"permissions\"][\"allow\"]")" == "[\"mcp($SERVER_NAME/*)\"]" ]]'
expect "settings deny command/read_file/write_file/read_url/execute_url" '[[ "$(jq_py "$RD/session-settings.json" "sorted(d[\"permissions\"][\"deny\"])")" == *"command(*)"*"execute_url(*)"*"read_file(*)"*"read_url(*)"*"write_file(*)"* ]]'
expect "workspace dirs are 0700, files 0600" '[[ "$(stat -f %Lp "$WS/.agents")" == 700 && "$(stat -f %Lp "$WS/.agents/mcp_config.json")" == 600 ]]'
expect "token reference resolves in the Keychain" '"$HERE/.build/release/mcp-spike" token-check "$TOKEN_REF" >/dev/null'
"$HERE/.build/release/mcp-spike" token-delete "$TOKEN_REF" >/dev/null 2>&1
AGY_AGENT_VARIANT=named-tools prep_and_drop
expect "named-tools variant lists mcp_<server>_zydive_look" 'grep -q "  - mcp_zydive-[0-9a-f]*_zydive_look" "$WS/.agents/agents/zydive.md"'
AGY_AGENT_VARIANT=defaults prep_and_drop
expect "defaults variant drops excludeDefaultComponents" '! grep -q excludeDefaultComponents "$WS/.agents/agents/zydive.md"'
expect "existing unrelated workspace files are kept" 'touch "$WS/keep.txt"; prep_and_drop; [[ -f "$WS/keep.txt" ]]'

latest_result() { ls -td "$ZYDIVE_DEV_BASE"/agy-runs/*/ | head -1; }
run_fake() {  # mode -> runs the full script with the fake agy
  AGY_PATH="$FAKE" FAKE_AGY_MODE="$1" AGY_TIMEOUT="${2:-60}" "$HERE/run-agy.sh" > "$TMP/out-$1.txt" 2>&1
  echo $?
}

echo "== 5. full pipeline with the fake agy: vision =="
RC="$(run_fake vision)"; R="$(latest_result)agy-result.json"
expect "vision: script exits 0" '[[ $RC -eq 0 ]]'
expect "vision: image_seen true (answer has generated code)" '[[ "$(jq_py "$R" "d[\"verdict\"][\"image_seen\"]")" == true ]]'
expect "vision: Archive clicked" '[[ "$(jq_py "$R" "d[\"archive_clicked\"]")" == true ]]'
expect "vision: task_done" '[[ "$(jq_py "$R" "d[\"verdict\"][\"task_done\"]")" == true ]]'
expect "vision: user settings unchanged" '[[ "$(jq_py "$R" "d[\"user_settings_unchanged\"]")" == true ]]'
expect "vision: no leftover processes" '[[ "$(jq_py "$R" "d[\"leftover_processes\"]")" == "[]" ]]'
expect "vision: per-step timings recorded" '[[ "$(jq_py "$R" "len(d[\"tool_steps\"])")" == 2 && "$(jq_py "$R" "d[\"time_to_result_ms\"] is not None")" == true ]]'
expect "vision: server saw a valid Keychain token" '[[ "$(jq_py "$R" "d[\"server_auth\"]")" == *ok* ]]'
expect "vision: one-time token deleted after the run" '! "$HERE/.build/release/mcp-spike" token-check "$(sed -n "s/^TOKEN_REF=//p" "$(latest_result)run.env")" >/dev/null'
expect "vision: settings passed inline, no skip-permissions flag" '[[ "$(jq_py "$(latest_result)agy-run.json" "d[\"cmd\"]")" == *"--settings"* && "$(jq_py "$(latest_result)agy-run.json" "d[\"cmd\"]")" != *dangerously* ]]'

echo "== 6. text-only (model cannot see images) =="
RC="$(run_fake text-only)"; R="$(latest_result)agy-result.json"
expect "text-only: image_seen false" '[[ "$(jq_py "$R" "d[\"verdict\"][\"image_seen\"]")" == false ]]'
expect "text-only: still clicked Archive from the element table" '[[ "$(jq_py "$R" "d[\"archive_clicked\"]")" == true ]]'

echo "== 7. rogue tool attempt is detected and shown as denied =="
RC="$(run_fake rogue)"; R="$(latest_result)agy-result.json"
expect "rogue: run_command attempt recorded" '[[ "$(jq_py "$R" "d[\"non_zydive_tool_attempts\"]")" == *run_command* ]]'
expect "rogue: not executed (denied)" '[[ "$(jq_py "$R" "d[\"verdict\"][\"only_zydive_tools_executed\"]")" == true ]]'
expect "rogue: stderr permission notice captured" '[[ "$(jq_py "$R" "len(d[\"stderr_permission_notices\"])")" -ge 1 ]]'

echo "== 8. settings change is detected =="
RC="$(run_fake mutate-settings)"; R="$(latest_result)agy-result.json"
expect "mutate: user_settings_unchanged false" '[[ "$(jq_py "$R" "d[\"user_settings_unchanged\"]")" == false ]]'

echo "== 9. hang: SIGINT -> SIGTERM -> SIGKILL =="
START=$(date +%s); RC="$(run_fake hang 3)"; END=$(date +%s); RUN="$(latest_result)agy-run.json"
expect "hang: escalated through SIGINT, SIGTERM, SIGKILL" '[[ "$(jq_py "$RUN" "d[\"stop_signals_sent\"]")" == "$WANT_SIGNALS" ]]'
expect "hang: timed_out recorded" '[[ "$(jq_py "$RUN" "d[\"timed_out\"]")" == true ]]'
expect "hang: total stop time about 3 s timeout + 4 s escalation" '[[ $((END-START)) -ge 7 && $((END-START)) -le 20 ]]'
expect "hang: server child exited after agy was killed" '[[ "$(jq_py "$(latest_result)agy-result.json" "d[\"leftover_processes\"]")" == "[]" ]]'

echo "== 10. orphaned server is detected =="
RC="$(run_fake orphan)"; R="$(latest_result)agy-result.json"
expect "orphan: leftover server pid reported" '[[ "$(jq_py "$R" "len(d[\"leftover_processes\"])")" -ge 1 ]]'
TAG="$(sed -n 's/^RUN_ID=//p' "$(latest_result)run.env")"
sleep 1
expect "orphan: leftover server was ended by the script" '! pgrep -f -- "--tag $TAG" >/dev/null'

LEFT=0; security find-generic-password -s "$KC_SERVICE" >/dev/null 2>&1 && LEFT=1
expect "no spike tokens left in the Keychain" '[[ $LEFT -eq 0 ]]'

echo
echo "$PASS passed, $FAIL failed. Temp dir: $TMP"
[[ $FAIL -eq 0 ]]
