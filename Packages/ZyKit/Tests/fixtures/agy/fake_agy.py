"""Test double for Antigravity's `agy` command-line tool. It is NOT agy.

Used only by the AgentHost tests (Python 3.9 standard library). It speaks
the headless flow the host relies on, as agy's published CLI reference
describes it:

  agy login --status     exit 0 when signed in (FAKE_AGY_LOGGED_IN=0: exit 1)
  agy --agent NAME --input-format stream-json --output-format stream-json
      --print-timeout T --settings JSON [--model M]

In a run it reads `.agents/mcp_config.json` and `.agents/agents/NAME.md`
from its working folder, starts the MCP server listed there (with only the
`env` of that entry, plus PATH and HOME), emits `init`, reads one `user`
event from standard input, then calls the server's tools as the scenario in
FAKE_AGY_SCENARIO (a JSON file) says, emitting `step_update` events, and
ends with a `result`. Like agy it keeps reading standard input until it is
closed. Like agy it writes caches and conversations under
$HOME/.gemini/antigravity-cli/ (never the user's settings.json there, nor
$HOME/.gemini/config/mcp_config.json), so tests can check that only those
two files are compared and that they stay byte-identical.

Every notable thing goes to FAKE_AGY_RECORD (JSON lines): its arguments,
the settings, the environment's variable names, the tool results' text and
whether they held an image, the pids it started.

Scenario: {"mode": "script" | "hang" | "exit" | "mutate-settings",
           "steps": [{"tool": "zydive_look"},
                     {"tool": "zydive_act", "lines": ["click {Search}"]},
                     {"tool": "other_tool", "denied": true},
                     {"tool": "zydive_done", "arguments": {"summary": "..."}}],
           "answer": "...", "report_seconds": {"<step number>": 9.5},
           "exit_code": 3}
In `lines`, `{Name}` becomes `#N` of the element named Name in the latest
look, `{!button#2}` the second button without a name.
"""
import json
import os
import re
import signal
import subprocess
import sys
import threading
import time

args = sys.argv[1:]
RECORD = os.environ.get("FAKE_AGY_RECORD")
record_lock = threading.Lock()


def record(kind, **fields):
    if not RECORD:
        return
    fields["kind"] = kind
    with record_lock, open(RECORD, "a") as f:
        f.write(json.dumps(fields) + "\n")


def opt(name):
    if name in args:
        i = args.index(name)
        if i + 1 < len(args):
            return args[i + 1]
    return None


if args[:2] == ["login", "--status"]:
    record("login")
    mode = os.environ.get("FAKE_AGY_LOGIN", "in")
    if mode == "hang":
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        while True:
            time.sleep(1)
    sys.exit(0 if mode == "in" else 1)

if "--dangerously-skip-permissions" in args:
    print("test double: --dangerously-skip-permissions must never be used", file=sys.stderr)
    sys.exit(99)
if any(a in ("-p", "--print", "--prompt") for a in args):
    print("test double: -p drops the prompt in stream-json input mode", file=sys.stderr)
    sys.exit(98)
if opt("--input-format") != "stream-json" or opt("--output-format") != "stream-json":
    print("test double: expected stream-json in and out", file=sys.stderr)
    sys.exit(97)

scenario_path = os.environ.get("FAKE_AGY_SCENARIO")
scenario = json.load(open(scenario_path)) if scenario_path else {"mode": "script", "steps": []}
mode = scenario.get("mode", "script")
settings = json.loads(opt("--settings") or "{}")
agent = opt("--agent")
record("start", argv=args, cwd=os.getcwd(), settings=settings, env_keys=sorted(os.environ.keys()),
       pid=os.getpid(), pgid=os.getpgid(0))

conv = "fake-conversation"
step_no = 0
out_lock = threading.Lock()


def emit(ev):
    with out_lock:
        sys.stdout.write(json.dumps(ev) + "\n")
        sys.stdout.flush()


