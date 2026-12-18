#!/usr/bin/env python3
# Portions derived from Freefall (MIT). See NOTICE.
"""Checks for scripts/release/package.sh. Python 3.9 standard library only.

Every subcommand reads tool output (security, codesign, spctl, notarytool) and
decides whether a release step went right, so the decisions are unit-tested
(scripts/tests/test_release_tool.py) instead of living in shell pattern
matching. Nothing here signs, uploads or reads a key.

  release_tool.py plan [--adhoc | --no-notarize] [--field NAME]
        stdin: `security find-identity -v -p codesigning`
        env:   ZY_RELEASE_IDENTITY, ZY_NOTARY_PROFILE
        Which release mode the environment allows, as JSON or one field.
  release_tool.py signature --mode MODE --bundle-id ID [--team TEAM] [--kind app|helper|dmg]
        stdin: `codesign -dvvv PATH 2>&1`
  release_tool.py requirement --mode MODE --bundle-id ID [--team TEAM]
        stdin: `codesign -d -r- PATH 2>&1`
  release_tool.py entitlements
        stdin: `codesign -d --entitlements - --xml PATH`
  release_tool.py spctl --mode MODE --what WHAT
        stdin: `spctl -a -vv ... 2>&1`
  release_tool.py notary
        stdin: `xcrun notarytool submit ... --output-format json`
  release_tool.py leaks PATH NEEDLE...
        Files under PATH that contain any NEEDLE (build paths, home folder).
  release_tool.py usage-strings PLIST
        The app's Info.plist explains every privacy permission it asks for.

Exit status 0 means the check passed; 1 prints the reason on stderr.
"""

import argparse
import json
import os
import plistlib
import re
import sys
from pathlib import Path

# Release modes, from most to least complete.
NOTARIZE = "notarize"  # Developer ID signature, notarized and stapled: ready to publish
SIGNED = "signed"      # Developer ID signature, notarization skipped: Gatekeeper refuses it
ADHOC = "adhoc"        # ad-hoc signature, no notarization: runs only where it was built
ERROR = "error"
MODES = (NOTARIZE, SIGNED, ADHOC)

DEVELOPER_ID_PREFIX = "Developer ID Application: "

# The only entitlement the app may carry: the microphone for push-to-talk.
# Not sandboxed (it operates other apps); no Apple Events, no JIT, no
# library-validation or debugger exceptions.
APP_ENTITLEMENTS = {"com.apple.security.device.audio-input": True}

# Info.plist keys macOS shows when it asks for a privacy permission.
USAGE_KEYS = ("NSMicrophoneUsageDescription", "NSScreenCaptureUsageDescription", "NSSpeechRecognitionUsageDescription")

IDENTITY_RE = re.compile(r'^\s*\d+\)\s+([0-9A-F]{40})\s+"(.*)"\s*$')
TEAM_RE = re.compile(r"\(([A-Z0-9]{10})\)\s*$")


class CheckFailed(Exception):
    pass


# ---------------------------------------------------------------- plan

def parse_identities(text):
    """[(sha1, name)] from `security find-identity -v -p codesigning`."""
    found = []
    for line in text.splitlines():
        m = IDENTITY_RE.match(line)
        if m:
            found.append((m.group(1), m.group(2)))
    return found


def team_of(name):
    m = TEAM_RE.search(name)
    return m.group(1) if m else ""


