#!/usr/bin/env python3
"""Sign the update manifest (`latest.json`) that the app checks for new versions.

Python 3.9 standard library only. Ed25519 (RFC 8032) is implemented below
because the standard library has none; it is the RFC's reference algorithm,
checked against the RFC's test vectors (scripts/tests/test_update_manifest.py)
and against CryptoKit in the Swift tests.

The private key never enters the repository: it lives in a file outside it,
named by the environment variable ZY_UPDATE_SIGNING_KEY, created 0600 in a
0700 folder. Back that file up somewhere safe: a lost key means installed
copies can no longer verify updates, and a leaked key lets anyone who also
controls the release downloads ship an update.

  update_manifest.py keygen
        Create a new key at $ZY_UPDATE_SIGNING_KEY (never overwrites) and print
        the public key and the line to put into AppCore/Update/UpdateKeys.swift.
  update_manifest.py public-key
        Print the public key of $ZY_UPDATE_SIGNING_KEY.
  update_manifest.py zip --app APP --out FILE
        Pack the (notarized, stapled) app for updates: ditto -c -k --keepParent.
  update_manifest.py make --archive ZIP --app APP --team TEAMID
                          (--repo OWNER/NAME | --url URL --notes-url URL)
                          [--min-system 26.0] [--published YYYY-MM-DD] --out latest.json
        Sign a manifest for ZIP. Version, bundle id and minimum macOS come
        from APP's Info.plist; size and SHA-256 from ZIP. Refuses a key whose
        public half is not in UpdateKeys.swift (the app would refuse it too)
        unless --allow-untrusted-key is given.
  update_manifest.py verify FILE --public-key BASE64 [--archive ZIP]
        Check a latest.json: signature, fields, and the archive's size and hash.

The signed manifest is a compact JSON object with sorted keys:
  schema 1, app, version, minimum_system, url, size, sha256, team_id,
  published, notes_url.
latest.json wraps its exact bytes: {"schema": 1, "manifest": "<the JSON as a
string>", "signature": "<base64 Ed25519 signature>"}. The signature covers
SIGNING_CONTEXT followed by the manifest bytes.

This implementation is not constant-time. It runs once per release on the
releaser's own Mac, where a timing attack on it is not a practical threat.
"""

import argparse
import base64
import binascii
import datetime
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

KEY_ENV = "ZY_UPDATE_SIGNING_KEY"
SIGNING_CONTEXT = b"app-update-manifest/1\n"
SCHEMA = 1
MANIFEST_KEYS = {
    "schema", "app", "version", "minimum_system", "url", "size", "sha256", "team_id", "published", "notes_url",
}
ENVELOPE_KEYS = {"schema", "manifest", "signature"}
VERSION_RE = re.compile(r"(0|[1-9]\d{0,5})\.(0|[1-9]\d{0,5})\.(0|[1-9]\d{0,5})")
SYSTEM_RE = re.compile(r"(0|[1-9]\d{0,2})(\.(0|[1-9]\d{0,2})){0,2}")
TEAM_RE = re.compile(r"[A-Z0-9]{10}")
SHA_RE = re.compile(r"[0-9a-f]{64}")
BUNDLE_ID_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9.-]{0,154}")
REPO_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}")
ARCHIVE_NAME_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}\.zip")
MAX_ARCHIVE = 2 * 1024 * 1024 * 1024
REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KEYS_SWIFT = REPO_ROOT / "Packages" / "ZyKit" / "Sources" / "AppCore" / "Update" / "UpdateKeys.swift"


class Failure(Exception):
    pass


# ---------------------------------------------------------------- Ed25519 (RFC 8032, section 6)

