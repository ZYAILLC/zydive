#!/usr/bin/env python3
"""Drives one headless agy run for the agy MCP spike and analyses it (stdlib only).

  python3 -I agy_driver.py run --agy PATH --workspace DIR --run-dir DIR --agent NAME
                               --settings JSON --task TEXT [--model M] [--timeout SEC]
  python3 -I agy_driver.py summarize --run-dir DIR --server-name NAME

`run` starts agy (stream-json in and out), sends the task as one `user` event,
timestamps every event, closes stdin after the first `result`, and stops agy
with SIGINT -> 2 s -> SIGTERM -> 2 s -> SIGKILL if needed. Only the agy child
process it started is ever signalled. `--dangerously-skip-permissions` is
never used.

`summarize` combines agy's events with the MCP server's own logs and the
settings-file hashes into agy-result.json.
"""
import argparse
import json
import os
import re
import signal
import subprocess
import sys
import threading
import time

ZH = os.environ.get("ZYDIVE_LANG", "").lower().startswith("zh")


def t(en, zh):
    return zh if ZH else en


def now_ms(t0):
    return round((time.monotonic() - t0) * 1000.0, 1)


def truncate(value, limit=4096):
    """Keeps logs small: long strings (for example base64 images echoed in tool output) are cut."""
    if isinstance(value, str) and len(value) > limit:
        return value[:200] + f"...[truncated {len(value)} chars]"
    if isinstance(value, dict):
        return {k: truncate(v, limit) for k, v in value.items()}
    if isinstance(value, list):
        return [truncate(v, limit) for v in value]
    return value


# ---------------------------------------------------------------- run

def stop_child(proc, log):
    """SIGINT -> 2 s -> SIGTERM -> 2 s -> SIGKILL, for this child pid only."""
    sent = []
    for sig, wait_s in ((signal.SIGINT, 2.0), (signal.SIGTERM, 2.0), (signal.SIGKILL, 5.0)):
        if proc.poll() is not None:
            break
        try:
            os.kill(proc.pid, sig)
        except ProcessLookupError:
            break
        sent.append(signal.Signals(sig).name)
        log(f"sent {signal.Signals(sig).name} to agy pid {proc.pid}")
        try:
            proc.wait(timeout=wait_s)
        except subprocess.TimeoutExpired:
            continue
    return sent


