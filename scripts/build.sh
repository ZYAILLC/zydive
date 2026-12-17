#!/bin/sh
# Build ZyDive.app (with the bundled zydive-mcp helper) and FixtureApp.app,
# signed with this Mac's identity from Config/Local.xcconfig.
#
#   scripts/build.sh                      Release build
#   ZY_CONFIGURATION=Debug scripts/build.sh
#
# Runs scripts/bootstrap.sh first when Config/Local.xcconfig is missing.
# Fails on any compiler warning. Prints where the apps are and how they are
# signed. Nothing is uploaded or notarized here.
set -eu
. "$(dirname "$0")/env.sh"
cd "$ROOT"

CONFIG="${ZY_CONFIGURATION:-Release}"
[ -f "$LOCAL_XCCONFIG" ] || scripts/bootstrap.sh
need xcodegen "install it with: brew install xcodegen"
xcodegen generate --quiet --spec project.yml

KEYCHAIN="$(local_setting ZY_SIGNING_KEYCHAIN)"
if [ -n "$KEYCHAIN" ]; then
  PASSFILE="$HOME/Library/Application Support/zydive-local-signing/signing-keychain.pass"
  [ -f "$PASSFILE" ] && security unlock-keychain -p "$(cat "$PASSFILE")" "$KEYCHAIN"
fi

echo "==> building ZyDive and FixtureApp ($CONFIG, arm64, macOS SDK $SDK_VERSION)"
xcbuild app ZyDive "$CONFIG" -derivedDataPath build/DerivedData
xcbuild fixture FixtureApp "$CONFIG" -derivedDataPath build/DerivedData

PRODUCTS="$ROOT/build/DerivedData/Build/Products/$CONFIG"
APP="$PRODUCTS/ZyDive.app"
FIXTURE="$PRODUCTS/FixtureApp.app"
HELPER="$APP/Contents/MacOS/zydive-mcp"

[ -x "$HELPER" ] || { echo "error: the zydive-mcp helper is missing from the app" >&2; exit 1; }
codesign --verify --strict --deep "$APP"
codesign --verify --strict "$FIXTURE"

identity="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -n 1)"
if [ -z "$identity" ]; then
  echo "warning: ZyDive.app is signed ad hoc; macOS will forget its permissions after every rebuild." >&2
  echo "         Run scripts/bootstrap.sh --force to pick a signing identity." >&2
fi
flags="$(codesign -dv "$APP" 2>&1 | sed -n 's/^CodeDirectory.*flags=\([^ ]*\).*/\1/p')"
case "$flags" in
  *runtime*) ;;
  *) echo "error: ZyDive.app is not signed with the hardened runtime (flags $flags)" >&2; exit 1 ;;
esac

# The app may only carry the microphone entitlement.
ents="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -convert json -o - - 2>/dev/null || echo '{}')"
if [ "$CONFIG" = Release ] && [ "$ents" != '{"com.apple.security.device.audio-input":true}' ]; then
  echo "error: unexpected entitlements: $ents" >&2
  exit 1
fi
archs="$(lipo -archs "$APP/Contents/MacOS/ZyDive")"
[ "$archs" = arm64 ] || { echo "error: expected an arm64-only binary, got: $archs" >&2; exit 1; }

echo "==> built"
echo "    $APP"
echo "    $FIXTURE"
echo "    signed by: ${identity:-ad hoc}"
echo "    requirement: $(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')"
