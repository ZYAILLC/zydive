English | [简体中文](README-zh.md)

# agy MCP spike: agy + ZyDive MCP tools

Checks three things about running ZyDive tasks through the Google Antigravity CLI (`agy`):

1. Does the model behind `agy` see screenshots returned as MCP `image` content?
2. Can permissions be limited to the ZyDive tools only?
3. Are the user's own `agy` settings left untouched?

Nothing here captures the real screen or clicks anything. The "screen" is a synthetic
image drawn offscreen with CoreGraphics. Clicks are only recorded.

## Contents

| File | What it is |
|---|---|
| `Sources/mcp-spike/` | Minimal MCP server over stdio (newline-delimited JSON-RPC, no SDK). Tools: `zydive_look`, `zydive_click`. |
| `test_client.py` | Stdlib-only MCP client test: handshake, tools, PNG check, errors, cancellation, Keychain token, latency. |
| `prepare-agy.sh` | Creates the isolated agy workspace and a one-time token. |
| `run-agy.sh` | Runs `agy` headless on the test task and writes `agy-result.json`. |
| `agy_driver.py` | Starts and stops `agy`, records stream-json events, analyses the run. |
| `tests/selftest.sh`, `tests/fake_agy.py` | Tests the script logic with a fake `agy` (a test double, not agy). |

## The MCP server

Protocol support:

- **2026-07-28 (current):** no handshake. Each request carries
  `_meta["io.modelcontextprotocol/protocolVersion"]` and `clientCapabilities`.
  `server/discover`, `resultType`, `ttlMs`/`cacheScope`, error `-32022` for unknown versions.
- **2025-11-25, 2025-06-18, 2025-03-26, 2024-11-05:** `initialize` handshake with version
  negotiation, then `ping`.
- Both: `tools/list`, `tools/call`, `notifications/cancelled` (a cancelled call gets no response),
  and standard JSON-RPC errors (`-32700`, `-32600`, `-32601`, `-32602`).

Tools:

- `zydive_look`: returns a 1280x800 PNG as an `image` content block, plus a text block with the
  element table. The PNG shows a random 6-character code. The table leaves the code out, so a
  model can only report it if it saw the image. The code is written to `results.jsonl`.
- `zydive_click {target: "#N" | "x,y"}`: resolves the target against the fake screen and records it.

Logs go to `$ZYDIVE_SPIKE_RUN_DIR` (default `~/Library/Application Support/zydive-dev/mcp-spike-runs/…`):
`calls.jsonl` (every message with timestamps and latency), `results.jsonl` (codes and clicks), and
`screen-state.json`. Image bytes and tokens are never logged.

**Token.** `ZYDIVE_TOKEN` holds a Keychain reference (`kc:<uuid>`), not the secret. The secret is
created and read only by `mcp-spike` (`token-create`, `token-check`, `token-delete`). `run-agy.sh`
deletes it when the run ends. Without a valid token, `tools/call` returns a tool error.
`ZYDIVE_SPIKE_ALLOW_NO_TOKEN=1` turns the check off, but only when `ZYDIVE_TOKEN` is unset. The tests use it.
Tokens use the Keychain service `ai.zydive.spike.agy-session`. `ZYDIVE_SPIKE_KEYCHAIN_SUFFIX` appends a
suffix to it; the tests set a per-run suffix so concurrent runs never see each other's tokens.

## Run

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun --sdk macosx swift build -c release          # zero warnings expected
/usr/bin/python3 -I test_client.py                 # MCP server tests + latency
bash tests/selftest.sh                             # script tests with the fake agy
./run-agy.sh --hash-only                           # SHA-256 of the two agy files, nothing else
```

The real run needs `agy` installed and signed in. Install and sign in yourself; the scripts never do
either:

```bash
./run-agy.sh                                       # exit 3 if agy is missing, 4 if not signed in
AGY_AGENT_VARIANT=named-tools ./run-agy.sh         # agent lists the two MCP tools explicitly
AGY_AGENT_VARIANT=defaults ./run-agy.sh            # no excludeDefaultComponents (permission rules only)
AGY_TRUST_VIA_SETTINGS=1 ./run-agy.sh              # session-only trustedWorkspaces for the workspace
AGY_MODEL=<slug> ./run-agy.sh                      # see `agy models`
```

`run-agy.sh` does the following:

1. Finds `agy` (`$AGY_PATH`, `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, then the login shell's
   `PATH`) and checks `agy login --status`.
2. Runs `prepare-agy.sh`. This writes `.agents/mcp_config.json` (server `zydive-<random>`, eager tools,
   `enabledTools`) and `.agents/agents/zydive.md` (`excludeDefaultComponents: true`) under
   `~/Library/Application Support/zydive-dev/agy-workspace/`.
3. Hashes `~/.gemini/antigravity-cli/settings.json` and `~/.gemini/config/mcp_config.json`.
   These two files are the only things under `~/.gemini` it touches, and it only reads them to hash them.
4. Runs `agy --agent zydive --input-format stream-json --output-format stream-json --print-timeout 10m
   --settings '<json>'`. Settings: allow `mcp(zydive-<random>/*)`; deny `command(*)`, `read_file(*)`,
   `write_file(*)`, `read_url(*)`, `execute_url(*)`; `agentMode: ""`. The task is sent on stdin as a
   `user` event. In stream-json input mode the docs say a `-p` prompt is dropped, so `-p` is not used.
   `--dangerously-skip-permissions` is never used.
5. Closes stdin after the first `result` event. On timeout or Ctrl-C it stops its own `agy` child:
   SIGINT, then SIGTERM after 2 s, then SIGKILL after another 2 s.
6. Hashes the two files again, reports and ends any leftover server processes from this run, and
   deletes the token.
7. Writes `agy-runs/<run-id>/agy-result.json`. It records whether the answer contains the generated
   code (`image_seen`), the clicks, per-step timings, the tools that were exposed, attempted and
   executed, the stderr permission notices, and whether the settings files are unchanged.

Messages are in English by default. Set `ZYDIVE_LANG=zh-Hans` for Simplified Chinese.
