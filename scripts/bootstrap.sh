#!/bin/sh
# Prepare this Mac for building ZyDive: choose a code signing identity, write
# Config/Local.xcconfig (not tracked) and generate ZyDive.xcodeproj.
#
#   scripts/bootstrap.sh                 first valid "Apple Development" identity
#   ZY_SIGN_IDENTITY="Apple Development: Name (TEAM)" scripts/bootstrap.sh
#                                        a specific identity (name or SHA-1)
#   scripts/bootstrap.sh --self-signed   no Apple certificate: create and use a
#                                        local self-signed identity (this Mac only)
#   scripts/bootstrap.sh --force         rewrite an existing Config/Local.xcconfig
#
# Why a fixed identity: macOS remembers Screen Recording, Accessibility and
# Microphone permission per code signature. With the same certificate every
# build has the same designated requirement, so permissions survive rebuilds.
# The chosen identity stays in Config/Local.xcconfig on this Mac only; never
# commit it.
set -eu
. "$(dirname "$0")/env.sh"
cd "$ROOT"

SELF_SIGNED=0
FORCE=0
for arg in "$@"; do
  case "$arg" in
    --self-signed) SELF_SIGNED=1 ;;
    --force) FORCE=1 ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "error: unknown option $arg" >&2; exit 2 ;;
  esac
done

need xcodegen "install it with: brew install xcodegen"

if [ -f "$LOCAL_XCCONFIG" ] && [ "$FORCE" = 0 ]; then
  echo "==> keeping $LOCAL_XCCONFIG (use --force to choose the identity again)"
else
  # Valid code signing identities as "SHA1<TAB>name" lines.
  identities() {
    security find-identity -v -p codesigning \
      | sed -n 's/^[[:space:]]*[0-9][0-9]*)[[:space:]]*\([0-9A-F]\{40\}\)[[:space:]]*"\(.*\)"$/\1	\2/p'
  }
  KEYCHAIN=""
  if [ "$SELF_SIGNED" = 1 ]; then
    HASH="$(scripts/local-identity.sh)"
    KEYCHAIN="$(scripts/local-identity.sh --keychain-path)"
    NAME="ZyDive Local Signing"
    # Xcode only finds identities in keychains on the search list.
    if ! security list-keychains -d user | grep -qF "$KEYCHAIN"; then
      # Keep every existing entry (one path per line, quoted) and append ours.
      set --
      while IFS= read -r kc; do
        kc="$(printf '%s' "$kc" | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')"
        [ -n "$kc" ] && set -- "$@" "$kc"
      done <<LIST
$(security list-keychains -d user)
LIST
      security list-keychains -d user -s "$@" "$KEYCHAIN"
      echo "    added $KEYCHAIN to your keychain search list so Xcode finds the identity"
    fi
  elif [ -n "${ZY_SIGN_IDENTITY:-}" ]; then
    LINE="$(identities | awk -F '	' -v want="$ZY_SIGN_IDENTITY" '$1 == want || $2 == want { print; exit }')"
    [ -n "$LINE" ] || { echo "error: no valid code signing identity matches ZY_SIGN_IDENTITY" >&2; exit 1; }
    HASH="${LINE%%	*}"; NAME="${LINE#*	}"
  else
    LINE="$(identities | awk -F '	' '$2 ~ /^Apple Development: / { print; exit }')"
    if [ -z "$LINE" ]; then
      echo "error: no Apple Development certificate found." >&2
      echo "       Sign in to Xcode with your Apple Account to get one, or run" >&2
      echo "       scripts/bootstrap.sh --self-signed to use a local identity." >&2
      exit 1
    fi
    HASH="${LINE%%	*}"; NAME="${LINE#*	}"
  fi
  mkdir -p Config
  {
    echo "// Written by scripts/bootstrap.sh for this Mac. Not tracked; do not commit."
    echo "// Identity: $NAME"
    echo "CODE_SIGN_IDENTITY = $HASH"
    if [ -n "$KEYCHAIN" ]; then
      echo "OTHER_CODE_SIGN_FLAGS = \$(inherited) --keychain $KEYCHAIN"
      echo "ZY_SIGNING_KEYCHAIN = $KEYCHAIN"
    fi
  } > "$LOCAL_XCCONFIG"
  echo "==> signing with \"$NAME\" (written to Config/Local.xcconfig)"
fi

xcodegen generate --quiet --spec project.yml
echo "==> generated ZyDive.xcodeproj (macOS SDK $SDK_VERSION)"
