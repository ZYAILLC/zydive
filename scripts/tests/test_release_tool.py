"""Tests for scripts/release/release_tool.py. Run: python3 -m unittest discover -s scripts/tests

The inputs are the shapes `security`, `codesign`, `spctl` and `notarytool`
print; identities, hashes and team IDs are made up.
"""

import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "release"))
import release_tool as rt  # noqa: E402

DEV_ID_SHA = "1" * 40
DEV_SHA_A = "2" * 40
DEV_SHA_B = "3" * 40
DEV_ID = "Developer ID Application: Example Labs (ABCDE12345)"
IDENTITIES = """\
  1) %s "%s"
  2) %s "Apple Development: Someone (ZZZZZ99999)"
  3) %s "Apple Development: Someone (ZZZZZ99999)"
     3 valid identities found
""" % (DEV_ID_SHA, DEV_ID, DEV_SHA_A, DEV_SHA_B)

BUNDLE = "ai.example.app"

DEVID_CODESIGN = """\
Executable=/x/App.app/Contents/MacOS/App
Identifier=ai.example.app
Format=app bundle with Mach-O thin (arm64)
CodeDirectory v=20500 size=16818 flags=0x10000(runtime) hashes=515+7 location=embedded
Signature size=9050
Authority=Developer ID Application: Example Labs (ABCDE12345)
Authority=Developer ID Certification Authority
Authority=Apple Root CA
Timestamp=19 Dec 2026 at 10:00:00
Info.plist entries=29
TeamIdentifier=ABCDE12345
Runtime Version=27.3.0
"""

ADHOC_CODESIGN = """\
Executable=/x/App.app/Contents/MacOS/App
Identifier=ai.example.app
CodeDirectory v=20500 size=16818 flags=0x10002(adhoc,runtime) hashes=515+7 location=embedded
Signature=adhoc
TeamIdentifier=not set
"""

DEVID_REQ = ('Executable=/x/App.app/Contents/MacOS/App\n'
             'designated => identifier "ai.example.app" and anchor apple generic and '
             'certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and '
             'certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and '
             'certificate leaf[subject.OU] = ABCDE12345\n')
ADHOC_REQ = '# designated => cdhash H"704de24228250804202a56f2029ddf30b23dd29d"\n'

MIC_ONLY = b"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>"""


