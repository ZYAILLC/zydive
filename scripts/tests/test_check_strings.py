"""Tests for scripts/check_strings.py. Run: python3 -m unittest discover -s scripts/tests"""

import json
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import check_strings  # noqa: E402


def unit(value):
    return {"stringUnit": {"state": "translated", "value": value}}


def entry(en, zh, comment="Where it appears."):
    return {"comment": comment, "localizations": {"en": unit(en), "zh-Hans": unit(zh)}}


class CheckStringsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        (self.root / "App" / "Resources" / "Strings").mkdir(parents=True)
        (self.root / "App" / "Main").mkdir(parents=True)
        self.tables = {t: {} for t in check_strings.TABLES}
        self.tables["Common"]["common.ok"] = entry("Quit %@", "退出 %@")
        self.source = 'let a = l10n("common.ok", name)\n'
        self.info = {"NSMicrophoneUsageDescription": "Needs the mic."}
        self.info_strings = {"NSMicrophoneUsageDescription": entry("Needs the mic.", "需要麦克风。")}

    def tearDown(self):
        self.tmp.cleanup()

    def run_check(self):
        strings = self.root / "App" / "Resources" / "Strings"
        for table, keys in self.tables.items():
            doc = {"sourceLanguage": "en", "strings": keys, "version": "1.0"}
            (strings / ("%s.xcstrings" % table)).write_text(json.dumps(doc), encoding="utf-8")
        doc = {"sourceLanguage": "en", "strings": self.info_strings, "version": "1.0"}
        (self.root / "App" / "Resources" / "InfoPlist.xcstrings").write_text(json.dumps(doc), encoding="utf-8")
        with open(self.root / "App" / "Main" / "Info.plist", "wb") as f:
            plistlib.dump(self.info, f)
        (self.root / "App" / "Main" / "View.swift").write_text(self.source, encoding="utf-8")
        problems, _ = check_strings.check(self.root)
        return problems

    def assertProblem(self, fragment):
        problems = self.run_check()
        self.assertTrue(any(fragment in p for p in problems), "expected %r in %s" % (fragment, problems))

    def test_complete_setup_passes(self):
        self.assertEqual(self.run_check(), [])

    def test_missing_chinese(self):
        del self.tables["Common"]["common.ok"]["localizations"]["zh-Hans"]
        self.assertProblem("has no zh-Hans text")

    def test_untranslated_state(self):
        self.tables["Common"]["common.ok"]["localizations"]["zh-Hans"]["stringUnit"]["state"] = "new"
        self.assertProblem("is not translated")

    def test_missing_comment(self):
        self.tables["Common"]["common.ok"]["comment"] = ""
        self.assertProblem("no comment")

    def test_placeholder_mismatch(self):
        self.tables["Common"]["common.ok"] = entry("Quit %@", "退出 %d")
        self.assertProblem("placeholders differ")

    def test_reordered_positional_placeholders_are_fine(self):
        self.tables["Common"]["common.ok"] = entry("%1$@ then %2$lld", "先 %2$d 后 %1$@")
        self.assertEqual(self.run_check(), [])

    def test_plural_variants_are_checked(self):
        self.tables["Common"]["common.ok"] = {
            "comment": "Count of files.",
            "localizations": {
                "en": {"variations": {"plural": {"one": unit("One file"), "other": unit("%lld files")}}},
                "zh-Hans": {"variations": {"plural": {"other": unit("%@ 个文件")}}},
            },
        }
        self.assertProblem("[plural.other] placeholders differ")

    def test_correct_plural_passes(self):
        self.tables["Common"]["common.ok"] = {
            "comment": "Count of files.",
            "localizations": {
                "en": {"variations": {"plural": {"one": unit("One file"), "other": unit("%lld files")}}},
                "zh-Hans": {"variations": {"plural": {"other": unit("%lld 个文件")}}},
            },
        }
        self.assertEqual(self.run_check(), [])

    def test_key_in_wrong_table(self):
        self.tables["Island"]["common.wrong"] = entry("A", "甲")
        self.source += 'let b = l10n("common.wrong")\n'
        self.assertProblem("must start with island.")

    def test_unused_key(self):
        self.tables["Common"]["common.unused"] = entry("A", "甲")
        self.assertProblem("common.unused is never used")

    def test_undefined_key(self):
        self.source += 'let b = l10n("common.missing")\n'
        self.assertProblem("common.missing is not defined")

    def test_keys_in_comments_do_not_count_as_used(self):
        self.source = '// l10n("common.ok")\n'
        self.assertProblem("common.ok is never used")

    def test_hard_coded_view_text(self):
        self.source += 'Text("Hello")\n'
        self.assertProblem("literal text in a view")

    def test_hard_coded_menu_title(self):
        self.source += 'NSMenuItem(title: "Quit", action: nil, keyEquivalent: "q")\n'
        self.assertProblem("literal text passed as a UI argument")

    def test_hard_coded_property(self):
        self.source += 'button.toolTip = "Stop"\n'
        self.assertProblem("literal text assigned to a UI property")

    def test_chinese_literal(self):
        self.source += 'let s = "停止"\n'
        self.assertProblem("Chinese text in a string literal")

    def test_explicit_exception(self):
        self.source += 'let s = "停止"  // l10n-ignore\n'
        self.assertEqual(self.run_check(), [])

    def test_info_plist_text_must_match_and_be_translated(self):
        self.info["NSMicrophoneUsageDescription"] = "Changed."
        self.assertProblem("English text differs from Info.plist")
        self.info["NSCameraUsageDescription"] = "Camera."
        self.info["NSMicrophoneUsageDescription"] = "Needs the mic."
        self.assertProblem("NSCameraUsageDescription has no Chinese text")


if __name__ == "__main__":
    unittest.main()
