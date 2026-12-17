#!/bin/bash
# End-to-end test against the local mock server:
# login (negative cases, then real flow) -> models -> bench -> probe-params ->
# refresh (single-flight, cross-process, auto, invalid_grant) -> logout -> reset.
# Uses its own Keychain service name and deletes every item it created.
set -u
cd "$(dirname "$0")"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

echo "== build"
xcrun --sdk macosx swift build -c release 2>&1 | grep -E "warning:|error:|Compiling|Build complete" | grep -v "^\[" || true
BIN="$PWD/.build/release/chatgpt-spike"
[ -x "$BIN" ] || { echo "build failed"; exit 1; }

WORK=$(mktemp -d -t zydive-chatgpt-mock)
SERVICE="ai.zydive.dev.spike.chatgpt.mocktest.$$"
LOG="$WORK/all-output.log"
/usr/bin/python3 -I MockServer/mock_server.py --port-file "$WORK/port" >"$WORK/mock.log" 2>&1 &
MOCK_PID=$!

PASS=0
FAIL=0
ok()   { PASS=$((PASS + 1)); echo "  PASS $*"; }
bad()  { FAIL=$((FAIL + 1)); echo "  FAIL $*"; }

cleanup() {
  "$BIN" reset --keychain-service "$SERVICE" >/dev/null 2>&1
  kill "$MOCK_PID" 2>/dev/null
  if security find-generic-password -s "$SERVICE" >/dev/null 2>&1; then
    echo "  FAIL keychain items for $SERVICE still exist"; FAIL=$((FAIL + 1))
  else
    echo "  PASS keychain items for test service deleted"
  fi
  rm -rf "$WORK"
  echo "== result: $PASS passed, $FAIL failed"
  [ "$FAIL" -eq 0 ]
  exit $?
}
trap cleanup EXIT

for _ in $(seq 100); do [ -f "$WORK/port" ] && break; sleep 0.1; done
PORT=$(cat "$WORK/port")
BASE="http://127.0.0.1:$PORT"
echo "== mock server at $BASE, keychain service $SERVICE"

COMMON=(--issuer "$BASE" --api-base "$BASE/v1" --keychain-service "$SERVICE"
        --results-dir "$WORK/results" --open-with "$PWD/MockServer/fake-browser.sh" --timeout 15)
ctl()   { curl -s -X POST -H 'Content-Type: application/json' -d "$1" "$BASE/__control" >/dev/null; }
stat_() { curl -s "$BASE/__stats" | /usr/bin/python3 -I -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))" "$1"; }
spike() { "$BIN" "$@" "${COMMON[@]}" >"$WORK/out" 2>"$WORK/err"; RC=$?; cat "$WORK/out" "$WORK/err" >>"$LOG"; }
has()   { grep -q -- "$1" "$WORK/out" "$WORK/err"; }

