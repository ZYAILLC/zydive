#!/bin/bash
# Creates the isolated agy workspace for one agy MCP spike run.
#
#   <base>/agy-workspace/.agents/mcp_config.json   server "zydive-<random>", ZYDIVE_TOKEN = Keychain reference
#   <base>/agy-workspace/.agents/agents/zydive.md  custom agent, excludeDefaultComponents: true
#   <base>/agy-runs/<run-id>/                       server logs, session settings, run.env
#
# <base> defaults to ~/Library/Application Support/zydive-dev (override: ZYDIVE_DEV_BASE).
# Nothing under ~/.gemini is read or written. The token secret lives only in the
# Keychain; files and output only ever contain its reference (kc:<uuid>).
#
# Options (environment):
#   AGY_AGENT_VARIANT   strict (default) | named-tools | defaults
#   AGY_TRUST_VIA_SETTINGS=1  also put the workspace in a session-only trustedWorkspaces
#   MCP_SPIKE_BIN       server binary (default: .build/release/mcp-spike, built if missing)
#   ZYDIVE_SPIKE_KEYCHAIN_SUFFIX  Keychain service suffix (tests use a per-run value);
#                       passed on to the server through mcp_config.json
#   ZYDIVE_LANG=zh-Hans Chinese messages
# Last stdout line: RUN_DIR=<path>
set -euo pipefail
umask 077

HERE="$(cd "$(dirname "$0")" && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
zh() { [[ "${ZYDIVE_LANG:-}" == zh* ]]; }
say() { if zh; then echo "$2" >&2; else echo "$1" >&2; fi; }

BASE="${ZYDIVE_DEV_BASE:-$HOME/Library/Application Support/zydive-dev}"
WS="$BASE/agy-workspace"
VARIANT="${AGY_AGENT_VARIANT:-strict}"
case "$VARIANT" in strict|named-tools|defaults) ;; *) say "Unknown AGY_AGENT_VARIANT: $VARIANT" "未知的 AGY_AGENT_VARIANT：$VARIANT"; exit 2;; esac

BIN="${MCP_SPIKE_BIN:-$HERE/.build/release/mcp-spike}"
if [[ ! -x "$BIN" ]]; then
  say "Building mcp-spike..." "正在构建 mcp-spike……"
  (cd "$HERE" && xcrun --sdk macosx swift build -c release >&2)
fi

rand_hex() { od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'; }
SERVER_NAME="zydive-$(rand_hex 3)"
RUN_ID="$(date +%Y%m%d-%H%M%S)-$(rand_hex 4)"
RUN_DIR="$BASE/agy-runs/$RUN_ID"
mkdir -p "$WS/.agents/agents" "$RUN_DIR"
chmod 700 "$BASE" "$WS" "$WS/.agents" "$WS/.agents/agents" "$BASE/agy-runs" "$RUN_DIR"

# Only our own generated files are replaced; nothing else in the workspace is touched.
rm -f "$WS/.agents/mcp_config.json" "$WS/.agents/agents/zydive.md"

# One-time token: secret in the Keychain, only the reference is captured here.
TOKEN_REF="$("$BIN" token-create --ttl 1800)"
[[ "$TOKEN_REF" == kc:* ]] || { say "Keychain token creation failed." "钥匙串令牌创建失败。"; exit 1; }

export WS RUN_DIR SERVER_NAME RUN_ID TOKEN_REF BIN VARIANT
export TRUST="${AGY_TRUST_VIA_SETTINGS:-0}"
/usr/bin/python3 -I - <<'PY'
import json, os, shlex
ws, rd, name, run_id = os.environ["WS"], os.environ["RUN_DIR"], os.environ["SERVER_NAME"], os.environ["RUN_ID"]
variant = os.environ["VARIANT"]

mcp = {"mcpServers": {name: {
    "command": os.environ["BIN"],
    "args": ["serve", "--tag", run_id],
    "env": {"ZYDIVE_TOKEN": os.environ["TOKEN_REF"], "ZYDIVE_SPIKE_RUN_DIR": rd},
    "enabledTools": ["zydive_look", "zydive_click"],
    # Eager: registered as native tools, so the agent needs neither call_mcp_tool
    # nor read access to the schema cache.
    "tools": {"zydive_look": {"eager": True}, "zydive_click": {"eager": True}},
    "timeoutSeconds": 60,
}}}
# The server must look the token up under the same Keychain service it was created in.
if os.environ.get("ZYDIVE_SPIKE_KEYCHAIN_SUFFIX"):
    mcp["mcpServers"][name]["env"]["ZYDIVE_SPIKE_KEYCHAIN_SUFFIX"] = os.environ["ZYDIVE_SPIKE_KEYCHAIN_SUFFIX"]
path = os.path.join(ws, ".agents", "mcp_config.json")
with open(path, "w") as f:
    json.dump(mcp, f, indent=2)
os.chmod(path, 0o600)

front = ["---", "name: zydive",
         "description: Operates the user's screen only through the ZyDive look and click tools.",
         "mainAgent: true", "subagent: false"]
if variant != "defaults":
    front.append("excludeDefaultComponents: true")
if variant == "named-tools":
    front += ["tools:", f"  - mcp_{name}_zydive_look", f"  - mcp_{name}_zydive_click"]
front.append("---")
body = """
# System Prompt

You are the ZyDive operator. You can see and operate the user's screen only through two tools:

- `zydive_look`: returns a screenshot (image) and a text table of UI elements.
- `zydive_click`: clicks a target, either `#N` from the latest element table or `x,y` in screenshot pixels.

Rules:

1. Always call `zydive_look` before anything else.
2. Some text, such as codes, appears only in the screenshot. Read it from the image.
   If you did not receive an image, say "I cannot see the image" instead of guessing.
3. Never use any other tool: no shell commands, no file access, no web access.
4. When the task is done, reply with one short line that includes what you read and what you clicked.
"""
path = os.path.join(ws, ".agents", "agents", "zydive.md")
with open(path, "w") as f:
    f.write("\n".join(front) + "\n" + body)
os.chmod(path, 0o600)

settings = {
    "permissions": {
        "allow": [f"mcp({name}/*)"],
        "deny": ["command(*)", "read_file(*)", "write_file(*)", "read_url(*)", "execute_url(*)"],
    },
    # Pin the non-auto mode so nothing is auto-approved by the auto-mode classifier.
    "agentMode": "",
    "toolPermission": "request-review",
}
if os.environ["TRUST"] == "1":
    settings["trustedWorkspaces"] = [ws]
with open(os.path.join(rd, "session-settings.json"), "w") as f:
    json.dump(settings, f, indent=2)

# Shell-quoted: the default base path contains a space ("Application Support").
values = {k: os.environ[k] for k in ("SERVER_NAME", "RUN_ID", "TOKEN_REF", "VARIANT")}
values.update(WORKSPACE=ws, TRUST_VIA_SETTINGS=os.environ["TRUST"])
with open(os.path.join(rd, "run.env"), "w") as f:
    for k, v in values.items():
        f.write(f"{k}={shlex.quote(v)}\n")
PY

say "Workspace ready: $WS (server $SERVER_NAME, agent variant $VARIANT)" \
    "工作区已就绪：$WS（服务 $SERVER_NAME，代理变体 $VARIANT）"
echo "RUN_DIR=$RUN_DIR"