def plan(env, identities_text, adhoc=False, no_notarize=False):
    """The release mode this environment allows.

    Returns a dict with mode, identity (SHA-1, or "-" for ad hoc), name, team,
    profile and why. Never guesses: a Developer ID is used only when
    ZY_RELEASE_IDENTITY names one, and notarization only runs when
    ZY_NOTARY_PROFILE names a notarytool keychain profile.
    """
    wanted = (env.get("ZY_RELEASE_IDENTITY") or "").strip()
    profile = (env.get("ZY_NOTARY_PROFILE") or "").strip()

    def result(mode, why, identity="", name="", team="", prof=""):
        return {"mode": mode, "identity": identity, "name": name, "team": team, "profile": prof, "why": why}

    if adhoc and no_notarize:
        return result(ERROR, "--adhoc and --no-notarize cannot be combined")
    if adhoc:
        return result(ADHOC, "ad-hoc signature requested (--adhoc); not notarized", identity="-")
    if not wanted:
        return result(
            ERROR,
            "ZY_RELEASE_IDENTITY is not set. Set it to your \"Developer ID Application: ...\" identity "
            "(name or SHA-1 from `security find-identity -v -p codesigning`), or pass --adhoc for a local test build",
        )
    matches = [(sha, name) for sha, name in parse_identities(identities_text) if wanted in (sha, name)]
    if not matches:
        return result(ERROR, "no valid code signing identity in your keychains matches ZY_RELEASE_IDENTITY")
    shas = {sha for sha, _ in matches}
    if len(shas) > 1:
        return result(ERROR, "ZY_RELEASE_IDENTITY matches %d identities; use the SHA-1 to pick one" % len(shas))
    sha, name = matches[0]
    if not name.startswith(DEVELOPER_ID_PREFIX):
        return result(
            ERROR,
            "ZY_RELEASE_IDENTITY is \"%s\", not a Developer ID Application identity; "
            "only Developer ID builds can be notarized and opened on other Macs" % name,
        )
    team = team_of(name)
    if not team:
        return result(ERROR, "cannot read the team ID from the identity name \"%s\"" % name)
    if no_notarize:
        return result(SIGNED, "Developer ID signature; notarization skipped (--no-notarize)", sha, name, team)
    if not profile:
        return result(
            ERROR,
            "ZY_NOTARY_PROFILE is not set. Store your notary credentials once with "
            "`xcrun notarytool store-credentials <profile-name>` and set ZY_NOTARY_PROFILE=<profile-name>, "
            "or pass --no-notarize to stop before notarization",
            sha, name, team,
        )
    if not re.match(r"^[A-Za-z0-9._-]{1,64}$", profile):
        return result(
            ERROR,
            "ZY_NOTARY_PROFILE must be the name of a notarytool keychain profile "
            "(letters, digits, dot, dash, underscore), not a credential",
            sha, name, team,
        )
    return result(NOTARIZE, "Developer ID signature, notarized and stapled", sha, name, team, profile)


# ---------------------------------------------------------------- signature

def parse_codesign(text):
    """Key/value lines and the authority chain from `codesign -dvvv`."""
    fields = {}
    authorities = []
    for line in text.splitlines():
        if line.startswith("CodeDirectory "):
            # "CodeDirectory v=20500 size=... flags=0x10000(runtime) ..."
            fields.setdefault("CodeDirectory", line[len("CodeDirectory "):].strip())
            continue
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        if key == "Authority":
            authorities.append(value.strip())
        elif key and key not in fields:
            fields[key] = value.strip()
    return fields, authorities


def check_signature(text, mode, bundle_id, team="", kind="app"):
    """The signature fits the release mode. Returns a one-line summary."""
    fields, authorities = parse_codesign(text)
    if not fields:
        raise CheckFailed("no code signature found")
    if kind != "dmg":
        identifier = fields.get("Identifier", "")
        if kind == "app" and identifier != bundle_id:
            raise CheckFailed("signed as %r, expected the bundle identifier %r" % (identifier, bundle_id))
        if kind == "helper" and not identifier.startswith(bundle_id + "."):
            raise CheckFailed("helper signed as %r, expected an identifier under %r" % (identifier, bundle_id))
        flags = fields.get("CodeDirectory", "")
        m = re.search(r"flags=0x[0-9a-f]+\(([^)]*)\)", flags)
        flag_names = m.group(1).split(",") if m else []
        if "runtime" not in flag_names:
            raise CheckFailed("not signed with the hardened runtime (flags: %s)" % (",".join(flag_names) or "none"))
        if "linker-signed" in flag_names:
            raise CheckFailed("still carries the linker's placeholder signature")
    if mode == ADHOC:
        if fields.get("Signature") != "adhoc":
            raise CheckFailed("expected an ad-hoc signature in ad-hoc mode")
        return "ad hoc"
    if fields.get("Signature") == "adhoc" or not authorities:
        raise CheckFailed("signed ad hoc, expected a Developer ID signature")
    if not authorities[0].startswith(DEVELOPER_ID_PREFIX):
        raise CheckFailed("signed by %r, not a Developer ID Application certificate" % authorities[0])
    if authorities[-1] != "Apple Root CA":
        raise CheckFailed("the certificate chain does not end at Apple Root CA")
    if team and fields.get("TeamIdentifier") != team:
        raise CheckFailed("team %r, expected %r" % (fields.get("TeamIdentifier"), team))
    if "Timestamp" not in fields:
        raise CheckFailed("no secure timestamp (notarization requires one)")
    return "%s, timestamp %s" % (authorities[0], fields["Timestamp"])


