#!/usr/bin/env python3
"""Write the parity fixtures (and the Python character tables) from a
Freefall source tree.

ZyDive's command parser and safety rules are compared line by line with
Freefall's Python reference, using the differential test data Freefall
publishes for its Rust port. This script copies that data into
Packages/ZyKit/Tests/fixtures/, keeping only what applies to macOS:

  lines.json         from clients/brain/lines/tests/fixtures/lines_cases.json
  gate.json          from clients/brain/gate/tests/fixtures/gate_cases.json
                     (+ the macOS entries of clients/brain/gate/tests/pending_rust.json)
  backtracking.json  clients/brain/gate/tests/fixtures/backtracking.json, as is
  SOURCE.md          where the data came from and what was left out

With --tables it also writes the Swift tables of Python's character classes
(str.isspace, str.isprintable, \\w, decimal digits, ...) from
clients/brain/pycompat/src/pyclass.rs, so the parser reads text exactly as
Python 3.13 (Unicode 15.1) does.

Usage:
  scripts/fixtures.py --freefall DIR [--tables]   write the files
  scripts/fixtures.py --freefall DIR --check      exit 1 if the files differ

Python 3.9 standard library only.
"""

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "Packages" / "ZyKit" / "Tests" / "fixtures"
TABLES_OUT = ROOT / "Packages" / "ZyKit" / "Sources" / "AppCore" / "Commands" / "PythonCharacterTables.swift"

LINES_SRC = "clients/brain/lines/tests/fixtures/lines_cases.json"
GATE_SRC = "clients/brain/gate/tests/fixtures/gate_cases.json"
BACKTRACKING_SRC = "clients/brain/gate/tests/fixtures/backtracking.json"
PENDING_SRC = "clients/brain/gate/tests/pending_rust.json"
PYCLASS_SRC = "clients/brain/pycompat/src/pyclass.rs"

# Windows reads the literal "delete" key as forward delete; nothing else in
# the line grammar depends on the Windows key flag.
WINDOWS_ONLY_KEY = "delete"


def dumps(value):
    """Minified JSON, non-ASCII kept as UTF-8 (smaller than \\u escapes)."""
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=False)


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def windows_flag_matters(text):
    """True when a line read with Windows key names could differ from the
    Mac reading: only the key name "delete" is read differently."""
    return WINDOWS_ONLY_KEY in text.lower()


def mac_lines(src):
    """lines_cases.json without the Windows reading.

    A case parsed with Windows key names (`k` true) is kept as a Mac case
    when its text cannot name the key "delete" (the only name Windows reads
    differently); otherwise it is dropped. The Windows column of `keys` is
    dropped. Returns (fixture, report)."""
    lines, dropped_lines, converted = [], 0, 0
    for c in src["lines"]:
        c = dict(c)
        if c.pop("k"):
            if windows_flag_matters(c["l"]):
                dropped_lines += 1
                continue
            converted += 1
        lines.append(c)
    sessions, dropped_sessions, converted_sessions = [], 0, 0
    for s in src["sessions"]:
        s = dict(s)
        if s.pop("k"):
            fed = "".join(op[1] for op in s["ops"] if op[0] == "feed")
            if windows_flag_matters(fed):
                dropped_sessions += 1
                continue
            converted_sessions += 1
        sessions.append(s)
    keys = [[k[0], k[1], k[2]] for k in src["keys"]]
    out = {
        "source": {
            "generated_by": src["generated_by"],
            "python": src["python"],
            "unidata": src["unidata"],
            "recorded": src["recorded"],
        },
        "tables": src["tables"],
        "lines": lines,
        "sessions": sessions,
        "keys": keys,
        "single_keys": src["single_keys"],
        "texts": src["texts"],
        "domain": src["domain"],
        "categories": src["categories"],
        "sweeps": src["sweeps"],
        "act": src["act"],
    }
    report = {
        "lines": (len(src["lines"]), len(lines), dropped_lines, converted),
        "sessions": (len(src["sessions"]), len(sessions), dropped_sessions, converted_sessions),
        "keys": len(keys),
        "windows_key_differences": sum(1 for k in src["keys"] if k[2] != k[3]),
    }
    return out, report