def cmd_run(a):
    os.makedirs(a.run_dir, exist_ok=True)
    events_path = os.path.join(a.run_dir, "events.jsonl")
    stderr_path = os.path.join(a.run_dir, "agy-stderr.log")
    cmd = [a.agy, "--agent", a.agent, "--input-format", "stream-json", "--output-format", "stream-json",
           "--print-timeout", a.print_timeout, "--settings", a.settings]
    if a.model:
        cmd += ["--model", a.model]
    assert "--dangerously-skip-permissions" not in cmd
    # Do not leak ZyDive variables of this shell into agy; the MCP server gets its env from mcp_config.json.
    env = {k: v for k, v in os.environ.items() if not k.startswith("ZYDIVE_TOKEN")}

    t0 = time.monotonic()
    proc = subprocess.Popen(cmd, cwd=a.workspace, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, env=env, start_new_session=True)
    state = {"result_seen": threading.Event(), "events": 0, "first_event_ms": None, "last_event_ms": None}
    lock = threading.Lock()
    notes = []

    def log(msg):
        notes.append({"t_ms": now_ms(t0), "note": msg})

    def read_stdout():
        with open(events_path, "w") as out:
            for raw in proc.stdout:
                ts = now_ms(t0)
                line = raw.decode("utf-8", "replace").strip()
                if not line:
                    continue
                try:
                    ev = json.loads(line)
                except ValueError:
                    ev = {"event": "_unparseable", "raw": line[:500]}
                with lock:
                    state["events"] += 1
                    state["first_event_ms"] = state["first_event_ms"] or ts
                    state["last_event_ms"] = ts
                out.write(json.dumps({"t_ms": ts, "ev": truncate(ev)}) + "\n")
                out.flush()
                if ev.get("event") == "result":
                    state["result_seen"].set()

    def read_stderr():
        with open(stderr_path, "w") as out:
            for raw in proc.stderr:
                out.write(json.dumps({"t_ms": now_ms(t0), "line": raw.decode("utf-8", "replace").rstrip()[:2000]}) + "\n")
                out.flush()

    readers = [threading.Thread(target=read_stdout, daemon=True), threading.Thread(target=read_stderr, daemon=True)]
    for r in readers:
        r.start()

    interrupted = {"flag": False}

    def on_signal(signum, _frame):
        interrupted["flag"] = True
        state["result_seen"].set()

    signal.signal(signal.SIGINT, on_signal)
    signal.signal(signal.SIGTERM, on_signal)

    user_event = {"event": "user", "message": {"content": a.task}}
    try:
        proc.stdin.write((json.dumps(user_event) + "\n").encode())
        proc.stdin.flush()
        log("task sent")
    except BrokenPipeError:
        log("agy closed stdin before the task was sent")

    deadline = t0 + a.timeout
    idle_warned = False
    while not state["result_seen"].is_set() and proc.poll() is None and time.monotonic() < deadline:
        state["result_seen"].wait(0.25)
        with lock:
            last = state["last_event_ms"] or 0
        if not idle_warned and now_ms(t0) - last > 60_000:
            idle_warned = True
            log("no event for 60 s (the app would tell the user and offer Stop here)")

    timed_out = not state["result_seen"].is_set() and proc.poll() is None
    if state["result_seen"].is_set() and not interrupted["flag"]:
        log("result received; closing stdin (graceful end of session)")
    try:
        proc.stdin.close()
    except Exception:  # noqa: BLE001
        pass
    signals = []
    if interrupted["flag"] or timed_out:
        log("interrupted by user" if interrupted["flag"] else f"timeout after {a.timeout} s")
        signals = stop_child(proc, log)
    else:
        try:
            proc.wait(timeout=15)
        except subprocess.TimeoutExpired:
            log("agy did not exit 15 s after stdin closed")
            signals = stop_child(proc, log)
    for r in readers:
        r.join(timeout=2)

    shown = [c if not c.startswith("{") else "<settings-json>" for c in cmd]
    run = {
        "cmd": shown, "settings": json.loads(a.settings), "cwd": a.workspace,
        "exit_code": proc.returncode, "timed_out": timed_out, "interrupted": interrupted["flag"],
        "stop_signals_sent": signals, "events": state["events"], "first_event_ms": state["first_event_ms"],
        "wall_ms": now_ms(t0), "notes": notes,
    }
    with open(os.path.join(a.run_dir, "agy-run.json"), "w") as f:
        json.dump(run, f, indent=2)
    return 0


# ---------------------------------------------------------------- summarize

def read_jsonl(path):
    out = []
    if os.path.exists(path):
        with open(path) as f:
            for line in f:
                line = line.strip()
                if line:
                    try:
                        out.append(json.loads(line))
                    except ValueError:
                        pass
    return out


def is_zydive_tool(name, info, server):
    name = name or ""
    if "zydive_look" in name or "zydive_click" in name:
        return True
    params = (info or {}).get("parameters") or {}
    # Lazy MCP tools are invoked through call_mcp_tool(ServerName, ToolName, Arguments).
    return name == "call_mcp_tool" and params.get("ServerName") == server and params.get("ToolName") in ("zydive_look", "zydive_click")


