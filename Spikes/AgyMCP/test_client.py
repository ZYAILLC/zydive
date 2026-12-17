#!/usr/bin/env python3
"""Stdlib-only MCP client test for the mcp-spike server.

Launches the server over stdio, runs the legacy (initialize) and modern
(2026-07-28, per-request _meta) flows, validates JSON-RPC shapes, decodes and
fully verifies the returned PNG, checks error handling and cancellation, and
measures per-call latency.

Usage: python3 -I test_client.py [--bin PATH] [--out DIR] [--iterations N]
Exit code 0 when every check passes.
"""
import argparse
import base64
import json
import os
import queue
import statistics
import struct
import subprocess
import sys
import tempfile
import threading
import time
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
MODERN = "2026-07-28"
META = {
    "io.modelcontextprotocol/protocolVersion": MODERN,
    "io.modelcontextprotocol/clientInfo": {"name": "zydive-test-client", "version": "0.0.1"},
    "io.modelcontextprotocol/clientCapabilities": {},
}

CHECKS = []  # (name, ok, detail)


def check(name, ok, detail=""):
    CHECKS.append((name, bool(ok), str(detail)[:300]))
    mark = "PASS" if ok else "FAIL"
    print(f"[{mark}] {name}" + (f"  ({detail})" if detail and not ok else ""), flush=True)
    return ok