class PlanTests(unittest.TestCase):
    def test_full_release_needs_a_developer_id_and_a_notary_profile(self):
        env = {"ZY_RELEASE_IDENTITY": DEV_ID, "ZY_NOTARY_PROFILE": "zydive-notary"}
        p = rt.plan(env, IDENTITIES)
        self.assertEqual(p["mode"], rt.NOTARIZE)
        self.assertEqual(p["identity"], DEV_ID_SHA)  # signs by hash, never by an ambiguous name
        self.assertEqual(p["team"], "ABCDE12345")
        self.assertEqual(p["profile"], "zydive-notary")

    def test_identity_can_be_given_as_its_sha1(self):
        p = rt.plan({"ZY_RELEASE_IDENTITY": DEV_ID_SHA, "ZY_NOTARY_PROFILE": "n"}, IDENTITIES)
        self.assertEqual((p["mode"], p["name"]), (rt.NOTARIZE, DEV_ID))

    def test_without_an_identity_nothing_is_guessed(self):
        # A Developer ID exists in the keychain, but it is used only when named.
        p = rt.plan({}, IDENTITIES)
        self.assertEqual(p["mode"], rt.ERROR)
        self.assertIn("ZY_RELEASE_IDENTITY", p["why"])
        self.assertEqual(p["identity"], "")

    def test_without_a_notary_profile_the_release_stops_unless_asked_to_skip(self):
        p = rt.plan({"ZY_RELEASE_IDENTITY": DEV_ID}, IDENTITIES)
        self.assertEqual(p["mode"], rt.ERROR)
        self.assertIn("notarytool store-credentials", p["why"])
        p = rt.plan({"ZY_RELEASE_IDENTITY": DEV_ID}, IDENTITIES, no_notarize=True)
        self.assertEqual(p["mode"], rt.SIGNED)
        self.assertEqual(p["profile"], "")

    def test_an_apple_development_identity_is_refused(self):
        p = rt.plan({"ZY_RELEASE_IDENTITY": DEV_SHA_A, "ZY_NOTARY_PROFILE": "n"}, IDENTITIES)
        self.assertEqual(p["mode"], rt.ERROR)
        self.assertIn("not a Developer ID", p["why"])

    def test_a_name_shared_by_two_certificates_must_be_picked_by_hash(self):
        env = {"ZY_RELEASE_IDENTITY": "Apple Development: Someone (ZZZZZ99999)", "ZY_NOTARY_PROFILE": "n"}
        p = rt.plan(env, IDENTITIES)
        self.assertEqual(p["mode"], rt.ERROR)
        self.assertIn("SHA-1", p["why"])

    def test_an_identity_missing_from_the_keychain_is_refused(self):
        p = rt.plan({"ZY_RELEASE_IDENTITY": "Developer ID Application: Other (QQQQQ11111)",
                     "ZY_NOTARY_PROFILE": "n"}, IDENTITIES)
        self.assertEqual(p["mode"], rt.ERROR)

    def test_a_credential_in_the_profile_variable_is_refused_and_not_echoed(self):
        secret = "abcd-efgh-ijkl-mnop pass word"
        p = rt.plan({"ZY_RELEASE_IDENTITY": DEV_ID, "ZY_NOTARY_PROFILE": secret}, IDENTITIES)
        self.assertEqual(p["mode"], rt.ERROR)
        self.assertNotIn(secret, json.dumps(p))

    def test_adhoc_mode_needs_no_identity_and_ignores_the_variables(self):
        p = rt.plan({"ZY_RELEASE_IDENTITY": DEV_ID, "ZY_NOTARY_PROFILE": "n"}, IDENTITIES, adhoc=True)
        self.assertEqual((p["mode"], p["identity"], p["profile"]), (rt.ADHOC, "-", ""))
        p = rt.plan({}, "", adhoc=True)
        self.assertEqual(p["mode"], rt.ADHOC)

    def test_adhoc_and_no_notarize_conflict(self):
        self.assertEqual(rt.plan({}, IDENTITIES, adhoc=True, no_notarize=True)["mode"], rt.ERROR)

    def test_plan_cli_prints_one_field(self):
        out = io.StringIO()
        env = {"ZY_RELEASE_IDENTITY": DEV_ID, "ZY_NOTARY_PROFILE": "zydive-notary"}
        with mock.patch.dict(os.environ, env, clear=True), \
                mock.patch.object(sys, "stdin", io.StringIO(IDENTITIES)), redirect_stdout(out):
            self.assertEqual(rt.main(["plan", "--field", "identity"]), 0)
        self.assertEqual(out.getvalue().strip(), DEV_ID_SHA)