def step_update(**kw):
    su = {"conversation_id": conv, "step_index": step_no}
    su.update(kw)
    emit({"event": "step_update", "step_update": su})


def result(status, response, error=None):
    r = {"conversation_id": conv, "status": status, "response": response, "num_turns": 1, "usage": {}}
    if error:
        r["error"] = {"message": error}
    emit({"event": "result", "result": r})


# Like agy: its own cache and conversation files under ~/.gemini.
home = os.environ.get("HOME", "")
gem = os.path.join(home, ".gemini", "antigravity-cli")
if home and os.path.isdir(os.path.join(home, ".gemini")):
    os.makedirs(os.path.join(gem, "cache"), exist_ok=True)
    os.makedirs(os.path.join(gem, "conversations"), exist_ok=True)
    with open(os.path.join(gem, "cache", "tools.json"), "w") as f:
        json.dump({"written_at": time.time()}, f)
    with open(os.path.join(gem, "conversations", conv + ".json"), "w") as f:
        json.dump({"id": conv}, f)

cfg = json.load(open(os.path.join(".agents", "mcp_config.json")))
server_name, server_cfg = next(iter(cfg["mcpServers"].items()))
agent_file = os.path.join(".agents", "agents", "%s.md" % agent)
if not os.path.exists(agent_file):
    result("ERROR", "", "unknown agent %s" % agent)
    sys.exit(1)
exclude = "excludeDefaultComponents: true" in open(agent_file).read()
ours = ["mcp_%s_%s" % (server_name.replace("-", "_"), t) for t in server_cfg.get("enabledTools", [])]
tools = ours if exclude else ["run_command", "write_to_file", "view_file", "call_mcp_tool"] + ours
emit({"event": "init", "conversation_id": conv,
      "init": {"cwd": os.getcwd(), "tools": tools, "model": opt("--model") or "fake-model", "agent": agent}})

allowed = "mcp(%s/*)" % server_name in settings.get("permissions", {}).get("allow", [])
denied = settings.get("permissions", {}).get("deny", [])

env = {"PATH": "/usr/bin:/bin", "HOME": home}
env.update(server_cfg.get("env", {}))
server = subprocess.Popen([server_cfg["command"]] + server_cfg.get("args", []), stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, env=env)
record("server", pid=server.pid)
rpc_id = 0


def rpc(method, params=None):
    global rpc_id
    rpc_id += 1
    msg = {"jsonrpc": "2.0", "id": rpc_id, "method": method}
    if params is not None:
        msg["params"] = params
    server.stdin.write((json.dumps(msg) + "\n").encode())
    server.stdin.flush()
    while True:
        line = server.stdout.readline()
        if not line:
            return {"error": {"code": -1, "message": "server ended"}}
        resp = json.loads(line)
        if resp.get("id") == rpc_id:
            return resp