class Server:
    def __init__(self, binary, run_dir, extra_env=None, allow_no_token=True):
        env = {k: v for k, v in os.environ.items() if k not in ("ZYDIVE_TOKEN",)}
        env["ZYDIVE_SPIKE_RUN_DIR"] = run_dir
        if allow_no_token:
            env["ZYDIVE_SPIKE_ALLOW_NO_TOKEN"] = "1"
        else:
            env.pop("ZYDIVE_SPIKE_ALLOW_NO_TOKEN", None)
        env.update(extra_env or {})
        self.run_dir = run_dir
        self.t_spawn = time.monotonic()
        self.proc = subprocess.Popen([binary, "serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, env=env)
        self.q = queue.Queue()
        self.bad_stdout = []
        self.stderr = []
        threading.Thread(target=self._read_out, daemon=True).start()
        threading.Thread(target=self._read_err, daemon=True).start()
        self.next_id = 100

    def _read_out(self):
        for raw in self.proc.stdout:
            line = raw.decode("utf-8", "replace").rstrip("\n")
            try:
                self.q.put((time.monotonic(), json.loads(line)))
            except ValueError:
                self.bad_stdout.append(line[:200])

    def _read_err(self):
        for raw in self.proc.stderr:
            self.stderr.append(raw.decode("utf-8", "replace"))

    def send(self, obj):
        self.send_raw(json.dumps(obj, separators=(",", ":")).encode())

    def send_raw(self, data):
        self.proc.stdin.write(data + b"\n")
        self.proc.stdin.flush()

    def recv(self, timeout=5.0):
        try:
            return self.q.get(timeout=timeout)
        except queue.Empty:
            return None, None

    def request(self, method, params=None, rid=None, timeout=10.0):
        if rid is None:
            rid = self.next_id
            self.next_id += 1
        msg = {"jsonrpc": "2.0", "id": rid, "method": method}
        if params is not None:
            msg["params"] = params
        t0 = time.monotonic()
        self.send(msg)
        while True:
            t, resp = self.recv(timeout)
            if resp is None:
                return None, None
            if resp.get("id") == rid:
                return resp, (t - t0) * 1000.0

    def close(self, timeout=3.0):
        try:
            self.proc.stdin.close()
        except Exception:
            pass
        try:
            return self.proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            return None


def valid_response(resp, rid):
    if not isinstance(resp, dict) or resp.get("jsonrpc") != "2.0" or resp.get("id") != rid:
        return False
    has_r, has_e = "result" in resp, "error" in resp
    if has_r == has_e:
        return False
    if has_e:
        e = resp["error"]
        return isinstance(e, dict) and isinstance(e.get("code"), int) and isinstance(e.get("message"), str)
    return isinstance(resp["result"], dict)


def error_code(resp):
    return (resp or {}).get("error", {}).get("code")


def verify_png(b64):
    """Strict base64 decode + full PNG structural check (signature, CRCs, IHDR, IDAT size, IEND)."""
    raw = base64.b64decode(b64, validate=True)
    if raw[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("bad signature")
    pos, chunks = 8, []
    while pos < len(raw):
        (length,) = struct.unpack(">I", raw[pos:pos + 4])
        ctype = raw[pos + 4:pos + 8]
        data = raw[pos + 8:pos + 8 + length]
        (crc,) = struct.unpack(">I", raw[pos + 8 + length:pos + 12 + length])
        if zlib.crc32(ctype + data) & 0xFFFFFFFF != crc:
            raise ValueError(f"CRC mismatch in {ctype!r}")
        chunks.append((ctype, data))
        pos += 12 + length
    if chunks[0][0] != b"IHDR" or chunks[-1][0] != b"IEND":
        raise ValueError("IHDR/IEND order")
    w, h, depth, ctype, _comp, _filt, interlace = struct.unpack(">IIBBBBB", chunks[0][1])
    channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[ctype]
    if depth != 8 or interlace != 0:
        raise ValueError(f"unexpected depth={depth} interlace={interlace}")
    pixels = zlib.decompress(b"".join(d for t, d in chunks if t == b"IDAT"))
    if len(pixels) != h * (1 + w * channels):
        raise ValueError("IDAT size mismatch")
    return {"width": w, "height": h, "bytes": len(raw), "color_type": ctype}


def read_jsonl(path):
    out = []
    if os.path.exists(path):
        with open(path) as f:
            for line in f:
                line = line.strip()
                if line:
                    out.append(json.loads(line))
    return out


def last_event(run_dir, name):
    ev = [e for e in read_jsonl(os.path.join(run_dir, "results.jsonl")) if e.get("event") == name]
    return ev[-1] if ev else None


def pct(values, p):
    s = sorted(values)
    if not s:
        return None
    k = max(0, min(len(s) - 1, int(round(p / 100.0 * (len(s) - 1)))))
    return s[k]


def stats(values):
    if not values:
        return {}
    return {"n": len(values), "median_ms": round(statistics.median(values), 2),
            "p95_ms": round(pct(values, 95), 2), "max_ms": round(max(values), 2),
            "min_ms": round(min(values), 2)}


def legacy_flow(binary, base):
    run = os.path.join(base, "legacy")
    s = Server(binary, run)
    resp, ms = s.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                                        "clientInfo": {"name": "zydive-test-client", "version": "0.0.1"}}, rid=1)
    cold_ms = (time.monotonic() - s.t_spawn) * 1000.0
    ok = valid_response(resp, 1) and resp["result"].get("protocolVersion") == "2025-11-25"
    check("legacy: initialize negotiates 2025-11-25", ok, resp)
    check("legacy: initialize result has tools capability + serverInfo",
          ok and "tools" in resp["result"].get("capabilities", {}) and resp["result"].get("serverInfo", {}).get("name"))

    s.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
    _, extra = s.recv(0.3)
    check("legacy: notifications/initialized gets no response", extra is None, extra)

    resp, _ = s.request("ping", rid="p-1")
    check("legacy: ping returns empty result", valid_response(resp, "p-1") and resp["result"] == {}, resp)

    resp, _ = s.request("tools/list", {}, rid=2)
    tools = (resp or {}).get("result", {}).get("tools", [])
    names = sorted(t.get("name") for t in tools)
    check("legacy: tools/list returns zydive_look + zydive_click", valid_response(resp, 2) and names == ["zydive_click", "zydive_look"], names)
    check("legacy: every tool has description + object inputSchema",
          all(isinstance(t.get("description"), str) and t.get("inputSchema", {}).get("type") == "object" for t in tools))

    resp, _ = s.request("tools/call", {"name": "zydive_look", "arguments": {}}, rid=3)
    content = (resp or {}).get("result", {}).get("content", [])
    img = next((c for c in content if c.get("type") == "image"), None)
    txt = "\n".join(c.get("text", "") for c in content if c.get("type") == "text")
    check("legacy: look returns image + text content", valid_response(resp, 3) and img and img.get("mimeType") == "image/png" and txt, [c.get("type") for c in content])
    try:
        info = verify_png(img["data"]) if img else None
        check("legacy: image base64 decodes to a valid 1280x800 PNG", info and info["width"] == 1280 and info["height"] == 800, info)
    except Exception as e:  # noqa: BLE001
        check("legacy: image base64 decodes to a valid 1280x800 PNG", False, e)
    look = last_event(run, "look")
    code = look and look.get("code")
    check("results.jsonl logs the random 6-char code for the look", code and len(code) == 6, look)
    stripped = json.dumps({**resp["result"], "content": [c for c in content if c.get("type") != "image"]}) if resp else ""
    check("code is NOT in any text content (only visible in the image)", code and code not in stripped and code not in txt)

    state = json.load(open(os.path.join(run, "screen-state.json")))
    archive = next(e for e in state["elements"] if e["label"] == "Archive")
    resp, _ = s.request("tools/call", {"name": "zydive_click", "arguments": {"target": f"#{archive['index']}"}}, rid=4)
    click = last_event(run, "click")
    check("legacy: click #N (Archive) recorded and resolved", valid_response(resp, 4) and not resp["result"].get("isError")
          and click and click.get("resolved_label") == "Archive", click)
    cx, cy = archive["x"] + archive["w"] // 2, archive["y"] + archive["h"] // 2
    resp, _ = s.request("tools/call", {"name": "zydive_click", "arguments": {"target": f"{cx},{cy}"}}, rid=5)
    click = last_event(run, "click")
    check("legacy: click x,y resolves to the Archive button", valid_response(resp, 5) and click and click.get("resolved_label") == "Archive", click)

    resp, _ = s.request("tools/call", {"name": "zydive_click", "arguments": {"target": "#99"}}, rid=6)
    check("click #99 -> tool error (isError: true)", valid_response(resp, 6) and resp["result"].get("isError") is True, resp)
    resp, _ = s.request("tools/call", {"name": "zydive_click", "arguments": {}}, rid=7)
    check("click without target -> tool error", valid_response(resp, 7) and resp["result"].get("isError") is True, resp)
    resp, _ = s.request("tools/call", {"name": "zydive_click", "arguments": {"target": "5000,10"}}, rid=8)
    check("click outside screenshot -> tool error", valid_response(resp, 8) and resp["result"].get("isError") is True, resp)
    resp, _ = s.request("tools/call", {"name": "run_command", "arguments": {}}, rid=9)
    check("unknown tool -> JSON-RPC -32602", valid_response(resp, 9) and error_code(resp) == -32602, resp)
    resp, _ = s.request("resources/list", {}, rid=10)
    check("unknown method -> -32601", valid_response(resp, 10) and error_code(resp) == -32601, resp)
    resp, _ = s.request("tools/call", [1, 2], rid=11)
    check("non-object params -> -32602", valid_response(resp, 11) and error_code(resp) == -32602, resp)
    resp, _ = s.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}}, rid=12)
    check("second initialize -> -32600", valid_response(resp, 12) and error_code(resp) == -32600, resp)

    s.send_raw(b'{"jsonrpc":"2.0","id":13,"method":')
    _, resp = s.recv(2)
    check("malformed JSON -> -32700 with id null", resp and resp.get("id") is None and error_code(resp) == -32700, resp)
    s.send([{"jsonrpc": "2.0", "id": 14, "method": "ping"}])
    _, resp = s.recv(2)
    check("batch array -> -32600", resp and error_code(resp) == -32600, resp)
    s.send({"jsonrpc": "2.0", "id": None, "method": "ping"})
    _, resp = s.recv(2)
    check("null id -> -32600", resp and error_code(resp) == -32600, resp)
    s.send({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": 999, "reason": "unknown"}})
    _, resp = s.recv(0.3)
    check("cancel of unknown id is ignored (no response)", resp is None, resp)

    rc = s.close()
    check("server exits 0 when stdin closes", rc == 0, rc)
    check("server stdout contained only valid JSON-RPC lines", not s.bad_stdout, s.bad_stdout)
    calls = read_jsonl(os.path.join(run, "calls.jsonl"))
    check("calls.jsonl has per-call timestamps and a shutdown event",
          calls and all("ts" in c and "t_ms" in c for c in calls) and any(c.get("event") == "shutdown" for c in calls))
    big = [len(json.dumps(c)) for c in calls + read_jsonl(os.path.join(run, "results.jsonl")) if len(json.dumps(c)) > 2048]
    check("logs never contain image bytes (all lines < 2 KB)", not big, big)
    return cold_ms


def negotiation(binary, base):
    s = Server(binary, os.path.join(base, "nego1"))
    resp, _ = s.request("tools/list", {}, rid=1)
    check("request before initialize and without _meta -> -32602", valid_response(resp, 1) and error_code(resp) == -32602, resp)
    resp, _ = s.request("initialize", {"protocolVersion": "1999-01-01", "capabilities": {}}, rid=2)
    check("initialize with unknown version -> server offers 2025-11-25",
          valid_response(resp, 2) and resp["result"].get("protocolVersion") == "2025-11-25", resp)
    s.close()
    s = Server(binary, os.path.join(base, "nego2"))
    resp, _ = s.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}}, rid=1)
    check("initialize with 2025-06-18 -> echoed", valid_response(resp, 1) and resp["result"].get("protocolVersion") == "2025-06-18", resp)
    s.close()


