"""Tests for scripts/check_source.py. Run: python3 -m unittest discover -s scripts/tests"""

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import check_source  # noqa: E402

BRAND = """public enum Brand {
    public static let appName = "ZyDive"
    public static let slug = "zydive"
    public static let bundleID = "ai.z-y.zydive.dev"
    public static let helperBundleID = "ai.z-y.zydive.dev.mcp"
    public static let fixtureBundleID = "ai.z-y.zydive.dev.fixture"
    public static let helperName = "zydive-mcp"
    public static let dataDirectoryName = "zydive-dev"
}
"""

PROJECT = """name: ZyDive
targets:
  ZyDive:
    settings:
      base:
        PRODUCT_NAME: ZyDive
        PRODUCT_BUNDLE_IDENTIFIER: ai.z-y.zydive.dev
  zydive-mcp:
    settings:
      base:
        PRODUCT_NAME: zydive-mcp
        PRODUCT_BUNDLE_IDENTIFIER: ai.z-y.zydive.dev.mcp
  FixtureApp:
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: ai.z-y.zydive.dev.fixture
"""


class CheckSourceTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.write("Packages/ZyKit/Sources/AppCore/Brand.swift", BRAND)
        self.write("project.yml", PROJECT)
        self.write("README.md", "English | [简体中文](README-zh.md)\n\n# ZyDive\n")
        self.write("README-zh.md", "[English](README.md) | 简体中文\n\n# ZyDive\n")

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, rel, text):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def problems(self):
        return check_source.check(self.root)

    def assertProblem(self, fragment):
        problems = self.problems()
        self.assertTrue(any(fragment in p for p in problems), "expected %r in %s" % (fragment, problems))

    def test_clean_tree_passes(self):
        self.write("Packages/ZyKit/Sources/AppCore/A.swift", "import Foundation\n")
        self.write("Packages/ZyKit/Sources/MacBridge/B.swift", "import AppCore\nimport AppKit\nimport LegacyCapture\n")
        self.assertEqual(self.problems(), [])

    def test_appcore_imports_foundation_only(self):
        self.write("Packages/ZyKit/Sources/AppCore/A.swift", "import Foundation\nimport AppKit\n")
        self.assertProblem("AppCore may import Foundation only, not AppKit")

    def test_providers_and_macbridge_stay_apart(self):
        self.write("Packages/ZyKit/Sources/Providers/P.swift", "@preconcurrency import MacBridge\n")
        self.write("Packages/ZyKit/Sources/MacBridge/M.swift", "import struct Providers.Thing\n")
        self.assertProblem("Providers must not import MacBridge")
        self.assertProblem("MacBridge must not import Providers")

    def test_app_does_not_use_legacy_capture_directly(self):
        self.write("App/Main/X.swift", "import LegacyCapture\n")
        self.assertProblem("App must not import LegacyCapture")

    def test_name_literal_outside_brand(self):
        self.write("App/Main/X.swift", 'let s = "Quit ZyDive" // ZyDive in a comment is fine\n')
        self.assertProblem("product name or identifier in a string literal")
        self.write("App/Main/X.swift", 'let path = "Library/Logs/zydive-dev"\n')
        self.assertProblem("product name or identifier in a string literal")

    def test_name_in_comment_is_fine(self):
        self.write("App/Main/X.swift", "// ZyDive starts here\nlet a = 1\n")
        self.assertEqual(self.problems(), [])

    def test_project_must_match_brand(self):
        self.write("project.yml", PROJECT.replace("ai.z-y.zydive.dev.mcp", "ai.z-y.other"))
        self.assertProblem("zydive-mcp PRODUCT_BUNDLE_IDENTIFIER")

    def test_only_the_command_runner_creates_permits(self):
        self.write("Packages/ZyKit/Sources/AppCore/Engine/CommandRunner.swift", "let p = ExecutionPermit(line: l)\n")
        self.assertEqual(self.problems(), [])
        self.write("Packages/ZyKit/Sources/AppCore/Instant/Shortcut.swift", "let p = ExecutionPermit.init(line: l)\n")
        self.assertProblem("Instant/Shortcut.swift:1: only the command runner may create an ExecutionPermit")

    def test_the_apps_notices_are_a_copy_of_notice(self):
        self.write("NOTICE", "Third-party notices\n")
        self.assertTrue(any("ThirdPartyNotices.txt: missing" in p for p in self.problems()))
        self.write("App/Resources/ThirdPartyNotices.txt", "Third-party notices, old\n")
        self.assertTrue(any("differs from NOTICE" in p for p in self.problems()))
        self.write("App/Resources/ThirdPartyNotices.txt", "Third-party notices\n")
        self.assertEqual(self.problems(), [])

    def test_readme_needs_chinese_version_and_links(self):
        self.write("Docs/README.md", "# Docs\n")
        self.assertProblem("Docs/README.md: no README-zh.md")
        self.write("Docs/README-zh.md", "# 文档\n")
        self.assertProblem("Docs/README.md: must start with the line")
        self.assertProblem("Docs/README-zh.md: must start with the line")


if __name__ == "__main__":
    unittest.main()
