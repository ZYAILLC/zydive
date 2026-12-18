#!/usr/bin/env python3
"""Source rules that the compiler does not enforce.

  * Module imports follow the dependency direction:
      App -> AgentHost -> Providers -> AppCore, App -> MacBridge -> AppCore,
      MacBridge -> LegacyCapture. AppCore imports Foundation only; Providers
      and MacBridge never import each other; only MacBridge uses LegacyCapture.
  * The product name and identifiers appear in Swift string literals only in
    AppCore/Brand.swift, and project.yml uses the same values as Brand.swift.
  * Every README.md has a README-zh.md next to it, and both start with the
    language switch links.
  * Execution permits are created only by the command runner
    (AppCore/Engine/CommandRunner.swift); everything else may only redeem them.

Usage: scripts/check_source.py [--root DIR]. Python 3.9 standard library only.
"""

import argparse
import fnmatch
import os
import re
import sys
from pathlib import Path

ZYKIT = ("AppCore", "MacBridge", "Providers", "AgentHost", "LegacyCapture", "TestSupport")

# Modules each source tree must not import. AppCore is handled separately (allow list).
FORBIDDEN = {
    "LegacyCapture": {"MacBridge", "Providers", "AgentHost", "TestSupport"},
    "MacBridge": {"Providers", "AgentHost", "TestSupport"},
    "Providers": {"MacBridge", "LegacyCapture", "AgentHost", "TestSupport", "AppKit", "SwiftUI"},
    "AgentHost": {"MacBridge", "LegacyCapture", "TestSupport", "AppKit", "SwiftUI"},
    "TestSupport": {"MacBridge", "LegacyCapture", "Providers", "AgentHost"},
    "App": {"LegacyCapture", "TestSupport"},
    "Helper": {"MacBridge", "LegacyCapture", "TestSupport"},
    "FixtureApp": set(ZYKIT),
}
APPCORE_ALLOWED = {"Foundation"}