def modern_flow(binary, base):
    run = os.path.join(base, "modern")
    s = Server(binary, run)
    resp, _ = s.request("server/discover", {"_meta": META}, rid="d-1")
    r = (resp or {}).get("result", {})
    check("modern: server/discover lists 2026-07-28 + legacy versions",
          valid_response(resp, "d-1") and MODERN in r.get("supportedVersions", []) and "2025-11-25" in r.get("supportedVersions", []), r)
    check("modern: discover has resultType, ttlMs, cacheScope, serverInfo",
          r.get("resultType") == "complete" and isinstance(r.get("ttlMs"), int) and r.get("cacheScope") in ("public", "private")
          and r.get("_meta", {}).get("io.modelcontextprotocol/serverInfo", {}).get("name"), r)
    resp, _ = s.request("tools/list", {"_meta": META}, rid=1)
    r = (resp or {}).get("result", {})
    check("modern: tools/list has resultType + ttlMs + cacheScope + 2 tools",
          r.get("resultType") == "complete" and "ttlMs" in r and "cacheScope" in r and len(r.get("tools", [])) == 2, r.keys())
    resp, _ = s.request("tools/call", {"name": "zydive_look", "arguments": {}, "_meta": META}, rid=2)
    r = (resp or {}).get("result", {})
    img = next((c for c in r.get("content", []) if c.get("type") == "image"), None)
    try:
        ok = r.get("resultType") == "complete" and img and verify_png(img["data"])["width"] == 1280
    except Exception as e:  # noqa: BLE001
        ok = False
    check("modern: tools/call look returns resultType complete + valid PNG", ok)
    bad = dict(META, **{"io.modelcontextprotocol/protocolVersion": "1900-01-01"})
    resp, _ = s.request("tools/list", {"_meta": bad}, rid=3)
    data = (resp or {}).get("error", {}).get("data", {})
    check("modern: unsupported version -> -32022 with supported/requested",
          error_code(resp) == -32022 and MODERN in data.get("supported", []) and data.get("requested") == "1900-01-01", resp)
    nocaps = {"io.modelcontextprotocol/protocolVersion": MODERN}
    resp, _ = s.request("tools/list", {"_meta": nocaps}, rid=4)
    check("modern: missing clientCapabilities -> -32602", error_code(resp) == -32602, resp)
    resp, _ = s.request("ping", {"_meta": META}, rid=5)
    check("modern: ping (removed in 2026-07-28) -> -32601", error_code(resp) == -32601, resp)
    s.close()


