# Shared setup for the scripts in this folder. Source it; do not run it.
#
# Always use the full Xcode, even when `xcode-select` points at the Command
# Line Tools: the String Catalogs, the app bundle and the test frameworks need
# it. Set ZY_DEVELOPER_DIR to use another Xcode.
export DEVELOPER_DIR="${ZY_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [ ! -d "$DEVELOPER_DIR" ]; then
  echo "error: Xcode not found at $DEVELOPER_DIR (set ZY_DEVELOPER_DIR)" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT/ZyDive.xcodeproj"
LOCAL_XCCONFIG="$ROOT/Config/Local.xcconfig"

# The SDK lookup without --sdk fails on some setups; always name it.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
export SDK_VERSION

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "error: $1 is required ($2)" >&2; exit 1; }
}

# Value of a setting in Config/Local.xcconfig, or empty.
local_setting() {
  [ -f "$LOCAL_XCCONFIG" ] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$LOCAL_XCCONFIG" | tail -n 1
}

# Fails when an xcodebuild log contains warnings. The App Intents metadata
# tool prints one notice for every target that does not use App Intents; it is
# not a compiler warning, so it is the only line let through.
check_build_log() {
  warnings="$(grep -E '(^|[^A-Za-z])warning:' "$1" \
    | grep -v 'appintentsmetadataprocessor.*Metadata extraction skipped, no AppIntents.framework dependency found' \
    | sort -u || true)"
  if [ -n "$warnings" ]; then
    echo "error: the build has warnings (see $1):" >&2
    printf '%s\n' "$warnings" >&2
    return 1
  fi
}

# Runs xcodebuild for one scheme into build/, logging to build/logs/<name>.log.
# Usage: xcbuild <log name> <scheme> <configuration> [extra xcodebuild args...]
xcbuild() {
  name="$1"; scheme="$2"; config="$3"; shift 3
  mkdir -p "$ROOT/build/logs"
  log="$ROOT/build/logs/$name.log"
  if ! xcodebuild -project "$PROJECT" -scheme "$scheme" -configuration "$config" \
      -destination 'platform=macOS,arch=arm64' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
      "$@" build >"$log" 2>&1; then
    grep -E 'error:|BUILD FAILED' "$log" | sort -u | head -40 >&2
    echo "error: xcodebuild $scheme failed (full log: $log)" >&2
    return 1
  fi
  check_build_log "$log"
}