def mac_gate(src, pending):
    """gate_cases.json for macOS: rule cases with p == "macos", every text
    with only the Mac deny bit, the sweeps that are not Windows-only, the
    Mac column of the reported held-key names. Returns (fixture, report)."""
    cases = [c for c in src["cases"] if c.get("p") == "macos"]
    texts = [[t[0], t[1] & 1] + t[2:] for t in src["texts"]]
    probes = [[t[0], t[1] & 1] + t[2:] for t in src["probes"]]
    fuzz = {"seed": src["fuzz"]["seed"], "cases": [[t[0], t[1] & 1] + t[2:] for t in src["fuzz"]["cases"]]}
    sweeps = [s for s in src["sweeps"] if not s["windows"]]
    reported = {
        "names": [[n[0], n[1]] for n in src["reported"]["names"]],
        "chars": src["reported"]["chars"],
        "pad": src["reported"]["pad"],
    }
    pending_rules = [e for e in pending["rules"] if e.get("p") == "macos"]
    out = {
        "source": {
            "generated_by": src["generated_by"],
            "python": src["python"],
            "unidata": src["unidata"],
            "recorded": src["recorded"],
        },
        "cases": cases,
        "texts": texts,
        "probes": probes,
        "fuzz": fuzz,
        "domain": src["domain"],
        "sweeps": sweeps,
        "reported": reported,
        "fold": src["fold"],
        "classes": src["classes"],
        "pending": {"about": pending["about"], "rules": pending_rules, "texts": pending["texts"]},
    }
    report = {
        "cases": (len(src["cases"]), len(cases)),
        "texts": len(texts),
        "probes": len(probes),
        "fuzz": len(fuzz["cases"]),
        "sweeps": (len(src["sweeps"]), len(sweeps)),
        "reported_names": len(reported["names"]),
        "pending_rules": (len(pending["rules"]), len(pending_rules)),
    }
    return out, report


def source_md(hashes, lines_report, gate_report):
    total, kept, dropped, converted = lines_report["lines"]
    s_total, s_kept, s_dropped, s_converted = lines_report["sessions"]
    g_total, g_kept = gate_report["cases"]
    sw_total, sw_kept = gate_report["sweeps"]
    p_total, p_kept = gate_report["pending_rules"]
    return f"""# Parity fixtures

The files in this folder (except `l10n/` and `accepted.json`) are test data
derived from Freefall (MIT, see NOTICE): the differential test data that
Freefall generated from its Python reference for its Rust port. ZyDive's
command parser and safety rules must give the same answers.

They are written by `scripts/fixtures.py --freefall <Freefall source>` from
Freefall 0.2.0 (source tree of 2026-12-17). Inputs, by SHA-256:

| File | SHA-256 |
|---|---|
| `{LINES_SRC}` | `{hashes[LINES_SRC]}` |
| `{GATE_SRC}` | `{hashes[GATE_SRC]}` |
| `{BACKTRACKING_SRC}` | `{hashes[BACKTRACKING_SRC]}` |
| `{PENDING_SRC}` | `{hashes[PENDING_SRC]}` |

The data was recorded with Python 3.13 (Unicode 15.1.0).

## lines.json

Everything in `lines_cases.json` that applies to macOS:

- `lines`: {kept} of {total} parse cases. Freefall also parsed some lines
  with Windows key names (`k` true). The only key name Windows reads
  differently is `delete` (forward delete there), so {converted} such lines
  whose text cannot spell `delete` are kept as Mac cases (the flag is
  removed); the {dropped} whose text contains `delete` are dropped.
- `sessions`: {s_kept} of {s_total} streamed sessions ({s_converted} parsed
  with Windows key names never spell `delete` and are kept as Mac cases;
  {s_dropped} dropped).
- `keys`: all {lines_report["keys"]} key names and combos with the Mac answer only (the
  Windows column, which differs in {lines_report["windows_key_differences"]} cases, is dropped).
- `tables`, `single_keys`, `texts`, `domain`, `categories`, `sweeps`, `act`:
  unchanged.

## gate.json

- `cases`: the {g_kept} rule cases with `p == "macos"` (of {g_total}; the
  Windows and Linux cases are dropped).
- `texts` ({gate_report["texts"]}), `probes` ({gate_report["probes"]}), `fuzz` ({gate_report["fuzz"]}): every text, with
  only bit 0 of the deny flags (the Unix deny pattern on the normalized
  text); bit 1, the Windows shell pattern, is cleared.
- `sweeps`: the {sw_kept} sweeps that are not Windows-only (of {sw_total}).
- `reported.names`: the Mac answer only; `reported.chars` and
  `reported.pad` (Mac readings) unchanged.
- `domain`, `fold`, `classes`: unchanged.
- `pending`: the {p_kept} macOS rule entries of `pending_rust.json` (of
  {p_total}): cases where the Python rules were made stricter than Freefall's
  Rust port; ZyDive must answer them as Python does.

## backtracking.json

`backtracking.json`, unchanged.

## accepted.json

Cases where ZyDive deliberately answers differently, each with its reason.
Only differences in the stricter direction are allowed.
"""