def cancellation(binary, base):
    run = os.path.join(base, "cancel")
    s = Server(binary, run, {"ZYDIVE_SPIKE_LOOK_DELAY_MS": "1500"})
    s.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}}, rid=1)
    s.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
    s.send({"jsonrpc": "2.0", "id": 50, "method": "tools/call", "params": {"name": "zydive_look", "arguments": {}}})
    time.sleep(0.2)
    resp, ms = s.request("ping", rid=51)
    check("ping is answered while a tool call is in flight", valid_response(resp, 51) and ms < 500, ms)
    s.send({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": 50, "reason": "test"}})
    deadline = time.monotonic() + 2.5
    got = None
    while time.monotonic() < deadline:
        _, m = s.recv(0.2)
        if m and m.get("id") == 50:
            got = m
            break
    check("cancelled tools/call gets no response", got is None, got)
    calls = read_jsonl(os.path.join(run, "calls.jsonl"))
    check("server logged the suppressed cancelled call", any(c.get("kind") == "suppressed_cancelled" for c in calls))
    check("cancelled look produced no screenshot", last_event(run, "look") is None)
    resp, _ = s.request("ping", rid=52)
    check("server still healthy after cancellation", valid_response(resp, 52))
    s.close()


def auth(binary, base):
    ref = subprocess.run([binary, "token-create", "--ttl", "120"], capture_output=True, text=True)
    if ref.returncode != 0:
        check("keychain: token-create works (needs an unlocked login keychain)", False, ref.stderr)
        return
    token_ref = ref.stdout.strip()
    try:
        check("keychain: token-create prints only a kc:<uuid> reference", token_ref.startswith("kc:") and len(token_ref) == 39)
        for label, envv, expect_ok in (("valid keychain token", token_ref, True),
                                       ("unknown token reference", "kc:00000000-0000-0000-0000-000000000000", False),
                                       ("raw non-reference token", "not-a-reference", False),
                                       ("no token (no test bypass)", None, False)):
            run = os.path.join(base, "auth-" + label.split()[0])
            extra = {"ZYDIVE_TOKEN": envv} if envv else {}
            s = Server(binary, run, extra, allow_no_token=False)
            s.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}}, rid=1)
            resp, _ = s.request("tools/call", {"name": "zydive_look", "arguments": {}}, rid=2)
            is_err = (resp or {}).get("result", {}).get("isError")
            check(f"auth: {label} -> {'allowed' if expect_ok else 'tool error'}", (is_err is False) if expect_ok else (is_err is True), resp and str(resp)[:150])
            s.close()
    finally:
        subprocess.run([binary, "token-delete", token_ref], capture_output=True)
        after = subprocess.run([binary, "token-check", token_ref], capture_output=True, text=True)
        check("keychain: token deleted after use (one-time)", after.returncode != 0, after.stdout)
        service = KC_BASE_SERVICE + "." + os.environ["ZYDIVE_SPIKE_KEYCHAIN_SUFFIX"]
        left = subprocess.run(["/usr/bin/security", "find-generic-password", "-s", service], capture_output=True)
        check("keychain: no tokens left under this run's service", left.returncode != 0)


