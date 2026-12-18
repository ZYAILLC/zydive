"""Tests for scripts/release/update_manifest.py. Run: python3 -m unittest discover -s scripts/tests

Keys here are RFC 8032's published test keys or generated in a temporary
folder; none is a release key.
"""

import base64
import binascii
import io
import json
import os
import plistlib
import stat
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "release"))
import update_manifest as um  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent.parent
FIXTURE = ROOT / "Packages" / "ZyKit" / "Tests" / "fixtures" / "update" / "latest.json"

# RFC 8032, section 7.1: TEST 1, 2 and 3 (secret key, public key, message, signature).
VECTORS = [
    (
        "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
        "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
        "",
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
    ),
    (
        "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
        "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
        "72",
        "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00",
    ),
    (
        "c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7",
        "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025",
        "af82",
        "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a",
    ),
]
TEST_SEED = binascii.unhexlify(VECTORS[1][0])

INFO = {"CFBundleIdentifier": "ai.example.sample", "CFBundleShortVersionString": "1.1.0", "LSMinimumSystemVersion": "26.0"}


def fixture_manifest():
    return um.build_manifest(
        INFO, 1234, "ab" * 32, "TEAMAAAA01",
        "https://github.com/example/sample/releases/download/v1.1.0/Sample-1.1.0.zip",
        "https://github.com/example/sample/releases/tag/v1.1.0", "2026-12-19")


class Ed25519Tests(unittest.TestCase):
    def test_rfc8032_vectors(self):
        for secret, public, message, signature in VECTORS:
            secret, public, message, signature = (binascii.unhexlify(x) for x in (secret, public, message, signature))
            self.assertEqual(um.public_key(secret), public)
            self.assertEqual(um.sign(secret, message), signature)
            self.assertTrue(um.verify(public, message, signature))

    def test_changed_message_key_or_signature_fails(self):
        secret, public, message, signature = (binascii.unhexlify(x) for x in VECTORS[2])
        self.assertFalse(um.verify(public, message + b"!", signature))
        self.assertFalse(um.verify(binascii.unhexlify(VECTORS[0][1]), message, signature))
        bad = bytearray(signature)
        bad[5] ^= 1
        self.assertFalse(um.verify(public, message, bytes(bad)))
        self.assertFalse(um.verify(public, message, signature[:63]))
        # s >= L is rejected (signature malleability).
        s = int.from_bytes(signature[32:], "little") + um._L
        self.assertFalse(um.verify(public, message, signature[:32] + int.to_bytes(s, 32, "little")))


class ManifestTests(unittest.TestCase):
    def test_the_swift_fixture_is_what_the_tool_writes(self):
        # Ed25519 signatures are deterministic, so the fixture is reproducible.
        self.assertEqual(um.envelope(fixture_manifest(), TEST_SEED), FIXTURE.read_bytes())

    def test_envelope_verifies_and_round_trips(self):
        data = um.envelope(fixture_manifest(), TEST_SEED)
        manifest = um.read_envelope(data, um.public_key(TEST_SEED))
        self.assertEqual(manifest, fixture_manifest())
        doc = json.loads(data)
        self.assertEqual(set(doc), {"schema", "manifest", "signature"})
        self.assertEqual(json.loads(doc["manifest"])["version"], "1.1.0")

    def test_tampering_or_another_key_is_refused(self):
        data = um.envelope(fixture_manifest(), TEST_SEED)
        doc = json.loads(data)
        doc["manifest"] = doc["manifest"].replace('"size":1234', '"size":1235')
        with self.assertRaises(um.Failure):
            um.read_envelope(json.dumps(doc).encode(), um.public_key(TEST_SEED))
        with self.assertRaises(um.Failure):
            um.read_envelope(data, binascii.unhexlify(VECTORS[0][1]))

    def test_manifest_fields_are_checked(self):
        good = dict(
            info=INFO, archive_size=10, archive_sha256="ab" * 32, team="TEAMAAAA01",
            url="https://github.com/o/r/releases/download/v1.1.0/A.zip",
            notes_url="https://github.com/o/r/releases/tag/v1.1.0", published="2026-12-19")
        um.build_manifest(**good)
        for change in (
            {"info": dict(INFO, CFBundleShortVersionString="1.1")},
            {"info": dict(INFO, LSMinimumSystemVersion="latest")},
            {"info": dict(INFO, CFBundleIdentifier="a b")},
            {"team": "TEAMAAAA0"},
            {"url": "http://github.com/o/r/A.zip"},
            {"url": "https://github.com/o/r/A.dmg"},
            {"notes_url": "ftp://x"},
            {"archive_size": 0},
            {"archive_sha256": "AB" * 32},
            {"published": "19.12.2026"},
        ):
            with self.subTest(change=change):
                with self.assertRaises(um.Failure):
                    um.build_manifest(**dict(good, **change))