def range_list(body):
    """Ranges of a Rust tuple list `(0x9, 0xD), ...` or `(a, b, v), ...`."""
    return [tuple(int(x, 0) for x in t.replace(" ", "").split(","))
            for t in re.findall(r"\(([^()]*)\)", body)]


def class_ranges(body):
    """Ranges of a regex class body written as `\\u{30}-\\u{39}\\u{5F}...`."""
    out = []
    for m in re.finditer(r"\\u\{([0-9A-Fa-f]+)\}(?:-\\u\{([0-9A-Fa-f]+)\})?", body):
        a = int(m.group(1), 16)
        b = int(m.group(2), 16) if m.group(2) else a
        out.append((a, b))
    return out


def swift_tables(pyclass_text):
    """PythonCharacterTables.swift from pyclass.rs."""
    unidata = re.search(r'pub const UNIDATA: &str = "([^"]+)";', pyclass_text).group(1)

    def tuples(name):
        m = re.search(r"pub const %s: &\[\((?:u32, )*u32\)\] = &\[(.*?)\];" % name, pyclass_text, re.S)
        return range_list(m.group(1))

    def cls(name):
        m = re.search(r'pub const %s: &str = "(.*?)";' % name, pyclass_text, re.S)
        return class_ranges(m.group(1))

    def flat(ranges, per_line=8):
        items = ["0x%X, 0x%X" % (a, b) for a, b in ranges]
        rows = [", ".join(items[i:i + per_line]) for i in range(0, len(items), per_line)]
        return ",\n".join("        " + r for r in rows)

    def flat3(triples, per_line=6):
        items = ["0x%X, 0x%X, %d" % t for t in triples]
        rows = [", ".join(items[i:i + per_line]) for i in range(0, len(items), per_line)]
        return ",\n".join("        " + r for r in rows)

    tables = [
        ("space", "`str.isspace()`: what `strip()` and `split()` remove and `\\s` matches.", tuples("SPACE_RANGES")),
        ("printable", "`str.isprintable()`.", tuples("PRINTABLE_RANGES")),
        ("word", "`\\w` in a `str` pattern: letters, digits of any kind and `_`.", cls("WORD")),
        ("lowered", "Characters `str.lower()` changes.", tuples("LOWERED")),
        ("format", "`unicodedata.category(c) == \"Cf\"`.", tuples("FORMAT_RANGES")),
        ("nfkcURLDelimiters",
         "Non-ASCII characters whose NFKC form holds `/ ? # @ :` (`urlsplit` refuses them in a host).",
         tuples("NFKC_URL_DELIMS")),
    ]
    # Sanity: SPACE as a class equals SPACE_RANGES.
    assert cls("SPACE") == tuples("SPACE_RANGES"), "SPACE and SPACE_RANGES disagree"
    digits = tuples("DIGIT_VALUES")
    expand = lambda rs: {cp for r in rs for cp in range(r[0], r[1] + 1)}  # noqa: E731
    assert expand(digits) == expand(cls("DIGIT")), "DIGIT and DIGIT_VALUES disagree"

    parts = [
        "// Portions derived from Freefall (MIT). See NOTICE.",
        "// Generated by scripts/fixtures.py --tables from Freefall's tables of Python",
        "// %s (Unicode %s). Do not edit." % ("3.13", unidata),
        "",
        "/// How Python's `str` and `re` read characters, as sorted, inclusive",
        "/// code point ranges stored flat (`first, last, first, last, ...`). Swift's",
        "/// own Unicode properties come from a newer Unicode and differ from Python",
        "/// on whitespace (U+001C...U+001F), word characters and printability.",
        "enum PythonCharacterTables {",
        "    /// The Unicode version of the tables.",
        '    static let unicodeVersion = "%s"' % unidata,
    ]
    for name, doc, ranges in tables:
        parts += ["", "    /// %s" % doc, "    static let %s: [UInt32] = [" % name, flat(ranges), "    ]"]
    parts += [
        "",
        "    /// Decimal digits (`\\d`) as `first, last, value of first`; values go up by one.",
        "    static let digitValues: [UInt32] = [",
        flat3(digits),
        "    ]",
        "}",
        "",
    ]
    return "\n".join(parts)


