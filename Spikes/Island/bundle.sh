#!/bin/sh
# Build the spike and wrap it in build/IslandSpike.app (LSUIElement agent app).
# Signing: ISLAND_SIGN_IDENTITY (SHA-1 hash or name) if set; otherwise the
# first "Apple Development" identity in the keychain; otherwise ad-hoc.
# A stable identity keeps the Screen Recording grant across rebuilds.
set -eu
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

xcrun --sdk macosx swift build -c release
BIN="$(xcrun --sdk macosx swift build -c release --show-bin-path)/IslandSpike"

APP=build/IslandSpike.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/IslandSpike"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>ai.z-y.zydive.island-spike</string>
  <key>CFBundleName</key><string>Island Spike</string>
  <key>CFBundleDisplayName</key><string>ZyDive Island Spike</string>
  <key>CFBundleExecutable</key><string>IslandSpike</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

IDENTITY="${ISLAND_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/ { print $2; exit }')"
fi
if [ -n "$IDENTITY" ] && codesign --force --timestamp=none --sign "$IDENTITY" "$APP" 2>/dev/null; then
  echo "signed with identity ${IDENTITY}"
else
  codesign --force --sign - "$APP"
  echo "signed ad-hoc (no usable Apple Development identity)"
fi
codesign --verify --strict "$APP"
echo "built $APP"