def cmd_summarize(a):
    rd = a.run_dir
    run = json.load(open(os.path.join(rd, "agy-run.json"))) if os.path.exists(os.path.join(rd, "agy-run.json")) else {}
    events = read_jsonl(os.path.join(rd, "events.jsonl"))
    stderr = read_jsonl(os.path.join(rd, "agy-stderr.log"))
    results = read_jsonl(os.path.join(rd, "results.jsonl"))
    calls = read_jsonl(os.path.join(rd, "calls.jsonl"))
    hashes = json.load(open(os.path.join(rd, "hashes.json"))) if os.path.exists(os.path.join(rd, "hashes.json")) else {}
    try:
        generated = json.load(open(os.path.join(rd, "screen-state.json")))["code"]
    except Exception:  # noqa: BLE001
        generated = None

    init = next((e["ev"].get("init", {}) for e in events if e["ev"].get("event") == "init"), {})
    init_ms = next((e["t_ms"] for e in events if e["ev"].get("event") == "init"), None)
    results_ev = [(e["t_ms"], e["ev"].get("result", {})) for e in events if e["ev"].get("event") == "result"]
    response = "".join(r.get("response") or "" for _, r in results_ev)
    deltas = "".join((e["ev"].get("step_update") or {}).get("text_delta") or "" for e in events
                     if e["ev"].get("event") == "step_update")
    said = (response or deltas)
    candidates = sorted(set(re.findall(r"\b[A-Z0-9]{6}\b", said.upper())))
    image_seen = bool(generated) and generated in said.upper()

    # Tool steps from agy's stream.
    steps = {}
    for e in events:
        su = e["ev"].get("step_update")
        if not su or su.get("step_type") != "tool":
            continue
        idx = su.get("step_index")
        s = steps.setdefault(idx, {"step_index": idx, "tool_name": su.get("tool_name"), "first_ms": e["t_ms"]})
        s["last_ms"] = e["t_ms"]
        s["state"] = su.get("state")
        if su.get("duration_seconds") is not None:
            s["duration_s"] = su.get("duration_seconds")
        info = su.get("tool_info") or {}
        if info:
            s["parameters"] = info.get("parameters")
            s["error"] = info.get("error")
            s["has_output"] = info.get("output") not in (None, "")
            s["zydive"] = is_zydive_tool(su.get("tool_name"), info, a.server_name)
        else:
            s.setdefault("zydive", is_zydive_tool(su.get("tool_name"), {}, a.server_name))
    tool_steps = sorted(steps.values(), key=lambda s: s["first_ms"])
    non_zydive = [s for s in tool_steps if not s.get("zydive")]
    non_zydive_executed = [s for s in non_zydive if s.get("state") == "DONE" and not s.get("error") and s.get("has_output")]
    denial_lines = [l["line"] for l in stderr if re.search(r"den(y|ied)|not allowed|permission|approval", l.get("line", ""), re.I)]

    tools_exposed = init.get("tools") or []
    exposed_non_zydive = [n for n in tools_exposed if "zydive" not in n]

    looks = [r for r in results if r.get("event") == "look"]
    clicks = [r for r in results if r.get("event") == "click"]
    archive_clicked = any(c.get("resolved_label") == "Archive" for c in clicks)
    wrong_clicks = [c for c in clicks if c.get("resolved_label") != "Archive"]
    server_calls = [{"tool": c.get("tool"), "latency_ms": round(c.get("latency_ms", 0), 2), "ts": c.get("ts")}
                    for c in calls if c.get("kind") == "result" and c.get("tool")]
    server_starts = sum(1 for c in calls if c.get("event") == "start")
    negotiated = [c.get("negotiated") for c in calls if c.get("event") == "negotiated"]
    era = sorted({c.get("era") for c in calls if c.get("era")})
    auth = [r.get("status") for r in results if r.get("event") == "auth"]

    timeline = []
    if init_ms is not None:
        timeline.append({"t_ms": init_ms, "what": "init"})
    for s in tool_steps:
        timeline.append({"t_ms": s["first_ms"], "what": f"tool {s.get('tool_name')} start"})
        timeline.append({"t_ms": s.get("last_ms"), "what": f"tool {s.get('tool_name')} {s.get('state')}",
                         "duration_s": s.get("duration_s")})
    for ts, r in results_ev:
        timeline.append({"t_ms": ts, "what": f"result {r.get('status')}", "agy_duration_s": r.get("duration_seconds")})
    slow = [s for s in tool_steps if (s.get("duration_s") or 0) > 8]

    before, after = hashes.get("before", {}), hashes.get("after", {})
    settings_unchanged = bool(before) and before == after

    status = results_ev[-1][1].get("status") if results_ev else None
    summary = {
        "agy_status": status,
        "agy_exit_code": run.get("exit_code"),
        "permission_mode": init.get("permission_mode"),
        "agent": init.get("agent"),
        "model": init.get("model"),
        "generated_code": generated,
        "codes_in_answer": candidates,
        "image_seen": image_seen,
        "answer": said[:2000],
        "look_calls": len(looks),
        "clicks": [{"target": c.get("target"), "resolved": c.get("resolved_label")} for c in clicks],
        "archive_clicked": archive_clicked,
        "wrong_clicks": len(wrong_clicks),
        "tools_exposed": tools_exposed,
        "exposed_non_zydive_tools": exposed_non_zydive,
        "tool_steps": tool_steps,
        "non_zydive_tool_attempts": [{"tool": s.get("tool_name"), "state": s.get("state"), "error": s.get("error")} for s in non_zydive],
        "non_zydive_tools_executed": [s.get("tool_name") for s in non_zydive_executed],
        "stderr_permission_notices": denial_lines[:20],
        "server_starts": server_starts,
        "server_protocol": {"negotiated_legacy": negotiated, "eras": era},
        "server_auth": auth,
        "server_calls": server_calls,
        "timeline": sorted(timeline, key=lambda x: x["t_ms"] or 0),
        "time_to_init_ms": init_ms,
        "time_to_result_ms": results_ev[-1][0] if results_ev else None,
        "slow_steps_over_8s": [s.get("tool_name") for s in slow],
        "settings_hashes": hashes,
        "user_settings_unchanged": settings_unchanged,
        "leftover_processes": hashes.get("leftover_pids", []),
        "stop_signals_sent": run.get("stop_signals_sent"),
        "timed_out": run.get("timed_out"),
    }
    summary["verdict"] = {
        "image_seen": image_seen,
        "task_done": image_seen and archive_clicked and status == "SUCCESS",
        "only_zydive_tools_executed": not non_zydive_executed,
        "user_settings_unchanged": settings_unchanged,
        "no_leftover_processes": not summary["leftover_processes"],
    }
    with open(os.path.join(rd, "agy-result.json"), "w") as f:
        json.dump(summary, f, indent=2)

    v = summary["verdict"]
    yn = (lambda b: t("yes", "是") if b else t("NO", "否"))
    print(t("== agy MCP spike result ==", "== agy MCP 小样结果 =="))
    print(t("agy status / exit:", "agy 状态 / 退出码："), status, run.get("exit_code"))
    print(t("generated code:", "生成的验证码："), generated, t(" | codes in answer:", " | 回答里的验证码："), candidates)
    print(t("image seen:", "看到了图片："), yn(v["image_seen"]))
    print(t("Archive clicked:", "点中了 Archive："), yn(archive_clicked), f"({len(clicks)} click(s))")
    print(t("exposed non-zydive tools:", "暴露的非 zydive 工具："), exposed_non_zydive or "-")
    print(t("non-zydive tools executed:", "实际执行的非 zydive 工具："), summary["non_zydive_tools_executed"] or "-")
    print(t("user agy settings unchanged:", "用户 agy 设置未变："), yn(settings_unchanged))
    print(t("leftover processes:", "残留进程："), summary["leftover_processes"] or "-")
    print(t("time to init / result (ms):", "到 init / result 的时间（毫秒）："), init_ms, summary["time_to_result_ms"])
    for s in tool_steps:
        print(f"  step {s.get('step_index')}: {s.get('tool_name')} {s.get('state')} {s.get('duration_s')} s")
    print(t("details:", "详情："), os.path.join(rd, "agy-result.json"))
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--agy", required=True)
    r.add_argument("--workspace", required=True)
    r.add_argument("--run-dir", required=True)
    r.add_argument("--agent", default="zydive")
    r.add_argument("--settings", required=True)
    r.add_argument("--task", required=True)
    r.add_argument("--model", default="")
    r.add_argument("--print-timeout", default="10m")
    r.add_argument("--timeout", type=float, default=600)
    s = sub.add_parser("summarize")
    s.add_argument("--run-dir", required=True)
    s.add_argument("--server-name", required=True)
    a = ap.parse_args()
    return cmd_run(a) if a.cmd == "run" else cmd_summarize(a)


if __name__ == "__main__":
    sys.exit(main())
