#!/bin/sh
# Integration tests against the real FixtureApp.
#
#   ZY_LIVE_TESTS=1 scripts/e2e.sh                build FixtureApp (Debug) and
#                                                 run every end-to-end suite
#   ZY_LIVE_TESTS=1 scripts/e2e.sh --filter NAME  only the suites or tests
#                                                 matching NAME
#
# Without ZY_LIVE_TESTS=1 every live test is reported as SKIPPED: they put
# windows on screen, so they run only when the person at the Mac asks for it.
#
# The tests start their own FixtureApp processes and small test apps, drive
# them through accessibility and input events, and check what arrived. They
# read and drive only those processes, never other apps. Their windows show
# for the few seconds each test runs; the takeover tests briefly bring their
# own window to the front and move the real pointer over it, then put the
# front app and the pointer back. The tests need
# Accessibility permission for the process running them (Terminal, or the
# tool that started this script); without it they are reported as SKIPPED
# with the reason, never as passed.
#
# With ZY_LIVE_TESTS=1 the tests run one at a time (--no-parallel): live
# suites share the screen, the pointer and the front app, and run side by
# side they would get in each other's way. The live suites also take one
# lock between them, so they never overlap even in a parallel run.
set -eu
. "$(dirname "$0")/env.sh"
cd "$ROOT"

FILTER="EndToEndTests"
if [ "${1:-}" = "--filter" ] && [ -n "${2:-}" ]; then
  FILTER="$2"
fi

need xcodegen "install it with: brew install xcodegen"
xcodegen generate --quiet --spec project.yml

echo "==> building FixtureApp (Debug, unsigned)"
xcbuild e2e-fixture FixtureApp Debug -derivedDataPath build/DerivedData-e2e CODE_SIGNING_ALLOWED=NO

ZY_FIXTURE_APP="$ROOT/build/DerivedData-e2e/Build/Products/Debug/FixtureApp.app"
export ZY_FIXTURE_APP
[ -x "$ZY_FIXTURE_APP/Contents/MacOS/FixtureApp" ] || { echo "error: FixtureApp was not built" >&2; exit 1; }

if [ "${ZY_LIVE_TESTS:-}" = 1 ]; then
  exec "$ROOT/scripts/test.sh" swift --no-parallel --filter "$FILTER"
fi
exec "$ROOT/scripts/test.sh" swift --filter "$FILTER"
