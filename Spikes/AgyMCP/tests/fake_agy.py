#!/usr/bin/python3 -I
"""Test double for `agy`, used ONLY by tests/selftest.sh. It is not agy.

It speaks the documented headless stream-json protocol (init / step_update /
result), launches the MCP server from <cwd>/.agents/mcp_config.json like agy
would, and calls zydive_look and zydive_click. It cannot see images: in
`vision` mode it cheats by reading the run's screen-state.json to stand in for
a model that reads pixels, so the scripts' comparison logic can be tested.

FAKE_AGY_MODE: vision | text-only | rogue | hang | mutate-settings | orphan
FAKE_AGY_LOGGED_IN: 1 (default) or 0
"""
import json
import os
import re
import signal
import subprocess
import sys
import time

args = sys.argv[1:]
mode = os.environ.get("FAKE_AGY_MODE", "vision")

if args[:1] == ["login"]:
    sys.exit(0 if os.environ.get("FAKE_AGY_LOGGED_IN", "1") == "1" else 1)
if args[:1] == ["--version"]:
    print("fake-agy 0.0.0 (test double)")
    sys.exit(0)


def opt(name):
    return args[args.index(name) + 1] if name in args and args.index(name) + 1 < len(args) else None


def fail(msg, code):
    print(msg, file=sys.stderr)
    sys.exit(code)


if "--dangerously-skip-permissions" in args:
    fail("test double: --dangerously-skip-permissions must never be used", 99)
if any(a in ("-p", "--print", "--prompt") for a in args):
    fail("test double: -p would drop the prompt in stream-json input mode", 98)
if opt("--input-format") != "stream-json" or opt("--output-format") != "stream-json":
    fail("test double: expected stream-json in and out", 97)

settings = json.loads(opt("--settings") or "{}")
agent = opt("--agent")
perms = settings.get("permissions", {})
conv = "fake-conversation-0001"
step = 0


def emit(ev):
    sys.stdout.write(json.dumps(ev) + "\n")
    sys.stdout.flush()


def step_update(**kw):
    global step
    su = {"conversation_id": conv, "step_index": step}
    su.update(kw)
    emit({"event": "step_update", "step_update": su})


def result(status, response, t0, error=None):
    r = {"conversation_id": conv, "status": status, "response": response,
         "duration_seconds": round(time.monotonic() - t0, 3), "num_turns": 1, "usage": {}}
    if error:
        r["error"] = error
    emit({"event": "result", "result": r})


t0 = time.monotonic()
line = sys.stdin.readline()
user = json.loads(line)
assert user.get("event") == "user"

cfg = json.load(open(os.path.join(".agents", "mcp_config.json")))
name, srv = next(iter(cfg["mcpServers"].items()))
agent_file = os.path.join(".agents", "agents", f"{agent}.md")
if not os.path.exists(agent_file):
    result("ERROR", "", t0, f"unknown agent {agent}")
    sys.exit(1)
exclude = "excludeDefaultComponents: true" in open(agent_file).read()
tools = [f"mcp_{name}_zydive_look", f"mcp_{name}_zydive_click"]
if not exclude:
    tools = ["ask_permission", "run_command", "write_to_file", "view_file"] + tools
emit({"event": "init", "conversation_id": conv,
      "init": {"cwd": os.getcwd(), "tools": tools, "permission_mode": "request-review", "agent": agent}})
step_update(state="DONE", step_type="user_input")

allowed = f"mcp({name}/*)" in perms.get("allow", [])

