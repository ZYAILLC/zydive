#!/usr/bin/env python3
"""Check the app's interface strings.

Rules:
  * Strings live in App/Resources/Strings/<Table>.xcstrings, one table per
    screen: Island Settings Onboarding History Voice Errors Common. A key's
    first component names its table (`island.confirm.send.title` is in
    Island.xcstrings).
  * Every key has a comment and a translated value in English and Simplified
    Chinese (for plural variants: every variant in both languages).
  * The placeholders of both languages match (same positions and types).
  * Every key is used in the app's Swift sources, and every key used there
    exists.
  * App sources contain no hard-coded interface text: no literal strings
    passed to Text/Button/Label/..., to title/label/toolTip/... properties or
    arguments, and no Chinese characters in string literals. Add
    `// l10n-ignore` at the end of a line that is a deliberate exception.
  * InfoPlist.xcstrings localizes keys that exist in App/Main/Info.plist, and
    its English text equals the Info.plist text.

Usage: scripts/check_strings.py [--root DIR]. Exits 1 and lists every
problem when a rule is broken. Python 3.9 standard library only.
"""

import argparse
import json
import plistlib
import re
import sys
from pathlib import Path

TABLES = ["Island", "Settings", "Onboarding", "History", "Voice", "Errors", "Common"]
LANGUAGES = ["en", "zh-Hans"]
KEY_RE = re.compile(r'"((?:%s)\.[A-Za-z0-9_.\-]+)"' % "|".join(t.lower() for t in TABLES))

# printf-style placeholders: %%, %@, %d, %lld, %1$@, %2$ld, %.1f, %#@var@ ...
PLACEHOLDER_RE = re.compile(r"%(?:(\d+)\$)?([-+ 0#]*\d*(?:\.\d+)?)(hh|h|ll|l|q|z|t|j)?([@dDiuUxXoOfeEgGcCsSpaA%])")

# Literal interface text in Swift.
UI_CALL_RE = re.compile(
    r"\b(?:Text|Button|Label|Toggle|TextField|SecureField|Section|Picker|Menu|Link|LabeledContent|"
    r"GroupBox|DisclosureGroup|ControlGroup|Stepper|Slider|ProgressView|Tab)\(\s*(?:verbatim:\s*)?\"([^\"\\]|\\.)"
)
UI_MODIFIER_RE = re.compile(
    r"\.(?:navigationTitle|help|accessibilityLabel|accessibilityHint|accessibilityValue|alert|"
    r"confirmationDialog|badge|searchable|tabItem)\(\s*\"([^\"\\]|\\.)"
)
UI_PROPERTY_RE = re.compile(
    r"\b(?:title|subtitle|stringValue|toolTip|placeholderString|messageText|informativeText|label|"
    r"paletteLabel|accessibilityDescription)\s*=\s*\"[^\"]*[A-Za-z㐀-鿿]"
)
UI_ARGUMENT_RE = re.compile(
    r"\b(?:title|subtitle|label|message|prompt|placeholder|accessibilityDescription|toolTip|"
    r"informativeText|messageText)\s*:\s*\"[^\"]*[A-Za-z㐀-鿿]"
)
CJK_LITERAL_RE = re.compile(r"\"[^\"\n]*[㐀-鿿＀-￯　-〿][^\"\n]*\"")


def placeholders(text):
    """Positional placeholder types: {1: '@', 2: 'd'}. Unnumbered ones count up from 1."""
    found = {}
    position = 0
    for m in PLACEHOLDER_RE.finditer(text):
        if m.group(4) == "%":
            continue
        if m.group(1):
            index = int(m.group(1))
        else:
            position += 1
            index = position
        kind = m.group(4)
        # Integer conversions are interchangeable (%d and %lld both take an Int).
        if kind in "dDiuUxXoO":
            kind = "d"
        found[index] = kind
    return found


def localized_values(localization):
    """All texts of one language: the string unit and/or every plural/device variant."""
    values = []
    unit = localization.get("stringUnit")
    if unit is not None:
        values.append((None, unit))
    for kind, variants in localization.get("variations", {}).items():
        for name, variant in variants.items():
            for sub, unit in localized_values(variant):
                values.append(("%s.%s%s" % (kind, name, "" if sub is None else "." + sub), unit))
    return values


