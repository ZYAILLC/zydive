#!/bin/sh
# Calibration, the acceptance tasks T1–T5 and speed for one model, in one
# command. Prints tables and writes a results JSON file.
#
#   scripts/bench.sh                         the scripted model, offline, on a
#                                            simulated FixtureApp (nothing on
#                                            screen, no input, no capture)
#   scripts/bench.sh --model fake:norm1000   the scripted model answering
#                                            calibration on the 0-1000 grid
#   ZY_LIVE_TESTS=1 scripts/bench.sh --model fake --fixture live
#                                            the scripted model on the real
#                                            FixtureApp
#   ZY_LIVE_TESTS=1 scripts/bench.sh --model openai:<model>
#                                            a real model on the real FixtureApp
#                                            (any vendor of the vendor table)
#   ZY_LIVE_TESTS=1 scripts/bench.sh --model chatgpt:<model>
#                                            the ChatGPT plan, with the sign-in
#                                            made in the app
#   ZY_LIVE_TESTS=1 scripts/bench.sh --model chatgpt:<model> --voice openai
#                                            each request said aloud by this
#                                            Mac's voices (nothing is played)
#                                            and heard by OpenAI, as with
#                                            OpenAI recognition in the app
#   scripts/bench.sh --help                  every option
#
# What is sent to a real model: the built-in 1280x800 calibration picture
# and screenshots of the FixtureApp process this run starts, never another
# app or the desktop. The key (or ChatGPT sign-in) comes from the keychain
# item the app saved;
# the tool asks at the terminal before anything is sent (or pass --consent).
#
# Live runs open FixtureApp, read it through accessibility and post input to
# it (in the background: the app in front stays in front). They run only
# with ZY_LIVE_TESTS=1, set on purpose when nobody is using the Mac, and
# need Accessibility and Screen Recording for the process running this
# script. Without them the tasks are reported as skipped (exit status 3).
#
# Results go to build/bench/<date>-<model>.json unless --out is given.
# Exit status: 0 every run passed, 1 a run failed, 2 bad arguments or a
# model that cannot be used, 3 the tasks could not run here.
set -eu
. "$(dirname "$0")/env.sh"
cd "$ROOT"

LOGS="$ROOT/build/logs"
mkdir -p "$LOGS" "$ROOT/build/bench"

# Live runs need FixtureApp. Building it puts nothing on screen.
if [ "${ZY_LIVE_TESTS:-}" = 1 ] && [ -z "${ZY_FIXTURE_APP:-}" ]; then
  need xcodegen "install it with: brew install xcodegen"
  xcodegen generate --quiet --spec project.yml
  echo "==> building FixtureApp (Debug, unsigned)" >&2
  xcbuild bench-fixture FixtureApp Debug -derivedDataPath build/DerivedData-e2e CODE_SIGNING_ALLOWED=NO >&2
  ZY_FIXTURE_APP="$ROOT/build/DerivedData-e2e/Build/Products/Debug/FixtureApp.app"
  export ZY_FIXTURE_APP
fi

# Release build: the speed figures include the app's own code.
echo "==> building the bench tool (release)" >&2
if ! swift build --package-path "$ROOT/Packages/ZyKit" -c release --product zydive-bench >"$LOGS/bench-build.log" 2>&1; then
  grep -E 'error:' "$LOGS/bench-build.log" | sed 's/\x1b\[[0-9;]*m//g' | sort -u | head -40 >&2
  echo "error: building the bench tool failed (full log: $LOGS/bench-build.log)" >&2
  exit 2
fi
BIN="$(swift build --package-path "$ROOT/Packages/ZyKit" -c release --show-bin-path)/zydive-bench"

# Signed like the app when this Mac signs it (Config/Local.xcconfig): the
# keys and the ChatGPT sign-in the app saved then open without a keychain
# prompt. Unsigned, macOS asks again after every build.
IDENTITY="$(local_setting CODE_SIGN_IDENTITY)"
if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ]; then
  KEYCHAIN="$(local_setting ZY_SIGNING_KEYCHAIN)"
  PASSFILE="$HOME/Library/Application Support/zydive-local-signing/signing-keychain.pass"
  if [ -n "$KEYCHAIN" ] && [ -f "$PASSFILE" ]; then
    security unlock-keychain -p "$(cat "$PASSFILE")" "$KEYCHAIN"
  fi
  APP_ID="$(sed -n 's/^[[:space:]]*PRODUCT_BUNDLE_IDENTIFIER:[[:space:]]*//p' "$ROOT/project.yml" | head -n 1)"
  if ! codesign --force --sign "$IDENTITY" --identifier "$APP_ID" "$BIN" >"$LOGS/bench-sign.log" 2>&1; then
    echo "warning: could not sign the bench tool; macOS may ask for keychain access (log: $LOGS/bench-sign.log)" >&2
  fi
fi

exec "$BIN" "$@"
