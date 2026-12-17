#!/usr/bin/python3
"""Drive the island spike and check it by window metadata only (no screenshots).

Checks: panel level and bounds match the computed frame, every state change
keeps the frontmost app, the panel becomes key only for the text field and
gives it back, and (with --fullscreen) the island stays on screen over a
full-screen Space.

Usage: ./verify.py [--app build/IslandSpike.app] [--fullscreen] [--lang zh]
Python 3.9 standard library only.
"""
import argparse
import json
import os
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))


def run_json(binary, *args):
    out = subprocess.run([binary, *args], capture_output=True, text=True, timeout=30).stdout
    return json.loads(out)


def read_events(path):
    events = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line.startswith("{"):
                try:
                    events.append(json.loads(line))
                except ValueError:
                    pass
    return events


def close(a, b, tol=1.0):
    return all(abs(a[k] - b[k]) <= tol for k in ("x", "y", "w", "h"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--app", default=os.path.join(HERE, "build", "IslandSpike.app"))
    ap.add_argument("--fullscreen", action="store_true", help="also enter a full-screen Space for a few seconds")
    ap.add_argument("--lang", default="en")
    a = ap.parse_args()
    binary = os.path.join(a.app, "Contents", "MacOS", "IslandSpike")
    os.makedirs(os.path.join(HERE, "out"), exist_ok=True)
    log_path = os.path.join(HERE, "out", "verify-run.log")

    results = []

    def check(name, ok, detail=None):
        results.append({"check": name, "ok": bool(ok), "detail": detail})

    probe = run_json(binary, "--probe")
    before = run_json(binary, "--windows", "0")["frontmost"]

    log = open(log_path, "w")
    proc = subprocess.Popen([binary, "--lang", a.lang], stdout=log, stderr=subprocess.STDOUT)
    try:
        time.sleep(1.5)

        def dump():
            subprocess.run([binary, "--send", "dump"], timeout=10)
            time.sleep(0.4)
            dumps = [e for e in read_events(log_path) if e.get("event") == "dump"]
            return dumps[-1] if dumps else None

        d = dump()
        check("app answered dump command", d is not None)
        if d is None:
            raise SystemExit(1)
        wins = run_json(binary, "--windows", str(proc.pid))
        panel = [w for w in wins["windows"] if w["number"] == d["windowNumber"]]
        check("panel window exists in CGWindowList", len(panel) == 1, d["windowNumber"])
        screen = next(s for s in probe["screens"] if s["displayID"] == d["displayID"])
        if panel:
            w = panel[0]
            check("panel layer = statusBar+1 (above menu bar)", w["layer"] == probe["panelLevel"], w["layer"])
            check("panel on screen", w["onscreen"], w["onscreen"])
            check("panel bounds match computed frame", close(w["bounds"], screen["panelFrameQuartz"]),
                  {"window": w["bounds"], "computed": screen["panelFrameQuartz"]})
        check("style matches screen (notch/capsule)", d["style"] == screen["style"], d["style"])
        check("frontmost unchanged after launch", wins["frontmost"]["bundleID"] == before["bundleID"],
              {"before": before, "after": wins["frontmost"]})
        check("app not active after launch", d["appActive"] is False)

        steps = [
            ("listening", False), ("acting", False), ("confirm", False), ("idle", False),
            ("input", False), ("focus-field", True), ("collapse", False),
        ]
        for cmd, expect_key in steps:
            subprocess.run([binary, "--send", cmd], timeout=10)
            time.sleep(0.7)
            d = dump()
            front = run_json(binary, "--windows", "0")["frontmost"]
            check("frontmost unchanged after '%s'" % cmd, front["bundleID"] == before["bundleID"], front)
            if expect_key:
                # A non-activating panel holding the keyboard reports NSApp.isActive,
                # but the system frontmost app (menu bar owner) must not change.
                results.append({"check": "info: NSApp.isActive while panel holds keyboard", "ok": True,
                                "detail": d["appActive"]})
            else:
                check("app not active after '%s'" % cmd, d["appActive"] is False)
            check("panel key=%s after '%s'" % (expect_key, cmd), d["isKey"] is expect_key, d["isKey"])
            state = d["state"]
            exp = screen["island"].get(state)
            if exp and d.get("islandFrameQuartz"):
                check("island frame for '%s' matches computed" % state, close(d["islandFrameQuartz"], exp["quartz"], 2.0),
                      {"live": d["islandFrameQuartz"], "computed": exp["quartz"]})
        check("pass-through: ignoresMouseEvents true while pointer is off the island",
              d["ignoresMouseEvents"] is True, "pointer position not controlled; true expected unless it rests on the island")

        if a.fullscreen:
            helper_log = os.path.join(HERE, "out", "verify-fullscreen.log")
            with open(helper_log, "w") as hl:
                helper = subprocess.Popen([binary, "--fs-helper", "4"], stdout=hl, stderr=subprocess.STDOUT)
            entered = False
            for _ in range(60):
                time.sleep(0.25)
                if any(e.get("event") == "fs-entered" for e in read_events(helper_log)):
                    entered = True
                    break
            check("helper entered full screen", entered)
            if entered:
                time.sleep(1.0)
                d = dump()
                wins = run_json(binary, "--windows", str(proc.pid))
                panel = [w for w in wins["windows"] if w["number"] == d["windowNumber"]]
                hw = run_json(binary, "--windows", str(helper.pid))["windows"]
                fs_num = [e for e in read_events(helper_log) if e.get("event") == "fs-entered"][-1]["windowNumber"]
                fs = [w for w in hw if w["number"] == fs_num and w["onscreen"]]
                check("island on screen over full-screen app", bool(panel) and panel[0]["onscreen"],
                      panel[0] if panel else None)
                check("island isOnActiveSpace in full-screen Space", d["onActiveSpace"] is True)
                check("helper window is full screen (on screen, layer 0, below the island)",
                      bool(fs) and fs[0]["layer"] == 0, {"helper": fs[:1], "screenQuartz": screen["frame"]})
                placed = [e for e in read_events(log_path) if e.get("event") == "placed" and e.get("reason") == "active-space"]
                check("island saw the Space change", bool(placed),
                      placed[-1].get("fullScreenLikely") if placed else None)
            helper.wait(timeout=30)
            time.sleep(1.0)
            d = dump()
            wins = run_json(binary, "--windows", str(proc.pid))
            panel = [w for w in wins["windows"] if w["number"] == d["windowNumber"]]
            check("island back on screen after leaving full screen", bool(panel) and panel[0]["onscreen"])
    finally:
        proc.send_signal(signal.SIGTERM)
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
        log.close()

    failed = [r for r in results if not r["ok"]]
    print(json.dumps({"passed": len(results) - len(failed), "failed": len(failed), "results": results}, indent=2))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