class CompiledKeysTests(unittest.TestCase):
    def test_keys_are_read_from_the_swift_list(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "UpdateKeys.swift"
            key = base64.b64encode(um.public_key(TEST_SEED)).decode()
            path.write_text('public static let trusted: [String] = [\n    "%s",\n]\n' % key)
            self.assertEqual(um.compiled_keys(path), {key})
            self.assertEqual(um.compiled_keys(Path(tmp) / "missing.swift"), set())
        # This checkout's list holds only well-formed keys.
        for key in um.compiled_keys():
            self.assertEqual(len(base64.b64decode(key)), 32)


class KeyFileTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_keygen_writes_a_private_file_once(self):
        path = self.home / "keys" / "update.key"
        public = um.generate_key(path, repo=self.home / "repo", entropy=lambda n: TEST_SEED)
        self.assertEqual(public, um.public_key(TEST_SEED))
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(path.parent.stat().st_mode), 0o700)
        self.assertEqual(um.read_key(path, repo=self.home / "repo"), TEST_SEED)
        with self.assertRaises(um.Failure):
            um.generate_key(path, repo=self.home / "repo")

    def test_the_key_may_not_live_in_the_repository(self):
        repo = self.home / "repo"
        repo.mkdir()
        with self.assertRaises(um.Failure):
            um.generate_key(repo / "sub" / "update.key", repo=repo)
        self.assertFalse((repo / "sub").exists())
        with self.assertRaises(um.Failure):
            um.read_key(repo / "update.key", repo=repo)
        with self.assertRaises(um.Failure):
            um.check_outside_repo(ROOT / "update.key")

    def test_a_readable_key_file_is_refused(self):
        path = self.home / "update.key"
        path.write_text(base64.b64encode(TEST_SEED).decode())
        os.chmod(path, 0o644)
        with self.assertRaises(um.Failure):
            um.read_key(path, repo=self.home / "repo")
        os.chmod(path, 0o600)
        self.assertEqual(um.read_key(path, repo=self.home / "repo"), TEST_SEED)

    def test_the_key_path_comes_from_the_environment(self):
        with self.assertRaises(um.Failure):
            um.key_path({})
        with self.assertRaises(um.Failure):
            um.key_path({um.KEY_ENV: "relative/key"})
        self.assertEqual(um.key_path({um.KEY_ENV: str(self.home / "k")}), self.home / "k")

    def test_make_and_verify_commands(self):
        key = self.home / "update.key"
        um.generate_key(key, repo=self.home / "repo", entropy=lambda n: TEST_SEED)
        app = self.home / "Sample.app" / "Contents"
        app.mkdir(parents=True)
        with open(app / "Info.plist", "wb") as f:
            plistlib.dump(INFO, f)
        archive = self.home / "Sample-1.1.0.zip"
        archive.write_bytes(b"zip bytes")
        out = self.home / "latest.json"
        with mock.patch.dict(os.environ, {um.KEY_ENV: str(key)}), redirect_stdout(io.StringIO()):
            self.assertEqual(um.main([
                "make", "--archive", str(archive), "--app", str(self.home / "Sample.app"), "--team", "TEAMAAAA01",
                "--repo", "example/sample", "--published", "2026-12-19", "--out", str(out),
                "--allow-untrusted-key"]), 0)
        # Without the flag, a key the app does not list is refused.
        with mock.patch.dict(os.environ, {um.KEY_ENV: str(key)}), redirect_stderr(io.StringIO()) as err:
            self.assertEqual(um.main([
                "make", "--archive", str(archive), "--app", str(self.home / "Sample.app"), "--team", "TEAMAAAA01",
                "--repo", "example/sample", "--out", str(self.home / "other.json")]), 1)
        self.assertIn("UpdateKeys.swift", err.getvalue())
        self.assertFalse((self.home / "other.json").exists())
        manifest = um.read_envelope(out.read_bytes(), um.public_key(TEST_SEED))
        self.assertEqual(manifest["url"], "https://github.com/example/sample/releases/download/v1.1.0/Sample-1.1.0.zip")
        self.assertEqual(manifest["size"], len(b"zip bytes"))
        public = base64.b64encode(um.public_key(TEST_SEED)).decode()
        with redirect_stdout(io.StringIO()):
            self.assertEqual(um.main(["verify", str(out), "--public-key", public, "--archive", str(archive)]), 0)
        archive.write_bytes(b"other bytes")
        with redirect_stderr(io.StringIO()) as err:
            self.assertEqual(um.main(["verify", str(out), "--public-key", public, "--archive", str(archive)]), 1)
        self.assertIn("error:", err.getvalue())


if __name__ == "__main__":
    unittest.main()