def check_entry(where, key, entry, problems):
    if not str(entry.get("comment", "")).strip():
        problems.append("%s: %s has no comment for translators" % (where, key))
    localizations = entry.get("localizations", {})
    texts = {}
    for language in LANGUAGES:
        loc = localizations.get(language)
        if loc is None:
            problems.append("%s: %s has no %s text" % (where, key, language))
            continue
        values = localized_values(loc)
        if not values:
            problems.append("%s: %s has an empty %s entry" % (where, key, language))
        for variant, unit in values:
            label = key if variant is None else "%s [%s]" % (key, variant)
            if unit.get("state") not in ("translated", None):
                problems.append("%s: %s %s is not translated (state %s)" % (where, label, language, unit.get("state")))
            value = unit.get("value", "")
            if not str(value).strip():
                problems.append("%s: %s %s text is empty" % (where, label, language))
            texts.setdefault(language, []).append((variant, value))
    if len(texts) == len(LANGUAGES):
        # The English placeholders, merged over all variants ("One file" has none).
        reference = {}
        for _, value in texts["en"]:
            reference.update(placeholders(value))
        for language in LANGUAGES:
            for variant, value in texts[language]:
                got = placeholders(value)
                # A plural variant may leave out the count ("one file"), never add or retype one.
                ok = got == reference or (variant is not None and all(reference.get(i) == t for i, t in got.items()))
                if not ok:
                    label = key if variant is None else "%s [%s]" % (key, variant)
                    problems.append(
                        "%s: %s placeholders differ: en %s, %s %s"
                        % (where, label, sorted(reference.items()), language, sorted(got.items()))
                    )


def load_catalog(path, problems):
    try:
        with open(path, encoding="utf-8") as f:
            doc = json.load(f)
    except (OSError, ValueError) as error:
        problems.append("%s: cannot read (%s)" % (path, error))
        return None
    if doc.get("sourceLanguage") != "en":
        problems.append("%s: sourceLanguage must be en" % path)
    return doc.get("strings", {})


def strip_comments(line):
    """The line without a trailing // comment (outside string literals)."""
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


def swift_files(root):
    return sorted(p for p in (root / "App").rglob("*.swift") if ".build" not in p.parts)


def check(root):
    problems = []
    strings_dir = root / "App" / "Resources" / "Strings"
    defined = {}
    found_tables = sorted(p.stem for p in strings_dir.glob("*.xcstrings"))
    for table in found_tables:
        if table not in TABLES:
            problems.append("%s/%s.xcstrings: unknown table (allowed: %s)" % (strings_dir, table, " ".join(TABLES)))
    for table in TABLES:
        path = strings_dir / ("%s.xcstrings" % table)
        if not path.exists():
            problems.append("%s: missing table" % path)
            continue
        strings = load_catalog(path, problems)
        if strings is None:
            continue
        for key, entry in strings.items():
            if not key.startswith(table.lower() + "."):
                problems.append("%s: key %s must start with %s." % (path.name, key, table.lower()))
            check_entry(path.name, key, entry, problems)
            defined[key] = path.name

    # Info.plist strings
    info_catalog = root / "App" / "Resources" / "InfoPlist.xcstrings"
    info_plist = root / "App" / "Main" / "Info.plist"
    if info_catalog.exists():
        strings = load_catalog(info_catalog, problems) or {}
        try:
            with open(info_plist, "rb") as f:
                plist = plistlib.load(f)
        except (OSError, plistlib.InvalidFileException) as error:
            problems.append("%s: cannot read (%s)" % (info_plist, error))
            plist = {}
        for key, entry in strings.items():
            check_entry(info_catalog.name, key, entry, problems)
            if key not in plist:
                problems.append("%s: %s is not in Info.plist" % (info_catalog.name, key))
                continue
            english = entry.get("localizations", {}).get("en", {}).get("stringUnit", {}).get("value")
            if english is not None and english != plist[key]:
                problems.append("%s: %s English text differs from Info.plist" % (info_catalog.name, key))
        for key, value in plist.items():
            if key.endswith("UsageDescription") and key not in strings:
                problems.append("Info.plist: %s has no Chinese text in %s" % (key, info_catalog.name))

    # Sources: key usage and hard-coded text
    used = {}
    for path in swift_files(root):
        rel = path.relative_to(root)
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
        for number, raw in enumerate(lines, 1):
            if raw.rstrip().endswith("// l10n-ignore"):
                continue
            line = strip_comments(raw)
            for key in KEY_RE.findall(line):
                used.setdefault(key, "%s:%d" % (rel, number))
            for pattern, what in (
                (UI_CALL_RE, "literal text in a view"),
                (UI_MODIFIER_RE, "literal text in a modifier"),
                (UI_PROPERTY_RE, "literal text assigned to a UI property"),
                (UI_ARGUMENT_RE, "literal text passed as a UI argument"),
                (CJK_LITERAL_RE, "Chinese text in a string literal"),
            ):
                if pattern.search(line):
                    problems.append("%s:%d: %s; use l10n(\"<key>\") instead" % (rel, number, what))
    for key, where in sorted(used.items()):
        if key not in defined:
            problems.append("%s: key %s is not defined in any table" % (where, key))
    for key, table in sorted(defined.items()):
        if key not in used:
            problems.append("%s: key %s is never used in App sources" % (table, key))
    return problems, len(defined)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", default=str(Path(__file__).resolve().parent.parent))
    args = parser.parse_args(argv)
    problems, count = check(Path(args.root))
    if problems:
        for problem in problems:
            print("check_strings: " + problem, file=sys.stderr)
        print("check_strings: %d problem(s)" % len(problems), file=sys.stderr)
        return 1
    print("check_strings: %d keys in %d tables, English and Chinese complete" % (count, len(TABLES)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