def check_requirement(text, mode, bundle_id, team=""):
    """The designated requirement keeps macOS permissions across updates.

    macOS stores Screen Recording, Accessibility and Microphone grants with the
    app's designated requirement. A Developer ID requirement names the bundle
    identifier and the team, so every later build signed the same way matches
    it and keeps the grants. An ad-hoc one is a hash of this exact build.
    Returns a warning for ad-hoc builds, "" otherwise.
    """
    m = re.search(r"designated => (.+)", text)
    if not m:
        raise CheckFailed("no designated requirement")
    dr = m.group(1).strip()
    if mode == ADHOC:
        if "cdhash" in dr:
            return ("ad-hoc requirement (%s): macOS forgets this build's permissions as soon as "
                    "it is rebuilt" % dr)
        raise CheckFailed("unexpected requirement for an ad-hoc build: %s" % dr)
    if "cdhash" in dr:
        raise CheckFailed("the requirement pins this build's hash, so permissions would not survive an update: %s" % dr)
    if 'identifier "%s"' % bundle_id not in dr:
        raise CheckFailed("the requirement does not name %s: %s" % (bundle_id, dr))
    if "anchor apple generic" not in dr:
        raise CheckFailed("the requirement is not anchored at Apple: %s" % dr)
    pinned = re.search(r'certificate leaf\[subject\.OU\] = "?([A-Z0-9]+)"?', dr)
    if not pinned:
        raise CheckFailed("the requirement does not pin the team: %s" % dr)
    if team and pinned.group(1) != team:
        raise CheckFailed("the requirement pins team %s, expected %s" % (pinned.group(1), team))
    return ""


def check_entitlements(xml_bytes):
    """Exactly the microphone entitlement, nothing else."""
    if not xml_bytes.strip():
        raise CheckFailed("no entitlements (expected %s)" % sorted(APP_ENTITLEMENTS))
    try:
        ents = plistlib.loads(xml_bytes)
    except Exception as e:  # plistlib raises several types
        raise CheckFailed("entitlements are not a property list: %s" % e)
    if ents != APP_ENTITLEMENTS:
        extra = sorted(set(ents) - set(APP_ENTITLEMENTS))
        missing = sorted(set(APP_ENTITLEMENTS) - set(ents))
        raise CheckFailed("unexpected entitlements (extra: %s, missing: %s, values: %s)" % (extra, missing, ents))
    return "com.apple.security.device.audio-input only"


# ---------------------------------------------------------------- Gatekeeper

def explain_spctl(text, mode, what):
    """Returns (accepted, message). The message says why Gatekeeper decided so."""
    lines = [l.strip() for l in text.splitlines() if l.strip()]
    accepted = any(l.endswith(": accepted") or l == "accepted" for l in lines)
    source = ""
    for l in lines:
        if l.startswith("source="):
            source = l[len("source="):]
    if accepted:
        if source != "Notarized Developer ID":
            return False, "%s: accepted with source=%r, expected 'Notarized Developer ID'" % (what, source)
        return True, "%s: accepted (Notarized Developer ID)" % what
    if source == "Unnotarized Developer ID":
        why = "signed with a Developer ID but not notarized; Apple has no notarization ticket for it"
    elif source in ("", "no usable signature") and mode == ADHOC:
        why = ("ad-hoc signature: Gatekeeper only accepts Developer ID signatures that Apple "
               "has notarized")
    elif source == "no usable signature":
        why = "no usable signature"
    elif source:
        why = "source=%s" % source
    else:
        why = "rejected"
    if mode == NOTARIZE:
        return False, "%s: rejected (%s)" % (what, why)
    return False, "%s: rejected, as expected in %s mode (%s)" % (what, mode, why)