class SignatureTests(unittest.TestCase):
    def test_developer_id_signature_with_runtime_and_timestamp_passes(self):
        summary = rt.check_signature(DEVID_CODESIGN, rt.NOTARIZE, BUNDLE, "ABCDE12345")
        self.assertIn("Developer ID Application", summary)

    def test_missing_hardened_runtime_fails(self):
        text = DEVID_CODESIGN.replace("flags=0x10000(runtime)", "flags=0x0(none)")
        with self.assertRaisesRegex(rt.CheckFailed, "hardened runtime"):
            rt.check_signature(text, rt.NOTARIZE, BUNDLE, "ABCDE12345")

    def test_missing_timestamp_fails(self):
        text = DEVID_CODESIGN.replace("Timestamp=19 Dec 2026 at 10:00:00\n", "Signed Time=19 Dec 2026\n")
        with self.assertRaisesRegex(rt.CheckFailed, "timestamp"):
            rt.check_signature(text, rt.NOTARIZE, BUNDLE, "ABCDE12345")

    def test_other_team_fails(self):
        with self.assertRaisesRegex(rt.CheckFailed, "team"):
            rt.check_signature(DEVID_CODESIGN, rt.SIGNED, BUNDLE, "QQQQQ11111")

    def test_apple_development_certificate_fails_in_release_modes(self):
        text = DEVID_CODESIGN.replace("Developer ID Application: Example Labs", "Apple Development: Someone") \
            .replace("Developer ID Certification Authority", "Apple Worldwide Developer Relations Certification Authority")
        with self.assertRaisesRegex(rt.CheckFailed, "not a Developer ID"):
            rt.check_signature(text, rt.SIGNED, BUNDLE)

    def test_adhoc_signature_fails_in_release_modes_and_passes_in_adhoc_mode(self):
        with self.assertRaisesRegex(rt.CheckFailed, "ad hoc"):
            rt.check_signature(ADHOC_CODESIGN, rt.NOTARIZE, BUNDLE)
        self.assertEqual(rt.check_signature(ADHOC_CODESIGN, rt.ADHOC, BUNDLE), "ad hoc")

    def test_linker_placeholder_signature_fails(self):
        text = ADHOC_CODESIGN.replace("flags=0x10002(adhoc,runtime)", "flags=0x20002(adhoc,linker-signed)")
        with self.assertRaises(rt.CheckFailed):
            rt.check_signature(text, rt.ADHOC, BUNDLE)

    def test_wrong_identifier_fails_and_helper_lives_under_the_app_identifier(self):
        with self.assertRaisesRegex(rt.CheckFailed, "bundle identifier"):
            rt.check_signature(DEVID_CODESIGN.replace("Identifier=ai.example.app", "Identifier=App"),
                               rt.NOTARIZE, BUNDLE, "ABCDE12345")
        helper = DEVID_CODESIGN.replace("Identifier=ai.example.app", "Identifier=ai.example.app.mcp")
        rt.check_signature(helper, rt.NOTARIZE, BUNDLE, "ABCDE12345", kind="helper")
        with self.assertRaises(rt.CheckFailed):
            rt.check_signature(helper.replace("ai.example.app.mcp", "tool"), rt.NOTARIZE, BUNDLE, kind="helper")

    def test_unsigned_file_fails(self):
        with self.assertRaisesRegex(rt.CheckFailed, "no code signature"):
            rt.check_signature("/x/ZyDive.dmg: code object is not signed at all\n", rt.ADHOC, BUNDLE, kind="dmg")


class RequirementTests(unittest.TestCase):
    def test_developer_id_requirement_names_identifier_and_team(self):
        self.assertEqual(rt.check_requirement(DEVID_REQ, rt.NOTARIZE, BUNDLE, "ABCDE12345"), "")

    def test_hash_pinned_requirement_fails_for_release_and_warns_for_adhoc(self):
        with self.assertRaisesRegex(rt.CheckFailed, "survive"):
            rt.check_requirement(ADHOC_REQ, rt.SIGNED, BUNDLE)
        self.assertIn("forgets", rt.check_requirement(ADHOC_REQ, rt.ADHOC, BUNDLE))

    def test_requirement_for_another_identifier_or_team_fails(self):
        with self.assertRaises(rt.CheckFailed):
            rt.check_requirement(DEVID_REQ, rt.NOTARIZE, "ai.example.other", "ABCDE12345")
        with self.assertRaisesRegex(rt.CheckFailed, "pins team"):
            rt.check_requirement(DEVID_REQ, rt.NOTARIZE, BUNDLE, "QQQQQ11111")
        with self.assertRaisesRegex(rt.CheckFailed, "pin the team"):
            rt.check_requirement(DEVID_REQ.replace(" and certificate leaf[subject.OU] = ABCDE12345", ""),
                                 rt.NOTARIZE, BUNDLE)


class EntitlementTests(unittest.TestCase):
    def test_microphone_only_passes(self):
        rt.check_entitlements(MIC_ONLY)

    def test_any_extra_entitlement_fails(self):
        for extra in ("com.apple.security.get-task-allow", "com.apple.security.automation.apple-events",
                      "com.apple.security.cs.disable-library-validation", "com.apple.security.app-sandbox"):
            xml = MIC_ONLY.replace(b"<true/></dict>", b"<true/><key>%s</key><true/></dict>" % extra.encode())
            with self.assertRaisesRegex(rt.CheckFailed, "extra"):
                rt.check_entitlements(xml)

    def test_missing_microphone_or_none_fails(self):
        with self.assertRaises(rt.CheckFailed):
            rt.check_entitlements(b"")
        with self.assertRaisesRegex(rt.CheckFailed, "missing"):
            rt.check_entitlements(MIC_ONLY.replace(b"device.audio-input", b"device.camera"))