echo "== login: failure cases (no tokens may be stored)"
for pair in state_mismatch:state_mismatch access_denied:access_denied missing_client_id:registration_incomplete \
            wrong_iss:issuer_mismatch bad_signature:id_token_bad_signature bad_nonce:id_token_wrong_nonce \
            wrong_aud:id_token_wrong_audience expired_id:id_token_expired; do
  sc=${pair%%:*}; code=${pair##*:}
  ctl "{\"scenario\":\"$sc\"}"
  spike login
  if [ $RC -ne 0 ] && has "\[$code\]"; then ok "$sc -> $code"; else bad "$sc (rc=$RC) $(cat "$WORK/err")"; fi
  spike status
  has "registration=none" && ok "$sc stored nothing" || bad "$sc stored a registration: $(cat "$WORK/out")"
done

echo "== login: plan scope missing"
ctl '{"scenario":"missing_scope"}'
spike login
[ $RC -eq 3 ] && has "plan_usage_not_enabled" && ok "missing chatgpt.tokens.use.direct -> plan_usage_not_enabled" || bad "missing_scope rc=$RC"
spike status
has "tokens=none" && has "plan_usage=false" && ok "registration kept without tokens" || bad "status after missing_scope: $(cat "$WORK/out")"

echo "== login: reauthorization returns a different client_id"
ctl '{"scenario":"different_client_id"}'
spike login
[ $RC -ne 0 ] && has "client_id_mismatch" && ok "different client_id rejected" || bad "different_client_id rc=$RC"

echo "== login: success (reauthorization with saved client_id)"
ctl '{"scenario":"ok"}'
spike login
[ $RC -eq 0 ] && has "client_id=oaiapp_mock_" && ok "login succeeded" || bad "login rc=$RC $(cat "$WORK/err")"
spike status
has "tokens=present" && has "plan_usage=true" && ok "tokens stored in Keychain" || bad "status: $(cat "$WORK/out")"
[ "$(stat_ 'len(set(a["ext_agent_host_id"] for a in d["authorize"]))')" = "1" ] && ok "same ext_agent_host_id on every attempt" || bad "host id changed"
[ "$(stat_ 'all(not a["problems"] for a in d["authorize"])')" = "True" ] && ok "every authorize request valid (PKCE, scope, resource, loopback redirect)" || bad "authorize problems: $(stat_ '[a["problems"] for a in d["authorize"]]')"
[ "$(stat_ 'd["authorize"][0]["client_id"]=="dynamic_agent_client" and d["authorize"][0]["agent_name_hint"]=="ZyDive"')" = "True" ] && ok "first attempt: dynamic_agent_client + agent_name_hint=ZyDive" || bad "first authorize"
[ "$(stat_ 'd["authorize"][-1]["client_id"].startswith("oaiapp_mock_") and d["authorize"][-1]["agent_name_hint"] is None')" = "True" ] && ok "reauth: saved client_id, no agent_name_hint" || bad "reauth authorize"

spike refresh --force
[ $RC -ne 0 ] && has "refresh_too_early" && ok "forced refresh before earliest_refresh_at refused" || bad "earliest_refresh_at not honoured"

echo "== models"
spike models
[ $RC -eq 0 ] && has "mock-fast — Mock Fast" && has "mock-slow" && ! has "mock-hidden" && ok "visible models listed, hidden one filtered" || bad "models rc=$RC $(cat "$WORK/out" "$WORK/err")"

echo "== bench (10 runs, 1280x800 JPEG, SSE split into 1-9 byte chunks)"
"$BIN" layout | /usr/bin/python3 -I -c '
import sys, json, re
lay = {}
for line in sys.stdin:
    m = re.match(r"(\S+) .*center=(\d+),(\d+)", line)
    if m: lay[m.group(1)] = [int(m.group(2)), int(m.group(3))]
print(json.dumps({"layout": lay, "scenario": "ok", "first_byte_delay_ms": 150, "chunk_delay_ms": 3}))' >"$WORK/ctl.json"
ctl "$(cat "$WORK/ctl.json")"
spike bench --model mock-fast --runs 10
cat "$WORK/out" | sed 's/^/    /'
REPORT=$(ls -t "$WORK"/results/chatgpt-bench-*.json 2>/dev/null | head -1)
if [ $RC -eq 0 ] && [ -n "$REPORT" ]; then
  /usr/bin/python3 -I - "$REPORT" <<'EOF' && ok "bench: 10/10 commands, 10 hits, timings sane" || bad "bench report"
import json, sys
r = json.load(open(sys.argv[1]))
assert r["okRuns"] == 10 and r["hits"] == 10, r
assert 0.15 <= r["medianFirstCommand"] < 3, r["medianFirstCommand"]
assert r["medianFirstByte"] <= r["medianFirstDelta"] <= r["medianFirstCommand"] <= r["medianCompleted"] + 1e-6
EOF
else bad "bench rc=$RC $(cat "$WORK/err")"; fi
[ "$(stat_ 'all(b["store"] is False and b["stream"] is True and b["has_instructions"] and b["images"]==1 for b in d["responses_bodies"])')" = "True" ] \
  && ok "every request: store=false, stream=true, instructions, one image" || bad "request bodies"

echo "== bench with CRLF line endings, 1-3 byte chunks, --effort low --detail low"
ctl '{"crlf": true, "chunk_min": 1, "chunk_max": 3}'
spike bench --model mock-slow --runs 3 --effort low --detail low
[ $RC -eq 0 ] && has "3 runs (3 hits)" && ok "CRLF + tiny chunks parsed" || bad "crlf bench rc=$RC $(cat "$WORK/out" "$WORK/err")"
[ "$(stat_ 'd["responses_bodies"][-1]["reasoning"]=={"effort":"low"} and d["responses_bodies"][-1]["image_detail"]==["low"]')" = "True" ] && ok "effort/detail sent when asked" || bad "effort/detail not sent"
ctl '{"crlf": false, "chunk_min": 1, "chunk_max": 9}'

echo "== client overhead (mock sends whole stream at once, no delay)"
ctl '{"first_byte_delay_ms": 0, "chunk_delay_ms": 0, "chunk_min": 65536, "chunk_max": 65536}'
spike bench --model mock-fast --runs 10
grep "median" "$WORK/out" | sed 's/^/    /'
[ $RC -eq 0 ] && ok "overhead bench ran" || bad "overhead bench"
ctl '{"first_byte_delay_ms": 150, "chunk_delay_ms": 3, "chunk_min": 1, "chunk_max": 9}'

echo "== probe-params (mock rejects reasoning.effort and service_tier)"
ctl '{"reject_params": ["reasoning.effort", "service_tier"]}'
spike probe-params --model mock-fast
cat "$WORK/out" | sed 's/^/    /'
PROBE=$(ls -t "$WORK"/results/chatgpt-probe-params-*.json 2>/dev/null | head -1)
/usr/bin/python3 -I - "$PROBE" <<'EOF' && ok "probe records accepted/rejected with error.param" || bad "probe report"
import json, sys
r = {x["variant"]: x for x in json.load(open(sys.argv[1]))["results"]}
assert r["baseline_text"]["accepted"] and r["baseline_image"]["accepted"]
assert not r["reasoning.effort=low"]["accepted"] and r["reasoning.effort=low"]["param"] == "reasoning.effort"
assert r["image.detail=low"]["accepted"]
assert not r["service_tier=priority"]["accepted"]
assert not r["control:max_output_tokens(expect reject)"]["accepted"]
assert not r["control:system_role_message(expect reject)"]["accepted"]
EOF
ctl '{"reject_params": []}'

echo "== stream errors"
ctl '{"scenario":"usage_limit_midstream"}'
spike bench --model mock-fast --runs 3
[ $RC -ne 0 ] && has "subscription_sharing_usage_limit_exceeded" && has "chatgpt.com/settings/usage" && has "run 1/3" && ! has "run 2/3" \
  && ok "usage limit mid-stream stops the bench and links to usage settings" || bad "usage_limit_midstream rc=$RC"
ctl '{"scenario":"usage_limit_http"}'
spike bench --model mock-fast --runs 1
[ $RC -ne 0 ] && has "subscription_sharing_usage_limit_exceeded" && ok "usage limit as HTTP 429 handled" || bad "usage_limit_http"
ctl '{"scenario":"truncate"}'
spike bench --model mock-fast --runs 1
[ $RC -ne 0 ] && has "error truncated" && ok "stream without response.completed = truncated" || bad "truncate"
ctl '{"scenario":"ok"}'

echo "== refresh"
BEFORE=$(stat_ 'd["token_refresh"]')
spike refresh --force --ignore-earliest --concurrent 5
AFTER=$(stat_ 'd["token_refresh"]')
[ $RC -eq 0 ] && has "network_refreshes=1" && [ $((AFTER - BEFORE)) -eq 1 ] && ok "5 concurrent callers -> 1 refresh request" || bad "single-flight ($BEFORE->$AFTER) $(cat "$WORK/out" "$WORK/err")"

ctl '{"token_delay_ms": 600}'
BEFORE=$(stat_ 'd["token_refresh"]')
"$BIN" refresh --force --ignore-earliest "${COMMON[@]}" >"$WORK/p1" 2>&1 & P1=$!
"$BIN" refresh --force --ignore-earliest "${COMMON[@]}" >"$WORK/p2" 2>&1 & P2=$!
wait $P1; R1=$?; wait $P2; R2=$?
cat "$WORK/p1" "$WORK/p2" >>"$LOG"
AFTER=$(stat_ 'd["token_refresh"]')
[ $R1 -eq 0 ] && [ $R2 -eq 0 ] && [ $((AFTER - BEFORE)) -eq 1 ] && [ "$(stat_ 'd["refresh_reused"]')" = "0" ] \
  && ok "2 processes at once -> 1 refresh request, no refresh_token_reused" || bad "cross-process ($BEFORE->$AFTER, rc $R1/$R2)"
ctl '{"token_delay_ms": 0, "expires_in": 120, "earliest_refresh_offset": 0}'
spike refresh --force --ignore-earliest
BEFORE=$(stat_ 'd["token_refresh"]')
spike models
AFTER=$(stat_ 'd["token_refresh"]')
[ $RC -eq 0 ] && [ $((AFTER - BEFORE)) -eq 1 ] && ok "token expiring within 5 min is refreshed before use" || bad "auto refresh ($BEFORE->$AFTER)"
[ "$(stat_ 'd["refresh_with_scope"]')" = "0" ] && ok "refresh requests omit scope" || bad "refresh sent scope"
ctl '{"expires_in": 3600, "earliest_refresh_offset": 60, "scenario": "invalid_grant_refresh"}'
spike refresh --force --ignore-earliest
[ $RC -eq 3 ] && has "\[invalid_grant\]" && ok "invalid_grant on refresh -> login required" || bad "invalid_grant rc=$RC"
spike status
has "tokens=none" && has "client_id=oaiapp_mock_" && ok "tokens cleared, client_id kept" || bad "status after invalid_grant: $(cat "$WORK/out")"
ctl '{"scenario":"ok"}'
spike login
[ $RC -eq 0 ] && ok "login again with saved client_id" || bad "relogin rc=$RC"

echo "== logout"
spike logout
[ $RC -eq 0 ] && has "revoked" && ok "logout revoked the session" || bad "logout rc=$RC"
[ "$(stat_ 'd["revocations"][-1]["token_type_hint"]=="refresh_token" and d["revocations"][-1]["known_token"] and d["revocations"][-1]["client_id"].startswith("oaiapp_mock_")')" = "True" ] \
  && ok "revocation: refresh token + issued client_id" || bad "revocation request"
spike status
has "tokens=none" && has "client_id=oaiapp_mock_" && has "host_id=urn:uuid:" && ok "tokens cleared, client_id and host id kept" || bad "status after logout"
spike models
[ $RC -eq 3 ] && has "not_signed_in" && ok "requests refused after logout" || bad "models after logout rc=$RC"

echo "== Chinese output"
"$BIN" logout --lang zh "${COMMON[@]}" | grep -q "当前没有登录" && ok "--lang zh" || bad "--lang zh"

echo "== no secrets in output or result files"
if grep -rE "mock_at_|mock_rt_|eyJ[A-Za-z0-9_-]{10,}" "$LOG" "$WORK/results" >/dev/null 2>&1; then bad "token found in output"; else ok "no tokens in output or results"; fi
