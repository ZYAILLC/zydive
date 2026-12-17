#!/bin/bash
# agy MCP spike: runs agy headless against the ZyDive MCP spike server and records
#   - whether agy's answer contains the random code drawn only in the image,
#   - per-step timing from the stream-json events and the server's own logs,
#   - which non-zydive tools were exposed / attempted / executed,
#   - SHA-256 of ~/.gemini/antigravity-cli/settings.json and
#     ~/.gemini/config/mcp_config.json before and after (hash only; these two
#     files are the only things under ~/.gemini this script touches, read-only).
#
# Usage: ./run-agy.sh            full run (needs agy installed and logged in)
#        ./run-agy.sh --hash-only print the two hashes and exit
#
# Environment: AGY_PATH, AGY_MODEL, AGY_TASK, AGY_TIMEOUT (s, default 600),
#   AGY_AGENT_VARIANT, AGY_TRUST_VIA_SETTINGS, ZYDIVE_DEV_BASE, ZYDIVE_LANG=zh-Hans.
#   ZYDIVE_GEMINI_DIR overrides ~/.gemini (tests only).
# Never uses --dangerously-skip-permissions. Never installs agy.
set -euo pipefail
umask 077

HERE="$(cd "$(dirname "$0")" && pwd)"
zh() { [[ "${ZYDIVE_LANG:-}" == zh* ]]; }
say() { if zh; then echo "$2"; else echo "$1"; fi; }

GEMINI_DIR="${ZYDIVE_GEMINI_DIR:-$HOME/.gemini}"
WATCHED=("$GEMINI_DIR/antigravity-cli/settings.json" "$GEMINI_DIR/config/mcp_config.json")

hash_file() {  # prints sha256 or "absent"; never prints contents
  if [[ -f "$1" ]]; then /usr/bin/shasum -a 256 < "$1" | cut -d' ' -f1; else echo absent; fi
}
hashes_json() {
  printf '{"settings.json":"%s","mcp_config.json":"%s"}' "$(hash_file "${WATCHED[0]}")" "$(hash_file "${WATCHED[1]}")"
}

if [[ "${1:-}" == "--hash-only" ]]; then
  hashes_json; echo
  exit 0
fi

# 1. Find agy: user path, usual install dirs, then the login shell's PATH.
find_agy() {
  local c
  for c in "${AGY_PATH:-}" "$HOME/.local/bin/agy" /opt/homebrew/bin/agy /usr/local/bin/agy; do
    [[ -n "$c" && -x "$c" ]] && { echo "$c"; return 0; }
  done
  c="$("${SHELL:-/bin/zsh}" -lc 'command -v agy' 2>/dev/null || true)"
  [[ -n "$c" && -x "$c" ]] && { echo "$c"; return 0; }
  return 1
}
if ! AGY="$(find_agy)"; then
  say "agy (Google Antigravity CLI) was not found.
Install it yourself from the official site, run 'agy login' in Terminal, then run this script again.
Searched: \$AGY_PATH, ~/.local/bin, /opt/homebrew/bin, /usr/local/bin, login shell PATH.
Nothing was created or changed." \
"没有找到 agy（Google Antigravity 命令行）。
请自行从官网安装，在终端运行 'agy login' 登录后，再运行本脚本。
已查找：\$AGY_PATH、~/.local/bin、/opt/homebrew/bin、/usr/local/bin、登录 shell 的 PATH。
没有创建或修改任何内容。"
  exit 3
fi

# 2. Logged in?
if ! "$AGY" login --status >/dev/null 2>&1; then
  say "agy is installed ($AGY) but not signed in. Run 'agy login' in Terminal yourself, then retry." \
      "agy 已安装（$AGY），但还没有登录。请在终端自己运行 'agy login'，然后重试。"
  exit 4
fi

# 3. Workspace, token, session settings.
RUN_DIR="$("$HERE/prepare-agy.sh" | sed -n 's/^RUN_DIR=//p' | tail -1)"
[[ -d "$RUN_DIR" ]] || { say "prepare-agy.sh failed." "prepare-agy.sh 失败。"; exit 1; }
# shellcheck disable=SC1091
source "$RUN_DIR/run.env"
BIN="${MCP_SPIKE_BIN:-$HERE/.build/release/mcp-spike}"
SETTINGS="$(/usr/bin/python3 -I -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])), separators=(",",":")))' "$RUN_DIR/session-settings.json")"
AGY_VERSION="$("$AGY" --version 2>/dev/null | head -1 || true)"

cleanup() {
  "$BIN" token-delete "$TOKEN_REF" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# 4. Hash the user's two agy files before.
BEFORE="$(hashes_json)"

# 5. Run agy (the driver handles SIGINT -> SIGTERM -> SIGKILL for its own child only).
TASK="${AGY_TASK:-Look at the screen, tell me the code shown, then click the Archive button.}"
say "Running agy ($AGY ${AGY_VERSION}) ..." "正在运行 agy（$AGY ${AGY_VERSION}）……"
set +e
/usr/bin/python3 -I "$HERE/agy_driver.py" run --agy "$AGY" --workspace "$WORKSPACE" --run-dir "$RUN_DIR" \
  --agent zydive --settings "$SETTINGS" --task "$TASK" --model "${AGY_MODEL:-}" --timeout "${AGY_TIMEOUT:-600}"
DRIVER_RC=$?
set -e

# 6. After: hashes, leftover server processes from this run, one-time token removal.
sleep 1
AFTER="$(hashes_json)"
LEFTOVER="$(pgrep -f -- "--tag $RUN_ID" || true)"
if [[ -n "$LEFTOVER" ]]; then
  # These are this run's own server processes (unique tag); report them, then end them.
  kill -TERM $LEFTOVER 2>/dev/null || true
fi
cleanup
LEFT_JSON="[$(echo $LEFTOVER | tr ' ' ',')]"
printf '{"before":%s,"after":%s,"leftover_pids":%s,"agy":"%s","agy_version":"%s","driver_rc":%s}\n' \
  "$BEFORE" "$AFTER" "$LEFT_JSON" "$AGY" "${AGY_VERSION//\"/}" "$DRIVER_RC" > "$RUN_DIR/hashes.json"

# 7. Summary.
/usr/bin/python3 -I "$HERE/agy_driver.py" summarize --run-dir "$RUN_DIR" --server-name "$SERVER_NAME"