IMPORT_RE = re.compile(r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*import\s+(?:(?:struct|class|enum|protocol|func|var|let|typealias)\s+)?([A-Za-z_][A-Za-z0-9_]*)")
BRAND_LITERAL_RE = re.compile(r"\"[^\"\n]*(?:zydive|z-y\.ai|ai\.z-y)[^\"\n]*\"", re.IGNORECASE)

README_EN_LINK = "English | [简体中文](README-zh.md)"
README_ZH_LINK = "[English](README.md) | 简体中文"

# Build output, tool folders and spikes; `.claude` holds other branches'
# worktrees, which come and go while this runs.
SKIP_DIRS = {".build", "build", ".git", "DerivedData", ".swiftpm", "Spikes", ".claude"}


def strip_comment(line):
    in_string = False
    i = 0
    while i < len(line):
        c = line[i]
        if c == "\\" and in_string:
            i += 2
            continue
        if c == '"':
            in_string = not in_string
        elif not in_string and line.startswith("//", i):
            return line[:i]
        i += 1
    return line


def walk(root, pattern):
    # Skipped folders are never entered, so files changing inside them
    # cannot break the walk.
    found = []
    for folder, dirs, files in os.walk(root):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        found += [Path(folder) / f for f in files if fnmatch.fnmatch(f, pattern)]
    yield from sorted(found)


def tree_of(rel):
    parts = rel.parts
    if parts[:2] == ("Packages", "ZyKit") and len(parts) > 3 and parts[2] == "Sources":
        return parts[3]
    if parts[0] in ("App", "Helper", "FixtureApp"):
        return parts[0]
    return None


def check_imports(root, problems):
    for path in walk(root, "*.swift"):
        rel = path.relative_to(root)
        tree = tree_of(rel)
        if tree is None:
            continue
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            m = IMPORT_RE.match(strip_comment(line))
            if not m:
                continue
            module = m.group(1)
            if tree == "AppCore" and module not in APPCORE_ALLOWED:
                problems.append("%s:%d: AppCore may import Foundation only, not %s" % (rel, number, module))
            elif module in FORBIDDEN.get(tree, set()):
                problems.append("%s:%d: %s must not import %s" % (rel, number, tree, module))


def brand_values(root, problems):
    path = root / "Packages" / "ZyKit" / "Sources" / "AppCore" / "Brand.swift"
    values = dict(re.findall(r'public static let (\w+) = "([^"]*)"', path.read_text(encoding="utf-8")))
    for name in ("appName", "slug", "bundleID", "helperBundleID", "fixtureBundleID", "helperName", "dataDirectoryName"):
        if name not in values:
            problems.append("%s: Brand.%s not found" % (path.relative_to(root), name))
    return values


def project_targets(root):
    """{target: {setting: value}} for the simple key: value settings in project.yml."""
    targets = {}
    current = None
    in_targets = False
    for line in (root / "project.yml").read_text(encoding="utf-8").splitlines():
        if re.match(r"^\S", line):
            in_targets = line.startswith("targets:")
            current = None
            continue
        if not in_targets:
            continue
        m = re.match(r"^  ([A-Za-z0-9_.-]+):\s*$", line)
        if m:
            current = m.group(1)
            targets[current] = {}
            continue
        m = re.match(r"^\s+([A-Z_]+):\s*(\S.*?)\s*$", line)
        if m and current:
            targets[current].setdefault(m.group(1), m.group(2).strip('"'))
    return targets


def check_brand(root, problems):
    brand = brand_values(root, problems)
    targets = project_targets(root)
    expected = {
        brand.get("appName"): {"PRODUCT_NAME": brand.get("appName"), "PRODUCT_BUNDLE_IDENTIFIER": brand.get("bundleID")},
        brand.get("helperName"): {"PRODUCT_NAME": brand.get("helperName"), "PRODUCT_BUNDLE_IDENTIFIER": brand.get("helperBundleID")},
        "FixtureApp": {"PRODUCT_BUNDLE_IDENTIFIER": brand.get("fixtureBundleID")},
    }
    for target, settings in expected.items():
        if target not in targets:
            problems.append("project.yml: target %s (from Brand.swift) not found" % target)
            continue
        for key, value in settings.items():
            if targets[target].get(key) != value:
                problems.append(
                    "project.yml: %s %s is %r, Brand.swift says %r" % (target, key, targets[target].get(key), value)
                )
    app_name = brand.get("appName", "ZyDive")
    name_re = re.compile(r"\"[^\"\n]*%s[^\"\n]*\"" % re.escape(app_name))
    for path in walk(root, "*.swift"):
        rel = path.relative_to(root)
        if rel.name == "Brand.swift" or tree_of(rel) is None:
            continue
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            code = strip_comment(line)
            if name_re.search(code) or BRAND_LITERAL_RE.search(code):
                problems.append("%s:%d: product name or identifier in a string literal; use Brand" % (rel, number))


def check_readmes(root, problems):
    for path in walk(root, "README.md"):
        rel = path.relative_to(root)
        zh = path.with_name("README-zh.md")
        if not zh.exists():
            problems.append("%s: no README-zh.md next to it" % rel)
            continue
        if README_EN_LINK not in path.read_text(encoding="utf-8").splitlines()[:3]:
            problems.append("%s: must start with the line %s" % (rel, README_EN_LINK))
        if README_ZH_LINK not in zh.read_text(encoding="utf-8").splitlines()[:3]:
            problems.append("%s: must start with the line %s" % (zh.relative_to(root), README_ZH_LINK))
    for path in walk(root, "README-zh.md"):
        if not path.with_name("README.md").exists():
            problems.append("%s: no README.md next to it" % path.relative_to(root))


PERMIT_ISSUERS = {
    ("Packages", "ZyKit", "Sources", "AppCore", "Core", "ExecutionPermit.swift"),
    ("Packages", "ZyKit", "Sources", "AppCore", "Engine", "CommandRunner.swift"),
}
PERMIT_INIT_RE = re.compile(r"\bExecutionPermit\s*(?:\.init)?\s*\(")


def check_permits(root, problems):
    for path in walk(root / "Packages" / "ZyKit" / "Sources", "*.swift"):
        rel = path.relative_to(root)
        if rel.parts in PERMIT_ISSUERS:
            continue
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if PERMIT_INIT_RE.search(strip_comment(line)):
                problems.append("%s:%d: only the command runner may create an ExecutionPermit" % (rel, number))


NOTICES_COPY = ("App", "Resources", "ThirdPartyNotices.txt")


def check_notices(root, problems):
    """The app shows the third-party notices from its own copy of NOTICE."""
    notice = root / "NOTICE"
    copy = root.joinpath(*NOTICES_COPY)
    if not notice.exists():
        return
    if not copy.exists():
        problems.append("%s: missing; copy NOTICE there" % "/".join(NOTICES_COPY))
    elif copy.read_bytes() != notice.read_bytes():
        problems.append("%s: differs from NOTICE; copy NOTICE there again" % "/".join(NOTICES_COPY))


def check(root):
    problems = []
    check_imports(root, problems)
    check_permits(root, problems)
    check_brand(root, problems)
    check_readmes(root, problems)
    check_notices(root, problems)
    return problems


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", default=str(Path(__file__).resolve().parent.parent))
    args = parser.parse_args(argv)
    problems = check(Path(args.root))
    for problem in problems:
        print("check_source: " + problem, file=sys.stderr)
    if problems:
        print("check_source: %d problem(s)" % len(problems), file=sys.stderr)
        return 1
    print("check_source: import, permit, brand, README and notice rules hold")
    return 0


if __name__ == "__main__":
    sys.exit(main())
