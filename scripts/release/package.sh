#!/bin/sh
# Portions derived from Freefall (MIT). See NOTICE.
#
# Build the ZyDive release DMG: clean Release archive, Developer ID signature
# with the hardened runtime and a secure timestamp, notarization, stapling,
# and Gatekeeper (spctl) checks on the app and the DMG.
#
#   scripts/release/package.sh                 full release (needs both variables below)
#   scripts/release/package.sh --no-notarize   Developer ID signature, stop before notarization
#   scripts/release/package.sh --adhoc         local test build: ad-hoc signature, no notarization
#   scripts/release/package.sh --skip-tests    leave out scripts/test.sh (not allowed for a full release)
#
# Environment (names only; the values are never written to a file):
#   ZY_RELEASE_IDENTITY   "Developer ID Application: Name (TEAMID)" or its SHA-1,
#                         as listed by `security find-identity -v -p codesigning`
#   ZY_NOTARY_PROFILE     name of a notarytool keychain profile, created once with
#                         `xcrun notarytool store-credentials <name>`; the Apple
#                         Account password or API key stays in the keychain
#   ZY_RELEASE_ALLOW_DIRTY=1
#                         allow a full release from a working tree with changes
#   ZY_UPDATE_SIGNING_KEY path of the update signing key, outside the repository
#                         (scripts/release/update_manifest.py keygen). When set, a
#                         full release also writes ZyDive-<version>.zip and the
#                         signed update manifest latest.json for the in-app update.
#   ZY_RELEASE_REPO       owner/name of the GitHub repository the release is
#                         published to (default zyaiteamofficial/zydive)
#
# The first Developer ID signature may make macOS ask whether codesign may use
# the key; choose "Always Allow". Output goes to build/release/out/:
# ZyDive-<version>.dmg and SHA256SUMS. The archive with debug symbols stays in
# build/release/ZyDive.xcarchive. Only --adhoc and --no-notarize builds are
# expected to fail the Gatekeeper checks; the script says why and exits 0,
# marking the DMG as not for distribution.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/env.sh
. "$HERE/../env.sh"
# env.sh derives the repository root from the calling script's folder, one
# level up; this script lives two levels down.
ROOT="$(cd "$HERE/../.." && pwd)"
PROJECT="$ROOT/ZyDive.xcodeproj"
cd "$ROOT"

TOOL="$HERE/release_tool.py"
WORK="$ROOT/build/release"
OUT="$WORK/out"
ARCHIVE="$WORK/ZyDive.xcarchive"
STAGE="$WORK/stage"
MNT="$WORK/mnt"
ENTITLEMENTS="$ROOT/App/Main/ZyDive.entitlements"

ADHOC=0
NO_NOTARIZE=0
SKIP_TESTS=0
for arg in "$@"; do
  case "$arg" in
    --adhoc) ADHOC=1 ;;
    --no-notarize) NO_NOTARIZE=1 ;;
    --skip-tests) SKIP_TESTS=1 ;;
    -h|--help) sed -n '2,34p' "$0"; exit 0 ;;
    *) echo "error: unknown option $arg (see --help)" >&2; exit 2 ;;
  esac
done

step() { printf '\n==> %s\n' "$*"; }
fail() { printf '\nerror: %s\n' "$*" >&2; exit 1; }
tool() { python3 "$TOOL" "$@"; }

[ "$(uname -m)" = arm64 ] || fail "release builds are made on Apple silicon"
need xcodegen "install it with: brew install xcodegen"
START=$(date +%s)

# ---------------------------------------------------------------- plan
set --
[ "$ADHOC" = 1 ] && set -- "$@" --adhoc
[ "$NO_NOTARIZE" = 1 ] && set -- "$@" --no-notarize
IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
PLAN="$(printf '%s\n' "$IDENTITIES" | tool plan "$@")"
field() { printf '%s' "$PLAN" | python3 -c 'import json,sys; print(json.load(sys.stdin)[sys.argv[1]])' "$1"; }
MODE="$(field mode)"
IDENTITY="$(field identity)"
TEAM="$(field team)"
PROFILE="$(field profile)"
[ "$MODE" != error ] || fail "$(field why)"
step "Release plan: $MODE"
echo "    $(field why)"
[ "$MODE" = adhoc ] || echo "    identity: $(field name)"
[ "$MODE" != notarize ] || echo "    notary profile: $PROFILE"

COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
DIRTY="$(git status --porcelain 2>/dev/null || true)"
if [ "$MODE" = notarize ]; then
  [ "$SKIP_TESTS" = 0 ] || fail "--skip-tests is not allowed for a release that will be notarized"
  if [ -n "$DIRTY" ] && [ "${ZY_RELEASE_ALLOW_DIRTY:-0}" != 1 ]; then
    fail "the working tree has uncommitted changes; commit them so the DMG matches commit $COMMIT (or set ZY_RELEASE_ALLOW_DIRTY=1)"
  fi
fi
[ -z "$DIRTY" ] || echo "    note: building from a working tree with uncommitted changes (commit $COMMIT)"
if [ "$MODE" = notarize ]; then
  # Fail now, not after the build, when the profile is missing or its
  # credentials no longer work. notarytool reads them from the keychain.
  xcrun notarytool history --keychain-profile "$PROFILE" --output-format json >/dev/null 2>&1 \
    || fail "notarytool cannot use the keychain profile \"$PROFILE\"; create it with \`xcrun notarytool store-credentials $PROFILE\`"
fi

if [ "$MODE" = adhoc ]; then
  SIGN_ARGS="--force --options runtime --timestamp=none --sign -"
else
  SIGN_ARGS="--force --options runtime --timestamp --sign $IDENTITY"
fi
# shellcheck disable=SC2086  # IDENTITY is a 40-digit SHA-1, never spaces
sign() { codesign $SIGN_ARGS "$@"; }

# ---------------------------------------------------------------- clean, test
step "Clean build/release"
rm -rf "$WORK"
mkdir -p "$WORK" "$OUT" "$ROOT/build/logs"

if [ "$SKIP_TESTS" = 1 ]; then
  step "Tests: SKIPPED (--skip-tests)"
else
  step "Tests (scripts/test.sh)"
  "$ROOT/scripts/test.sh"
fi

# ---------------------------------------------------------------- archive
step "Release archive (arm64, macOS SDK $SDK_VERSION)"
xcodegen generate --quiet --spec project.yml
LOG="$ROOT/build/logs/release-archive.log"
# Signing is done below, by this script, so the archive is built unsigned:
# the result does not depend on Config/Local.xcconfig or Xcode's signing setup.
if ! xcodebuild -project "$PROJECT" -scheme ZyDive -configuration Release \
    -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
    -derivedDataPath "$WORK/DerivedData" ARCHS=arm64 CODE_SIGNING_ALLOWED=NO \
    archive >"$LOG" 2>&1; then
  grep -E 'error:|ARCHIVE FAILED' "$LOG" | sort -u | head -40 >&2
  fail "xcodebuild archive failed (full log: $LOG)"
fi
check_build_log "$LOG"
rm -rf "$WORK/DerivedData"

mkdir -p "$STAGE"
APP="$STAGE/ZyDive.app"
ditto "$ARCHIVE/Products/Applications/ZyDive.app" "$APP"
xattr -cr "$APP"
INFO="$APP/Contents/Info.plist"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw -o - "$INFO")"
VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$INFO")"
BUILD="$(plutil -extract CFBundleVersion raw -o - "$INFO")"
SUMMARY="$(tool usage-strings "$INFO")"
echo "    $SUMMARY"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/ZyDive")"
[ "$ARCHS" = arm64 ] || fail "expected an arm64-only binary, got: $ARCHS"

step "No build paths inside the app"
ROOT_P="$(cd "$ROOT" && pwd -P)"
HOME_P="$(cd "$HOME" && pwd -P)"
LEAKS="$(tool leaks "$APP" "$ROOT" "$ROOT_P" "$HOME" "$HOME_P")"
echo "    $LEAKS"

