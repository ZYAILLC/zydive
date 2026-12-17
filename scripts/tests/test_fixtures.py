"""Tests for scripts/fixtures.py. Run: python3 -m unittest discover -s scripts/tests"""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import fixtures  # noqa: E402


def lines_source(lines, sessions, keys):
    return {
        "generated_by": "gen", "python": "3.13", "unidata": "15.1.0", "recorded": {},
        "tables": [], "lines": lines, "sessions": sessions, "keys": keys, "single_keys": {}, "texts": [],
        "domain": [], "categories": "", "sweeps": [], "act": {},
    }


class MacLinesTests(unittest.TestCase):
    def test_windows_key_cases_are_kept_unless_they_can_spell_delete(self):
        src = lines_source(
            lines=[
                {"l": "press cmd+t", "k": False, "o": 1},
                {"l": "press cmd+t", "k": True, "o": 1},
                {"l": "press DELETE", "k": True, "o": 2},
                {"l": "hold Delete", "k": False, "o": 3},
            ],
            sessions=[
                {"k": True, "ops": [["feed", "press del"], ["feed", "ete\n"], ["flush"]]},
                {"k": True, "ops": [["feed", "press return\n"], ["flush"]]},
            ],
            keys=[["key", "delete", "delete", "forwarddelete"], ["combo", "cmd+t", ["cmd", "t"], ["cmd", "t"]]],
        )
        out, report = fixtures.mac_lines(src)
        self.assertEqual([c["l"] for c in out["lines"]], ["press cmd+t", "press cmd+t", "hold Delete"])
        self.assertTrue(all("k" not in c for c in out["lines"]))
        self.assertEqual(report["lines"], (4, 3, 1, 1))
        # The session that spells "delete" across two feeds is dropped.
        self.assertEqual(len(out["sessions"]), 1)
        self.assertEqual(report["sessions"], (2, 1, 1, 1))
        self.assertEqual(out["keys"], [["key", "delete", "delete"], ["combo", "cmd+t", ["cmd", "t"]]])
        self.assertEqual(report["windows_key_differences"], 1)


class MacGateTests(unittest.TestCase):
    def test_only_macos_cases_and_the_mac_deny_bit_are_kept(self):
        src = {
            "generated_by": "gen", "python": "3.13", "unidata": "15.1.0", "recorded": {},
            "cases": [{"p": "macos", "c": 1}, {"p": "windows", "c": 2}, {"p": "linux", "c": 3}],
            "texts": [["a", 3], ["b", 2, "b2"]], "probes": [["p", 1]],
            "fuzz": {"seed": 7, "cases": [["f", 2]]}, "domain": [[0, 1]],
            "sweeps": [{"windows": False, "t": 1}, {"windows": True, "t": 2}],
            "reported": {"names": [["ctrl", "control", "control"], ["x", "x"]], "chars": [], "pad": ""},
            "fold": {}, "classes": {},
        }
        pending = {"about": "x", "rules": [{"p": "macos"}, {"p": "windows"}], "texts": []}
        out, report = fixtures.mac_gate(src, pending)
        self.assertEqual(out["cases"], [{"p": "macos", "c": 1}])
        self.assertEqual(out["texts"], [["a", 1], ["b", 0, "b2"]])
        self.assertEqual(out["fuzz"]["cases"], [["f", 0]])
        self.assertEqual(out["sweeps"], [{"windows": False, "t": 1}])
        self.assertEqual(out["reported"]["names"], [["ctrl", "control"], ["x", "x"]])
        self.assertEqual(out["pending"]["rules"], [{"p": "macos"}])
        self.assertEqual(report["cases"], (3, 1))


class TablesTests(unittest.TestCase):
    PYCLASS = '''pub const UNIDATA: &str = "15.1.0";
pub const WORD: &str = "\\u{30}-\\u{39}\\u{5F}";
pub const SPACE: &str = "\\u{9}-\\u{D}\\u{20}";
pub const DIGIT: &str = "\\u{30}-\\u{39}\\u{660}-\\u{669}";
pub const SPACE_RANGES: &[(u32, u32)] = &[(0x9, 0xD), (0x20, 0x20), ];
pub const PRINTABLE_RANGES: &[(u32, u32)] = &[(0x20, 0x7E), ];
pub const DIGIT_VALUES: &[(u32, u32, u32)] = &[(0x30, 0x34, 0), (0x35, 0x39, 5), (0x660, 0x669, 0), ];
pub const NFKC_URL_DELIMS: &[(u32, u32)] = &[(0x2047, 0x2049), ];
pub const FORMAT_RANGES: &[(u32, u32)] = &[(0xAD, 0xAD), ];
pub const LOWERED: &[(u32, u32)] = &[(0x41, 0x5A), ];
'''

    def test_swift_tables_hold_every_range(self):
        swift = fixtures.swift_tables(self.PYCLASS)
        self.assertIn('static let unicodeVersion = "15.1.0"', swift)
        self.assertIn("static let word: [UInt32] = [\n        0x30, 0x39, 0x5F, 0x5F\n    ]", swift)
        self.assertIn("static let space: [UInt32] = [\n        0x9, 0xD, 0x20, 0x20\n    ]", swift)
        self.assertIn("0x30, 0x34, 0, 0x35, 0x39, 5, 0x660, 0x669, 0", swift)
        self.assertTrue(swift.startswith("// Portions derived from Freefall (MIT). See NOTICE."))

    def test_disagreeing_space_tables_are_refused(self):
        bad = self.PYCLASS.replace("(0x20, 0x20)", "(0x21, 0x21)")
        with self.assertRaises(AssertionError):
            fixtures.swift_tables(bad)


if __name__ == "__main__":
    unittest.main()
