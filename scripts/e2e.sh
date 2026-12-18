#!/bin/sh
# End-to-end tests against the real FixtureApp, then the parity suites.
#
#   ZY_LIVE_TESTS=1 scripts/e2e.sh                run every end-to-end suite
#   ZY_LIVE_TESTS=1 scripts/e2e.sh --filter NAME  only the suites or tests
#                                                 matching NAME
#   scripts/e2e.sh --no-parity                    leave out the parity suites
#
# Steps: build FixtureApp and the test runner, check that the process
# running this script may use Accessibility and Screen Recording, run the
# end-to-end suites, print each scenario's result and time, then run
# `scripts/test.sh parity`.
#
# The end-to-end tests put windows on screen, post input to them and
# capture them, so they run only with ZY_LIVE_TESTS=1, set on purpose when
# nobody is using the Mac. They start their own FixtureApp processes (and
# small test apps) and read, capture and drive only those, never other
# apps. Most of them leave FixtureApp behind the app in front; the takeover
# tests briefly bring their own window to the front and move the real
# pointer over it, then put the front app and the pointer back. The task
# tests use a scripted model: nothing is sent to any model.
#
# Without ZY_LIVE_TESTS=1, without one of the two permissions, or while the
# screen is locked or the display asleep, nothing is tested live: the script
# says SKIPPED with the reason and exits with status 3, never as a pass. A
# failure exits with status 1.
#
# Live tests run one at a time (--no-parallel): they share the screen, the
# pointer and the front app; the live suites also take one lock between
# them, so they never overlap even in a parallel run. Do not start two
# live runs at once.
set -eu
. "$(dirname "$0")/env.sh"
cd "$ROOT"

FILTER="EndToEndTests"
PARITY=1
while [ $# -gt 0 ]; do
  case "$1" in
    --filter) FILTER="${2:?--filter needs a name}"; shift 2 ;;
    --no-parity) PARITY=0; shift ;;
    *) echo "usage: scripts/e2e.sh [--filter NAME] [--no-parity]" >&2; exit 2 ;;
  esac
done

LOGS="$ROOT/build/logs"
mkdir -p "$LOGS" "$ROOT/build/tools"

need xcodegen "install it with: brew install xcodegen"
xcodegen generate --quiet --spec project.yml

echo "==> building FixtureApp (Debug, unsigned)"
xcbuild e2e-fixture FixtureApp Debug -derivedDataPath build/DerivedData-e2e CODE_SIGNING_ALLOWED=NO
ZY_FIXTURE_APP="$ROOT/build/DerivedData-e2e/Build/Products/Debug/FixtureApp.app"
export ZY_FIXTURE_APP
[ -x "$ZY_FIXTURE_APP/Contents/MacOS/FixtureApp" ] || { echo "error: FixtureApp was not built" >&2; exit 1; }
# Every test quits the FixtureApp it started; a run that was killed half way
# may still leave one behind. Only this build's FixtureApp is quit.
quit_leftover_fixtures() { pkill -f "^$ZY_FIXTURE_APP/Contents/MacOS/FixtureApp" 2>/dev/null || true; }
quit_leftover_fixtures

echo "==> permissions of the process running the tests, and the screen"
CHECK="$ROOT/build/tools/zy-permissions"
if [ ! -x "$CHECK" ] || [ "$ROOT/scripts/tools/permissions.swift" -nt "$CHECK" ]; then
  xcrun --sdk macosx swiftc -O -o "$CHECK" "$ROOT/scripts/tools/permissions.swift" >"$LOGS/permissions-tool.log" 2>&1 \
    || { cat "$LOGS/permissions-tool.log" >&2; echo "error: could not build the permission check" >&2; exit 1; }
fi
PERMS="$("$CHECK")"
echo "    $PERMS"
SKIP=""
case "$PERMS" in *accessibility=1*) ;; *) SKIP="no Accessibility permission (System Settings > Privacy & Security > Accessibility, for the app running this script)" ;; esac
case "$PERMS" in *screen_recording=1*) ;; *) SKIP="${SKIP:+$SKIP; }no Screen Recording permission (System Settings > Privacy & Security > Screen & System Audio Recording)" ;; esac
case "$PERMS" in *screen_locked=1*) SKIP="${SKIP:+$SKIP; }the screen is locked (nothing can be captured, and accessibility shows no windows)" ;; esac
case "$PERMS" in *display_asleep=1*) SKIP="${SKIP:+$SKIP; }the display is asleep" ;; esac
if [ "${ZY_LIVE_TESTS:-}" != 1 ]; then
  SKIP="${SKIP:+$SKIP; }ZY_LIVE_TESTS is not 1 (live tests open windows and drive them; run them when nobody uses the Mac)"
fi

if [ -n "$SKIP" ]; then
  # The suites still build, and each live test reports itself as skipped.
  ZY_LIVE_TESTS=0 "$ROOT/scripts/test.sh" swift --filter "$FILTER" || true
  echo "SKIPPED end-to-end tests: $SKIP"
  if [ "$PARITY" = 1 ]; then ZY_LIVE_TESTS=0 "$ROOT/scripts/test.sh" parity; fi
  echo "==> end-to-end: SKIPPED, nothing was tested live"
  exit 3
fi

status=0
"$ROOT/scripts/test.sh" swift --no-parallel --filter "$FILTER" || status=$?

quit_leftover_fixtures
echo "==> end-to-end scenarios"
LOG="$LOGS/swift-test.log.txt"
# One line per test: result and how long it took; then the scenario times
# the task tests print themselves.
NAME='[A-Za-z0-9_]+\([^)]*\)'
sed -nE "s/^✔ Test ($NAME).* passed after ([0-9.]+) seconds.*/    PASS  \\1  \\2 s/p; s/^✘ Test ($NAME).* failed after ([0-9.]+) seconds.*/    FAIL  \\1  \\2 s/p; s/^➜ Test ($NAME) skipped.*/    SKIP  \\1/p" "$LOG" | sort -u
grep -E '^E2E-(TIMING|NOTE) ' "$LOG" | sed 's/^/    /' || true

if [ "$PARITY" = 1 ]; then
  ZY_LIVE_TESTS=0 "$ROOT/scripts/test.sh" parity || status=1
fi
if [ "$status" -ne 0 ]; then
  echo "error: end-to-end tests failed (full log: $LOG)" >&2
  exit 1
fi
echo "==> end-to-end: passed"