# ---------------------------------------------------------------- sign
step "Sign ($MODE)"
# Inside out: nested code first, then the app, which seals them. The bundled
# zydive-mcp helper needs no entitlements; the app gets only the microphone.
for item in "$APP"/Contents/Frameworks/* "$APP"/Contents/MacOS/*; do
  [ -e "$item" ] || continue
  [ "$item" = "$APP/Contents/MacOS/ZyDive" ] && continue
  sign "$item"
  SIG="$(codesign -dvvv "$item" 2>&1 | tool signature --mode "$MODE" --bundle-id "$BUNDLE_ID" --team "$TEAM" --kind helper)"
  echo "    signed $(basename "$item"): $SIG"
  [ -z "$(codesign -d --entitlements - --xml "$item" 2>/dev/null)" ] || fail "$(basename "$item") must not carry entitlements"
done
sign --entitlements "$ENTITLEMENTS" "$APP"

step "Verify the app's signature"
VERIFY="$(codesign --verify --strict --deep --verbose=2 "$APP" 2>&1)" \
  || { printf '%s\n' "$VERIFY" >&2; fail "the signed app does not verify"; }
printf '%s\n' "$VERIFY" | sed "s|$ROOT/||g; s/^/    /"
SIG="$(codesign -dvvv "$APP" 2>&1 | tool signature --mode "$MODE" --bundle-id "$BUNDLE_ID" --team "$TEAM")"
echo "    signature: $SIG"
ENTS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | tool entitlements)"
echo "    entitlements: $ENTS"
REQ_NOTE="$(codesign -d -r- "$APP" 2>&1 | tool requirement --mode "$MODE" --bundle-id "$BUNDLE_ID" --team "$TEAM")"
echo "    requirement: $REQ_NOTE"
echo "    designated => $(codesign -d -r- "$APP" 2>&1 | sed -n 's/^#* *designated => //p')"

# ---------------------------------------------------------------- notarize
notarize() {  # file label
  result="$WORK/notary-$2.json"
  echo "    submitting $(basename "$1") to Apple's notary service (profile $PROFILE); this usually takes a few minutes"
  xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --timeout 30m \
    --output-format json >"$result" || true
  if ! summary="$(tool notary <"$result")"; then
    id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id",""))' "$result" 2>/dev/null || true)"
    if [ -n "$id" ]; then
      xcrun notarytool log "$id" --keychain-profile "$PROFILE" "$WORK/notary-$2-log.json" >/dev/null 2>&1 || true
      fail "notarization of $(basename "$1") failed; Apple's log: $WORK/notary-$2-log.json"
    fi
    fail "notarization of $(basename "$1") failed: $(cat "$result")"
  fi
  echo "    accepted: $summary"
}

if [ "$MODE" = notarize ]; then
  step "Notarize and staple the app"
  ZIP="$WORK/ZyDive-notarize.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  notarize "$ZIP" app
  rm -f "$ZIP"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
else
  step "Notarize: SKIPPED ($MODE mode)"
fi

# ---------------------------------------------------------------- DMG
DMG="$OUT/ZyDive-$VERSION.dmg"
step "Build $(basename "$DMG")"
DMGROOT="$WORK/dmgroot"
mkdir -p "$DMGROOT"
ditto "$APP" "$DMGROOT/ZyDive.app"
ln -s /Applications "$DMGROOT/Applications"
cp "$ROOT/NOTICE" "$DMGROOT/NOTICE.txt"
hdiutil create -quiet -volname ZyDive -srcfolder "$DMGROOT" -fs APFS -format ULMO -ov "$DMG"
rm -rf "$DMGROOT"
sign --identifier "$BUNDLE_ID.dmg" "$DMG"
SIG="$(codesign -dvvv "$DMG" 2>&1 | tool signature --mode "$MODE" --bundle-id "$BUNDLE_ID" --team "$TEAM" --kind dmg)"
echo "    signature: $SIG"
hdiutil verify -quiet "$DMG"

if [ "$MODE" = notarize ]; then
  step "Notarize and staple the DMG"
  notarize "$DMG" dmg
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
fi

# ---------------------------------------------------------------- Gatekeeper
step "Gatekeeper checks"
mkdir -p "$MNT"
hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint "$MNT" "$DMG"
trap 'hdiutil detach -quiet "$MNT" 2>/dev/null || hdiutil detach -quiet -force "$MNT" 2>/dev/null || true' EXIT INT TERM
codesign --verify --strict --deep "$MNT/ZyDive.app" || fail "the app inside the DMG does not verify"
echo "    the app inside the DMG verifies (codesign --verify --strict --deep)"

REJECTED=0
gatekeeper() {  # label, then the spctl arguments
  what="$1"; shift
  echo "    \$ spctl $*" | sed "s|$ROOT/||g"
  out="$(spctl "$@" 2>&1 || true)"
  printf '%s\n' "$out" | sed "s|$ROOT/||g; s/^/      /"
  if message="$(printf '%s\n' "$out" | tool spctl --mode "$MODE" --what "$what")"; then
    echo "    PASS $message"
  else
    if [ "$MODE" = notarize ]; then echo "    FAIL $message"; else echo "    REJECTED $message"; fi
    REJECTED=$((REJECTED + 1))
  fi
}
gatekeeper "app (staged)" -a -vv "$APP"
gatekeeper "app (in the DMG)" -a -vv -t execute "$MNT/ZyDive.app"
gatekeeper "DMG" -a -vv -t open --context context:primary-signature "$DMG"
hdiutil detach -quiet "$MNT"
trap - EXIT INT TERM

UPDATE_ZIP=""
if [ "$MODE" = notarize ] && [ -n "${ZY_UPDATE_SIGNING_KEY:-}" ]; then
  step "Update archive and signed update manifest"
  UPDATE_ZIP="$OUT/ZyDive-$VERSION.zip"
  python3 "$HERE/update_manifest.py" zip --app "$APP" --out "$UPDATE_ZIP" >/dev/null
  python3 "$HERE/update_manifest.py" make --archive "$UPDATE_ZIP" --app "$APP" --team "$TEAM" \
    --repo "${ZY_RELEASE_REPO:-zyaiteamofficial/zydive}" --out "$OUT/latest.json"
  echo "    upload $(basename "$UPDATE_ZIP") and latest.json to the release with the DMG"
elif [ -n "${ZY_UPDATE_SIGNING_KEY:-}" ]; then
  step "Update manifest: SKIPPED (only notarized releases are offered as updates)"
fi

( cd "$OUT" && shasum -a 256 "$(basename "$DMG")" ${UPDATE_ZIP:+"$(basename "$UPDATE_ZIP")"} > SHA256SUMS )

# ---------------------------------------------------------------- summary
END=$(date +%s)
step "Built $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '), $((END - START)) s)"
echo "    $BUNDLE_ID $VERSION ($BUILD), commit $COMMIT"
sed 's/^/    sha256 /' "$OUT/SHA256SUMS"
if [ "$MODE" = notarize ]; then
  [ "$REJECTED" = 0 ] || fail "Gatekeeper rejected $REJECTED check(s); do not publish this DMG"
  echo "    Developer ID signed, notarized and stapled; Gatekeeper accepts the app and the DMG."
  exit 0
fi
echo "    NOT FOR DISTRIBUTION: $MODE build, $REJECTED of 3 Gatekeeper checks rejected it (see above)."
if [ "$MODE" = adhoc ]; then
  echo "    $REQ_NOTE"
  echo "    For a release: set ZY_RELEASE_IDENTITY to your Developer ID Application identity"
  echo "    and ZY_NOTARY_PROFILE to a profile made with \`xcrun notarytool store-credentials\`."
else
  echo "    For a release: set ZY_NOTARY_PROFILE (\`xcrun notarytool store-credentials <name>\`) and run again without --no-notarize."
fi