def latency(binary, base, iterations):
    run = os.path.join(base, "latency")
    cold = []
    for _ in range(5):
        s = Server(binary, os.path.join(base, "cold"))
        _, _ = s.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}}, rid=1)
        cold.append((time.monotonic() - s.t_spawn) * 1000.0)
        s.close()
    s = Server(binary, run)
    s.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}}, rid=1)
    s.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
    look_ms, click_ms, list_ms, sizes = [], [], [], []
    for i in range(iterations):
        resp, ms = s.request("tools/call", {"name": "zydive_look", "arguments": {}})
        look_ms.append(ms)
        img = next(c for c in resp["result"]["content"] if c["type"] == "image")
        sizes.append(len(img["data"]))
        _, ms = s.request("tools/call", {"name": "zydive_click", "arguments": {"target": "#2"}})
        click_ms.append(ms)
        _, ms = s.request("tools/list", {})
        list_ms.append(ms)
    s.close()
    render = [e["render_ms"] for e in read_jsonl(os.path.join(run, "results.jsonl")) if e.get("event") == "look"]
    server_look = [c["latency_ms"] for c in read_jsonl(os.path.join(run, "calls.jsonl"))
                   if c.get("kind") == "result" and c.get("tool") == "zydive_look"]
    return {
        "cold_start_spawn_to_initialize": stats(cold),
        "look_roundtrip_client": stats(look_ms),
        "look_server_side": stats(server_look),
        "look_png_render_only": stats(render),
        "click_roundtrip_client": stats(click_ms),
        "tools_list_roundtrip_client": stats(list_ms),
        "look_base64_bytes": sizes[0] if sizes else None,
    }


KC_BASE_SERVICE = "ai.zydive.spike.agy-session"


def main():
    # Per-run Keychain service (inherited by every server and token command this
    # script starts), so concurrent test runs never share or delete each other's tokens.
    suffix = f"test-client-{os.getpid()}-{os.urandom(4).hex()}"
    os.environ["ZYDIVE_SPIKE_KEYCHAIN_SUFFIX"] = suffix
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(HERE, ".build", "release", "mcp-spike"))
    ap.add_argument("--out", default=None, help="directory for run logs (default: new temp dir)")
    ap.add_argument("--iterations", type=int, default=30)
    a = ap.parse_args()
    if not os.access(a.bin, os.X_OK):
        print(f"server binary not found: {a.bin}\nBuild it first: swift build -c release", file=sys.stderr)
        return 2
    base = a.out or tempfile.mkdtemp(prefix="zydive-mcp-test-")
    os.makedirs(base, exist_ok=True)
    print(f"run logs: {base}")
    legacy_flow(a.bin, base)
    negotiation(a.bin, base)
    modern_flow(a.bin, base)
    cancellation(a.bin, base)
    auth(a.bin, base)
    lat = latency(a.bin, base, a.iterations)
    passed = sum(1 for _, ok, _ in CHECKS if ok)
    report = {"passed": passed, "total": len(CHECKS), "latency": lat,
              "failures": [{"name": n, "detail": d} for n, ok, d in CHECKS if not ok]}
    with open(os.path.join(base, "test-report.json"), "w") as f:
        json.dump(report, f, indent=2)
    print("\nLatency (ms):")
    for k, v in lat.items():
        print(f"  {k}: {v}")
    print(f"\n{passed}/{len(CHECKS)} checks passed. Report: {os.path.join(base, 'test-report.json')}")
    return 0 if passed == len(CHECKS) else 1


if __name__ == "__main__":
    sys.exit(main())