def check_notary(text):
    """(submission id, status) from notarytool's JSON; raises unless Accepted."""
    try:
        data = json.loads(text)
    except ValueError:
        raise CheckFailed("notarytool did not return JSON")
    sub_id = str(data.get("id", ""))
    status = str(data.get("status", ""))
    if status != "Accepted":
        raise CheckFailed("notarization %s: %s (%s)" % (sub_id or "?", status or "no status", data.get("message", "")))
    return sub_id, status


# ---------------------------------------------------------------- bundle contents

def leaks(top, needles):
    """Relative paths of files under top that contain any needle (bytes)."""
    top = Path(top)
    needles = [n for n in needles if n]
    found = []
    for folder, _dirs, files in os.walk(str(top)):
        for name in files:
            path = Path(folder) / name
            if path.is_symlink():
                continue
            data = path.read_bytes()
            if any(n in data for n in needles):
                found.append(str(path.relative_to(top)))
    return sorted(found)


def check_usage_strings(plist_path):
    with open(plist_path, "rb") as f:
        info = plistlib.load(f)
    missing = [k for k in USAGE_KEYS if not str(info.get(k, "")).strip()]
    if missing:
        raise CheckFailed("Info.plist lacks %s" % ", ".join(missing))
    return "%s %s (%s)" % (info.get("CFBundleIdentifier"), info.get("CFBundleShortVersionString"),
                           info.get("CFBundleVersion"))


# ---------------------------------------------------------------- CLI

def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("plan")
    p.add_argument("--adhoc", action="store_true")
    p.add_argument("--no-notarize", action="store_true")
    p.add_argument("--field", choices=["mode", "identity", "name", "team", "profile", "why"])
    for name in ("signature", "requirement"):
        p = sub.add_parser(name)
        p.add_argument("--mode", choices=MODES, required=True)
        p.add_argument("--bundle-id", required=True)
        p.add_argument("--team", default="")
        if name == "signature":
            p.add_argument("--kind", choices=["app", "helper", "dmg"], default="app")
    sub.add_parser("entitlements")
    p = sub.add_parser("spctl")
    p.add_argument("--mode", choices=MODES, required=True)
    p.add_argument("--what", required=True)
    sub.add_parser("notary")
    p = sub.add_parser("leaks")
    p.add_argument("path")
    p.add_argument("needles", nargs="+")
    p = sub.add_parser("usage-strings")
    p.add_argument("plist")
    args = parser.parse_args(argv)

    try:
        if args.cmd == "plan":
            result = plan(dict(os.environ), sys.stdin.read(), adhoc=args.adhoc, no_notarize=args.no_notarize)
            print(result[args.field] if args.field else json.dumps(result, indent=2))
        elif args.cmd == "signature":
            print(check_signature(sys.stdin.read(), args.mode, args.bundle_id, args.team, args.kind))
        elif args.cmd == "requirement":
            warning = check_requirement(sys.stdin.read(), args.mode, args.bundle_id, args.team)
            print(warning or "stable: identifier and team, so permissions survive updates")
        elif args.cmd == "entitlements":
            print(check_entitlements(sys.stdin.buffer.read()))
        elif args.cmd == "spctl":
            accepted, message = explain_spctl(sys.stdin.read(), args.mode, args.what)
            print(message)
            return 0 if accepted else 1
        elif args.cmd == "notary":
            sub_id, status = check_notary(sys.stdin.read())
            print("%s %s" % (sub_id, status))
        elif args.cmd == "leaks":
            found = leaks(args.path, [n.encode() for n in args.needles])
            if found:
                raise CheckFailed("build paths inside the bundle: %s" % ", ".join(found[:10]))
            print("none")
        elif args.cmd == "usage-strings":
            print(check_usage_strings(args.plist))
    except CheckFailed as e:
        print("error: %s" % e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