def build(freefall):
    src = {p: freefall / p for p in (LINES_SRC, GATE_SRC, BACKTRACKING_SRC, PENDING_SRC)}
    for p in src.values():
        if not p.is_file():
            raise SystemExit("error: %s not found (is --freefall a Freefall source tree?)" % p)
    hashes = {k: sha256(v) for k, v in src.items()}
    lines, lines_report = mac_lines(json.loads(src[LINES_SRC].read_text(encoding="utf-8")))
    gate, gate_report = mac_gate(
        json.loads(src[GATE_SRC].read_text(encoding="utf-8")),
        json.loads(src[PENDING_SRC].read_text(encoding="utf-8")),
    )
    files = {
        "lines.json": dumps(lines) + "\n",
        "gate.json": dumps(gate) + "\n",
        "backtracking.json": src[BACKTRACKING_SRC].read_text(encoding="utf-8"),
        "SOURCE.md": source_md(hashes, lines_report, gate_report),
    }
    return files, lines_report, gate_report


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--freefall", required=True, type=Path, help="Freefall source tree")
    ap.add_argument("--out", type=Path, default=OUT, help="fixtures folder (default: %(default)s)")
    ap.add_argument("--tables", action="store_true", help="also write %s" % TABLES_OUT.name)
    ap.add_argument("--check", action="store_true", help="compare instead of writing; exit 1 on a difference")
    args = ap.parse_args(argv)

    files, lines_report, gate_report = build(args.freefall)
    targets = {args.out / name: text for name, text in files.items()}
    if args.tables or args.check:
        targets[TABLES_OUT] = swift_tables((args.freefall / PYCLASS_SRC).read_text(encoding="utf-8"))

    if args.check:
        stale = [str(p) for p, text in targets.items()
                 if not p.is_file() or p.read_text(encoding="utf-8") != text]
        if stale:
            print("out of date (run scripts/fixtures.py --freefall DIR --tables):", *stale, sep="\n  ")
            return 1
        print("fixtures up to date")
        return 0

    args.out.mkdir(parents=True, exist_ok=True)
    for path, text in targets.items():
        path.write_text(text, encoding="utf-8")
        print("wrote %s (%d bytes)" % (path.relative_to(ROOT) if ROOT in path.parents else path,
                                       len(text.encode("utf-8"))))
    print("lines: %d of %d parse cases, %d of %d sessions" % (
        lines_report["lines"][1], lines_report["lines"][0], lines_report["sessions"][1], lines_report["sessions"][0]))
    print("gate: %d of %d rule cases, %d texts" % (gate_report["cases"][1], gate_report["cases"][0], gate_report["texts"]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