class GatekeeperTests(unittest.TestCase):
    def test_notarized_developer_id_is_accepted(self):
        out = "/x/ZyDive.app: accepted\nsource=Notarized Developer ID\norigin=%s\n" % DEV_ID
        self.assertEqual(rt.explain_spctl(out, rt.NOTARIZE, "app")[0], True)

    def test_unnotarized_developer_id_is_explained(self):
        out = "/x/ZyDive.dmg: rejected\nsource=Unnotarized Developer ID\norigin=%s\n" % DEV_ID
        accepted, message = rt.explain_spctl(out, rt.SIGNED, "DMG")
        self.assertFalse(accepted)
        self.assertIn("not notarized", message)
        self.assertIn("as expected", message)

    def test_adhoc_rejection_is_explained_and_is_a_failure_for_a_release(self):
        accepted, message = rt.explain_spctl("/x/ZyDive.app: rejected\n", rt.ADHOC, "app")
        self.assertFalse(accepted)
        self.assertIn("ad-hoc", message)
        accepted, message = rt.explain_spctl("/x/ZyDive.app: rejected\nsource=no usable signature\n",
                                             rt.NOTARIZE, "app")
        self.assertFalse(accepted)
        self.assertNotIn("as expected", message)

    def test_acceptance_from_another_source_is_not_enough(self):
        out = "/x/ZyDive.app: accepted\nsource=Apple System\n"
        self.assertFalse(rt.explain_spctl(out, rt.NOTARIZE, "app")[0])

    def test_spctl_cli_exit_status_follows_the_verdict(self):
        for text, code in (("x: accepted\nsource=Notarized Developer ID\n", 0), ("x: rejected\n", 1)):
            with mock.patch.object(sys, "stdin", io.StringIO(text)), redirect_stdout(io.StringIO()):
                self.assertEqual(rt.main(["spctl", "--mode", "notarize", "--what", "app"]), code)


class NotaryTests(unittest.TestCase):
    def test_accepted_submission(self):
        text = json.dumps({"id": "abc-123", "status": "Accepted", "message": "Processing complete"})
        self.assertEqual(rt.check_notary(text), ("abc-123", "Accepted"))

    def test_invalid_submission_and_garbage_fail(self):
        with self.assertRaisesRegex(rt.CheckFailed, "Invalid"):
            rt.check_notary(json.dumps({"id": "abc-123", "status": "Invalid", "message": "Processing complete"}))
        with self.assertRaisesRegex(rt.CheckFailed, "JSON"):
            rt.check_notary("Error: HTTP status code: 401. Unable to authenticate.")
        with self.assertRaises(rt.CheckFailed):
            rt.check_notary("")


class BundleContentTests(unittest.TestCase):
    def test_leaks_finds_build_paths_in_any_file(self):
        with tempfile.TemporaryDirectory() as d:
            app = Path(d) / "App.app" / "Contents"
            (app / "MacOS").mkdir(parents=True)
            (app / "MacOS" / "App").write_bytes(b"\x00binary\x00/Users/builder/src/zydive/App.swift\x00")
            (app / "Info.plist").write_bytes(b"<plist/>")
            os.symlink("/Users/builder", str(app / "link"))
            found = rt.leaks(Path(d) / "App.app", [b"/Users/builder", b""])
            self.assertEqual(found, ["Contents/MacOS/App"])
            self.assertEqual(rt.leaks(Path(d) / "App.app", [b"/Users/other"]), [])

    def test_leaks_cli_fails_on_a_match(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "f").write_bytes(b"/Users/builder/x")
            err = io.StringIO()
            with redirect_stderr(err), redirect_stdout(io.StringIO()):
                self.assertEqual(rt.main(["leaks", d, "/Users/builder"]), 1)
            self.assertIn("build paths", err.getvalue())

    def test_usage_strings_must_explain_each_permission(self):
        import plistlib
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "Info.plist"
            info = {k: "why" for k in rt.USAGE_KEYS}
            info.update(CFBundleIdentifier=BUNDLE, CFBundleShortVersionString="1.0", CFBundleVersion="7")
            path.write_bytes(plistlib.dumps(info))
            self.assertEqual(rt.check_usage_strings(str(path)), "ai.example.app 1.0 (7)")
            info["NSScreenCaptureUsageDescription"] = " "
            path.write_bytes(plistlib.dumps(info))
            with self.assertRaisesRegex(rt.CheckFailed, "NSScreenCaptureUsageDescription"):
                rt.check_usage_strings(str(path))


if __name__ == "__main__":
    unittest.main()