_P = 2 ** 255 - 19
_L = 2 ** 252 + 27742317777372353535851937790883648493
_D = -121665 * pow(121666, _P - 2, _P) % _P
_SQRT_M1 = pow(2, (_P - 1) // 4, _P)


def _sha512(data):
    return hashlib.sha512(data).digest()


def _add(a, b):
    x = (a[1] - a[0]) * (b[1] - b[0]) % _P
    y = (a[1] + a[0]) * (b[1] + b[0]) % _P
    c = 2 * a[3] * b[3] * _D % _P
    d = 2 * a[2] * b[2] % _P
    e, f, g, h = y - x, d - c, d + c, y + x
    return (e * f % _P, g * h % _P, f * g % _P, e * h % _P)


def _mul(s, point):
    result = (0, 1, 1, 0)
    while s > 0:
        if s & 1:
            result = _add(result, point)
        point = _add(point, point)
        s >>= 1
    return result


def _equal(a, b):
    return (a[0] * b[2] - b[0] * a[2]) % _P == 0 and (a[1] * b[2] - b[1] * a[2]) % _P == 0


def _recover_x(y, sign):
    if y >= _P:
        return None
    x2 = (y * y - 1) * pow(_D * y * y + 1, _P - 2, _P)
    if x2 == 0:
        return None if sign else 0
    x = pow(x2, (_P + 3) // 8, _P)
    if (x * x - x2) % _P != 0:
        x = x * _SQRT_M1 % _P
    if (x * x - x2) % _P != 0:
        return None
    if (x & 1) != sign:
        x = _P - x
    return x


_GY = 4 * pow(5, _P - 2, _P) % _P
_GX = _recover_x(_GY, 0)
_G = (_GX, _GY, 1, _GX * _GY % _P)


def _compress(point):
    zinv = pow(point[2], _P - 2, _P)
    x = point[0] * zinv % _P
    y = point[1] * zinv % _P
    return int.to_bytes(y | ((x & 1) << 255), 32, "little")


def _decompress(data):
    if len(data) != 32:
        return None
    y = int.from_bytes(data, "little")
    sign = y >> 255
    y &= (1 << 255) - 1
    x = _recover_x(y, sign)
    if x is None:
        return None
    return (x, y, 1, x * y % _P)


def _expand(seed):
    if len(seed) != 32:
        raise Failure("an Ed25519 private key is 32 bytes")
    h = _sha512(seed)
    a = int.from_bytes(h[:32], "little")
    a &= (1 << 254) - 8
    a |= 1 << 254
    return a, h[32:]


def public_key(seed):
    a, _ = _expand(seed)
    return _compress(_mul(a, _G))


def sign(seed, message):
    a, prefix = _expand(seed)
    public = _compress(_mul(a, _G))
    r = int.from_bytes(_sha512(prefix + message), "little") % _L
    big_r = _compress(_mul(r, _G))
    h = int.from_bytes(_sha512(big_r + public + message), "little") % _L
    s = (r + h * a) % _L
    return big_r + int.to_bytes(s, 32, "little")


def verify(public, message, signature):
    if len(public) != 32 or len(signature) != 64:
        return False
    a = _decompress(public)
    r = _decompress(signature[:32])
    if a is None or r is None:
        return False
    s = int.from_bytes(signature[32:], "little")
    if s >= _L:
        return False
    h = int.from_bytes(_sha512(signature[:32] + public + message), "little") % _L
    return _equal(_mul(s, _G), _add(r, _mul(h, a)))


# ---------------------------------------------------------------- the key file

def key_path(environ=None):
    env = os.environ if environ is None else environ
    raw = env.get(KEY_ENV, "").strip()
    if not raw:
        raise Failure("set %s to the path of the update signing key (a file outside the repository)" % KEY_ENV)
    path = Path(os.path.expanduser(raw))
    if not path.is_absolute():
        raise Failure("%s must be an absolute path" % KEY_ENV)
    return path


def check_outside_repo(path, repo=REPO_ROOT):
    resolved = path.resolve()
    root = repo.resolve()
    if resolved == root or root in resolved.parents:
        raise Failure("the signing key must live outside the repository, not at %s" % path)


def generate_key(path, repo=REPO_ROOT, entropy=os.urandom):
    check_outside_repo(path, repo)
    if path.exists() or path.is_symlink():
        raise Failure("%s already exists; a new key would orphan every copy that trusts the old one" % path)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    seed = entropy(32)
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(base64.b64encode(seed).decode("ascii") + "\n")
    return public_key(seed)


def read_key(path, repo=REPO_ROOT):
    check_outside_repo(path, repo)
    try:
        st = os.lstat(str(path))
    except FileNotFoundError:
        raise Failure("no signing key at %s (create one with: update_manifest.py keygen)" % path) from None
    if not (st.st_mode & 0o170000) == 0o100000:
        raise Failure("%s is not a regular file" % path)
    if st.st_mode & 0o077:
        raise Failure("%s can be read by other users; run chmod 600 on it" % path)
    try:
        seed = base64.b64decode(path.read_text().strip(), validate=True)
    except (binascii.Error, ValueError):
        raise Failure("%s does not hold a base64 key" % path) from None
    if len(seed) != 32:
        raise Failure("%s does not hold an Ed25519 key" % path)
    return seed


def compiled_keys(path=KEYS_SWIFT):
    """The base64 public keys listed in UpdateKeys.swift."""
    try:
        text = path.read_text(encoding="utf-8")
    except OSError:
        return set()
    return set(re.findall(r'"([A-Za-z0-9+/]{43}=)"', text))


def swift_line(public):
    return '"%s",' % base64.b64encode(public).decode("ascii")


# ---------------------------------------------------------------- manifest

def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def app_info(app):
    plist = Path(app) / "Contents" / "Info.plist"
    try:
        with open(plist, "rb") as f:
            info = plistlib.load(f)
    except (OSError, plistlib.InvalidFileException):
        raise Failure("cannot read %s" % plist) from None
    return info


def check_https(url, what):
    if not re.fullmatch(r"https://[A-Za-z0-9.-]+(/[^\s\"\\]*)?", url or ""):
        raise Failure("%s must be an https address, got %r" % (what, url))


def build_manifest(info, archive_size, archive_sha256, team, url, notes_url, published, min_system=None):
    version = info.get("CFBundleShortVersionString")
    app = info.get("CFBundleIdentifier")
    minimum = min_system or info.get("LSMinimumSystemVersion")
    if not isinstance(version, str) or not VERSION_RE.fullmatch(version):
        raise Failure("CFBundleShortVersionString %r is not a version like 1.2.3" % version)
    if not isinstance(app, str) or not BUNDLE_ID_RE.fullmatch(app):
        raise Failure("CFBundleIdentifier %r is not a bundle identifier" % app)
    if not isinstance(minimum, str) or not SYSTEM_RE.fullmatch(minimum):
        raise Failure("the minimum macOS %r is not like 26.0 (pass --min-system)" % minimum)
    if not TEAM_RE.fullmatch(team or ""):
        raise Failure("the team id %r is not 10 letters and digits" % team)
    if not SHA_RE.fullmatch(archive_sha256):
        raise Failure("bad SHA-256")
    if not 0 < archive_size <= MAX_ARCHIVE:
        raise Failure("the archive size %d is out of range" % archive_size)
    check_https(url, "the download address")
    if not url.endswith(".zip"):
        raise Failure("the download address must name a .zip file")
    check_https(notes_url, "the release notes address")
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", published):
        raise Failure("the publication date must look like 2026-12-19")
    return {
        "schema": SCHEMA,
        "app": app,
        "version": version,
        "minimum_system": minimum,
        "url": url,
        "size": archive_size,
        "sha256": archive_sha256,
        "team_id": team,
        "published": published,
        "notes_url": notes_url,
    }


def manifest_bytes(manifest):
    return json.dumps(manifest, sort_keys=True, separators=(",", ":"), ensure_ascii=True).encode("utf-8")


def envelope(manifest, seed):
    raw = manifest_bytes(manifest)
    signature = sign(seed, SIGNING_CONTEXT + raw)
    doc = {"schema": SCHEMA, "manifest": raw.decode("utf-8"), "signature": base64.b64encode(signature).decode("ascii")}
    return (json.dumps(doc, sort_keys=True, indent=2) + "\n").encode("utf-8")


def read_envelope(data, public):
    """The manifest inside `data` after checking its signature with `public`."""
    try:
        doc = json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        raise Failure("not JSON") from None
    if not isinstance(doc, dict) or set(doc) != ENVELOPE_KEYS or doc["schema"] != SCHEMA:
        raise Failure("not a schema 1 update file")
    raw = doc["manifest"]
    if not isinstance(raw, str) or not isinstance(doc["signature"], str):
        raise Failure("manifest and signature must be strings")
    try:
        signature = base64.b64decode(doc["signature"], validate=True)
    except (binascii.Error, ValueError):
        raise Failure("the signature is not base64") from None
    if not verify(public, SIGNING_CONTEXT + raw.encode("utf-8"), signature):
        raise Failure("the signature does not verify with this public key")
    manifest = json.loads(raw)
    if not isinstance(manifest, dict) or set(manifest) != MANIFEST_KEYS:
        raise Failure("the manifest has unexpected fields")
    return manifest


# ---------------------------------------------------------------- commands

def cmd_keygen(args):
    path = key_path()
    public = generate_key(path)
    print("created %s (mode 600); back it up somewhere safe and never commit it" % path)
    print("public key: %s" % base64.b64encode(public).decode("ascii"))
    print("add this line to UpdateKeys.trusted in Packages/ZyKit/Sources/AppCore/Update/UpdateKeys.swift:")
    print("    " + swift_line(public))
    return 0


def cmd_public_key(args):
    print(base64.b64encode(public_key(read_key(key_path()))).decode("ascii"))
    return 0


def cmd_zip(args):
    app = Path(args.app)
    if not (app / "Contents" / "Info.plist").is_file():
        raise Failure("%s is not an app bundle" % app)
    out = Path(args.out)
    if out.exists():
        out.unlink()
    subprocess.run(["/usr/bin/ditto", "-c", "-k", "--keepParent", str(app), str(out)], check=True)
    print(out)
    return 0


def cmd_make(args):
    seed = read_key(key_path())
    public = base64.b64encode(public_key(seed)).decode("ascii")
    if public not in compiled_keys() and not args.allow_untrusted_key:
        raise Failure(
            "the app does not list this key's public key (%s) in UpdateKeys.swift, so it would refuse the "
            "manifest; add it and rebuild, or pass --allow-untrusted-key for a test" % public)
    archive = Path(args.archive)
    if not ARCHIVE_NAME_RE.fullmatch(archive.name):
        raise Failure("the archive must be a .zip with a plain file name, got %s" % archive.name)
    info = app_info(args.app)
    version = info.get("CFBundleShortVersionString", "")
    if args.repo:
        if not REPO_RE.fullmatch(args.repo):
            raise Failure("--repo must look like owner/name")
        url = args.url or "https://github.com/%s/releases/download/v%s/%s" % (args.repo, version, archive.name)
        notes = args.notes_url or "https://github.com/%s/releases/tag/v%s" % (args.repo, version)
    else:
        if not args.url or not args.notes_url:
            raise Failure("give --repo, or both --url and --notes-url")
        url, notes = args.url, args.notes_url
    published = args.published or datetime.date.today().isoformat()
    manifest = build_manifest(
        info, archive.stat().st_size, sha256_file(archive), args.team, url, notes, published, args.min_system)
    data = envelope(manifest, seed)
    read_envelope(data, public_key(seed))
    Path(args.out).write_bytes(data)
    print("signed %s %s -> %s" % (manifest["app"], manifest["version"], args.out))
    return 0


def cmd_verify(args):
    try:
        public = base64.b64decode(args.public_key, validate=True)
    except (binascii.Error, ValueError):
        raise Failure("--public-key is not base64") from None
    manifest = read_envelope(Path(args.file).read_bytes(), public)
    if args.archive:
        archive = Path(args.archive)
        if archive.stat().st_size != manifest["size"]:
            raise Failure("the archive is %d bytes, the manifest says %d" % (archive.stat().st_size, manifest["size"]))
        if sha256_file(archive) != manifest["sha256"]:
            raise Failure("the archive's SHA-256 differs from the manifest's")
    print("verified %s %s" % (manifest["app"], manifest["version"]))
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("keygen").set_defaults(func=cmd_keygen)
    sub.add_parser("public-key").set_defaults(func=cmd_public_key)
    z = sub.add_parser("zip")
    z.add_argument("--app", required=True)
    z.add_argument("--out", required=True)
    z.set_defaults(func=cmd_zip)
    m = sub.add_parser("make")
    m.add_argument("--archive", required=True)
    m.add_argument("--app", required=True)
    m.add_argument("--team", required=True)
    m.add_argument("--repo")
    m.add_argument("--url")
    m.add_argument("--notes-url")
    m.add_argument("--min-system")
    m.add_argument("--published")
    m.add_argument("--out", required=True)
    m.add_argument("--allow-untrusted-key", action="store_true", help="sign with a key the app does not list (tests)")
    m.set_defaults(func=cmd_make)
    v = sub.add_parser("verify")
    v.add_argument("file")
    v.add_argument("--public-key", required=True)
    v.add_argument("--archive")
    v.set_defaults(func=cmd_verify)
    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except Failure as error:
        print("error: %s" % error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