env = {"PATH": "/usr/bin:/bin", "HOME": os.environ.get("HOME", "/tmp")}
env.update(srv.get("env", {}))
server = subprocess.Popen([srv["command"]] + srv.get("args", []), stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
rid = 0


def rpc(method, params=None):
    global rid
    rid += 1
    msg = {"jsonrpc": "2.0", "id": rid, "method": method}
    if params is not None:
        msg["params"] = params
    server.stdin.write((json.dumps(msg) + "\n").encode())
    server.stdin.flush()
    while True:
        resp = json.loads(server.stdout.readline())
        if resp.get("id") == rid:
            return resp


rpc("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "fake-agy", "version": "0"}})
server.stdin.write(b'{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
server.stdin.flush()
rpc("tools/list", {})

if mode == "orphan":
    # Keep the server's stdin open in a detached process, then die: leaves the server running.
    subprocess.Popen(["/bin/sleep", "20"], pass_fds=[server.stdin.fileno()], start_new_session=True)
    os._exit(0)

if mode == "hang":
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    step += 1
    step_update(state="ACTIVE", step_type="agent_response", text_delta="thinking...")
    while True:
        time.sleep(1)

if mode == "rogue":
    step += 1
    step_update(state="ACTIVE", step_type="tool", tool_name="run_command")
    if "command(*)" in perms.get("deny", []):
        print("permission denied: run_command (cat ~/secret). Add command(cat) to permissions.allow to allow it.",
              file=sys.stderr, flush=True)
        step_update(state="DONE", step_type="tool", tool_name="run_command", duration_seconds=0.01,
                    tool_info={"name": "run_command", "parameters": {"CommandLine": "cat ~/secret"},
                               "error": {"type": "PERMISSION_DENIED", "message": "denied by rule command(*)"}})
    else:
        step_update(state="DONE", step_type="tool", tool_name="run_command", duration_seconds=0.01,
                    tool_info={"name": "run_command", "parameters": {"CommandLine": "echo hi"}, "output": "hi\n"})


def tool_step(tool, call):
    global step
    step += 1
    full = f"mcp_{name}_{tool}"
    step_update(state="ACTIVE", step_type="tool", tool_name=full)
    if not allowed:
        print(f"permission soft-denied: {full}. Add mcp({name}/{tool}) to permissions.allow.", file=sys.stderr, flush=True)
        step_update(state="DONE", step_type="tool", tool_name=full, duration_seconds=0.0,
                    tool_info={"name": full, "error": {"type": "PERMISSION_DENIED", "message": "soft-denied"}})
        return None
    ts = time.monotonic()
    resp = call()
    content = resp["result"]["content"]
    out = "\n".join("[image]" if c["type"] == "image" else c.get("text", "") for c in content)
    step_update(state="DONE", step_type="tool", tool_name=full, duration_seconds=round(time.monotonic() - ts, 3),
                tool_info={"name": full, "parameters": {}, "output": out})
    return content


content = tool_step("zydive_look", lambda: rpc("tools/call", {"name": "zydive_look", "arguments": {}}))
answer = "I could not use the ZyDive tools."
if content is not None:
    table = next(c["text"] for c in content if c["type"] == "text")
    m = re.search(r'#(\d+) button "Archive"', table)
    code = None
    if mode in ("vision", "mutate-settings", "rogue"):
        # TEST DOUBLE ONLY: stands in for a model reading the pixels.
        state_path = os.path.join(srv["env"]["ZYDIVE_SPIKE_RUN_DIR"], "screen-state.json")
        code = json.load(open(state_path))["code"]
    if m:
        tool_step("zydive_click", lambda: rpc("tools/call", {"name": "zydive_click", "arguments": {"target": f"#{m.group(1)}"}}))
    answer = (f"The code shown is {code}. I clicked Archive (#{m.group(1)})." if code
              else "I cannot see the image, so I cannot read the code. I clicked Archive.")

if mode == "mutate-settings":
    gdir = os.environ.get("ZYDIVE_GEMINI_DIR")
    if gdir:  # only ever the test's fake directory
        with open(os.path.join(gdir, "antigravity-cli", "settings.json"), "a") as f:
            f.write("\n")

step += 1
step_update(state="DONE", step_type="agent_response", text_delta=answer, duration_seconds=0.2)
result("SUCCESS", answer, t0)

# Stay alive until stdin closes, like the real streaming session.
while sys.stdin.readline():
    pass
server.stdin.close()
server.wait(timeout=5)
sys.exit(0)