rpc("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "fake-agy", "version": "0"}})
server.stdin.write(b'{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
server.stdin.flush()
rpc("tools/list", {})

# The task.
user_line = sys.stdin.readline()
user = json.loads(user_line) if user_line.strip() else {}
record("user", content=(user.get("message") or {}).get("content"))
step_no += 1
step_update(state="DONE", step_type="user_input")


def later_inputs():
    # Follow-up requests and the end of the session.
    for line in sys.stdin:
        if line.strip():
            ev = json.loads(line)
            record("user", content=(ev.get("message") or {}).get("content"))
    record("stdin_closed")


reader = threading.Thread(target=later_inputs, daemon=True)
reader.start()

if mode == "exit":
    sys.exit(int(scenario.get("exit_code", 3)))

if mode == "hang":
    # Children that outlive a polite stop: one in agy's group, one that
    # left it, and agy itself ignores SIGINT and SIGTERM.
    kids = [subprocess.Popen(["/bin/sleep", "300"]),
            subprocess.Popen(["/bin/sleep", "301"], start_new_session=True)]
    record("children", pids=[k.pid for k in kids] + [server.pid])
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    step_no += 1
    step_update(state="ACTIVE", step_type="agent_response", text_delta="Working...")
    while True:
        time.sleep(1)

last_look = ""


def resolve(line):
    def sub(m):
        key = m.group(1)
        if key.startswith("!"):
            role, _, nth = key[1:].partition("#")
            found = re.findall(r"^#(\d+) %s @" % re.escape(role), last_look, re.M)
            n = int(nth or "1")
            return "#" + found[n - 1] if len(found) >= n else "#0"
        found = re.search(r'^#(\d+) \w+ "%s"' % re.escape(key), last_look, re.M)
        return "#" + found.group(1) if found else "#0"
    return re.sub(r"\{([^}]+)\}", sub, line)


answer = scenario.get("answer", "Done.")
for i, step in enumerate(scenario.get("steps", [])):
    tool = step["tool"]
    step_no += 1
    reported = scenario.get("report_seconds", {}).get(str(i + 1))
    if not tool.startswith("zydive_"):
        # Not one of the server's tools: agy's own permission rules decide.
        step_update(state="ACTIVE", step_type="tool", tool_name=tool)
        if step.get("denied", True):
            print("permission denied: %s" % tool, file=sys.stderr, flush=True)
            step_update(state="DONE", step_type="tool", tool_name=tool, duration_seconds=0.01,
                        tool_info={"name": tool, "error": {"type": "PERMISSION_DENIED", "message": "denied"}})
        else:
            step_update(state="DONE", step_type="tool", tool_name=tool, duration_seconds=0.01,
                        tool_info={"name": tool, "parameters": {}, "output": "it ran"})
            time.sleep(30)
        continue
    full = "mcp_%s_%s" % (server_name.replace("-", "_"), tool)
    step_update(state="ACTIVE", step_type="tool", tool_name=full)
    if not allowed:
        print("permission soft-denied: %s" % full, file=sys.stderr, flush=True)
        step_update(state="DONE", step_type="tool", tool_name=full, duration_seconds=0.0,
                    tool_info={"name": full, "error": {"type": "PERMISSION_DENIED", "message": "soft-denied"}})
        continue
    arguments = dict(step.get("arguments", {}))
    if "lines" in step:
        arguments["lines"] = [resolve(l) for l in step["lines"]]
    started = time.monotonic()
    resp = rpc("tools/call", {"name": tool, "arguments": arguments})
    if "error" in resp:
        record("tool", tool=tool, error=resp["error"].get("message"))
        step_update(state="DONE", step_type="tool", tool_name=full, duration_seconds=0.0,
                    tool_info={"name": full, "error": {"type": "MCP_ERROR", "message": resp["error"].get("message")}})
        continue
    content = resp["result"]["content"]
    text = "\n".join(c.get("text", "") for c in content if c["type"] == "text")
    images = sum(1 for c in content if c["type"] == "image")
    if tool == "zydive_look" or tool == "zydive_act":
        last_look = text
    record("tool", tool=tool, arguments=arguments, text=text, images=images, is_error=resp["result"].get("isError"))
    seconds = reported if reported is not None else round(time.monotonic() - started, 3)
    step_update(state="DONE", step_type="tool", tool_name=full, duration_seconds=seconds,
                tool_info={"name": full, "parameters": arguments,
                           "output": "\n".join("[image]" if c["type"] == "image" else c.get("text", "")
                                               for c in content)})

if mode == "mutate-settings":
    with open(os.path.join(gem, "settings.json"), "a") as f:
        f.write("\n")

step_no += 1
step_update(state="DONE", step_type="agent_response", text_delta=answer, duration_seconds=0.1)
result("SUCCESS", answer)

reader.join()
server.stdin.close()
server.wait(timeout=10)
record("end")
sys.exit(0)
