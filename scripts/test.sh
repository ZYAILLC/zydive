#!/bin/sh
# Run the checks that must pass before every commit.
#
#   scripts/test.sh            everything: source rules, string tables, script
#                              self-tests, Swift tests (all suites), app build
#   scripts/test.sh parity     only the parity suites against Freefall's data
#   scripts/test.sh swift [ARGS...]
#                              only the Swift tests; ARGS go to `swift test`
#                              (for example: scripts/test.sh swift --filter ExecutionPermitTests)
#
# Parity suites are Swift Testing suites whose type name ends in
# "ParityTests" (for example `struct GateParityTests`); `parity` selects them
# with `swift test --filter ParityTests`.
#
# Warnings fail the run, except in the LegacyCapture target, which keeps
# code carried over from Freefall unchanged. Tests that need a permission this
# process lacks print "SKIPPED <test>: <reason>" and are reported as skipped,
# never as passed. Set ZY_SKIP_APP_BUILD=1 to leave out the Xcode build.
set -eu
. "$(dirname "$0")/env.sh"
cd "$ROOT"

MODE="${1:-all}"
[ $# -gt 0 ] && shift
PKG="$ROOT/Packages/ZyKit"
LOGS="$ROOT/build/logs"
mkdir -p "$LOGS"

step() { echo "==> $*"; }

swift_build() {
  step "swift build --build-tests (Packages/ZyKit)"
  if ! swift build --package-path "$PKG" --build-tests >"$LOGS/swift-build.log" 2>&1; then
    grep -E 'error:' "$LOGS/swift-build.log" | sed 's/\x1b\[[0-9;]*m//g' | sort -u | head -40 >&2
    echo "error: swift build failed (full log: $LOGS/swift-build.log)" >&2
    exit 1
  fi
  warnings="$(sed 's/\x1b\[[0-9;]*m//g' "$LOGS/swift-build.log" | grep -E '(^|[^A-Za-z])warning:' | sort -u || true)"
  strict="$(printf '%s\n' "$warnings" | grep -v '/Sources/LegacyCapture/' | grep -v '^$' || true)"
  legacy="$(printf '%s\n' "$warnings" | grep '/Sources/LegacyCapture/' || true)"
  [ -z "$legacy" ] || { echo "    LegacyCapture warnings (allowed, Swift 5 code kept as-is):"; printf '%s\n' "$legacy" | sed 's/^/      /'; }
  if [ -n "$strict" ]; then
    printf '%s\n' "$strict" >&2
    echo "error: warnings in the Swift package (see $LOGS/swift-build.log)" >&2
    exit 1
  fi
}

# Runs `swift test --skip-build` with the given arguments and summarizes.
swift_test() {
  log="$LOGS/swift-test.log"
  status=0
  swift test --package-path "$PKG" --skip-build "$@" >"$log" 2>&1 || status=$?
  sed 's/\x1b\[[0-9;]*m//g' "$log" > "$log.txt"
  grep -E '^SKIPPED ' "$log.txt" | sort -u | sed 's/^/    /' || true
  grep -E '✘|failed|error:' "$log.txt" | grep -vE 'with 0 failures|0 issues' | head -60 >&2 || true
  passed="$(grep -E '^✔ Test run with [0-9]+ tests? ' "$log.txt" | sed -E 's/^✔ Test run with ([0-9]+) tests?.*/\1/' | awk '{s+=$1} END {print s+0}')"
  # XCTest suites, if any: the count after each bundle's "All tests" line.
  xctests="$(awk '/Test Suite .All tests. (passed|failed)/ { getline; if (match($0, /Executed [0-9]+ test/)) { split(substr($0, RSTART, RLENGTH), w, " "); s += w[2] } } END { print s + 0 }' "$log.txt")"
  passed=$((passed + xctests))
  skipped="$(grep -cE '^➜ Test .* skipped' "$log.txt" || true)"
  passed=$((passed - skipped))
  sed -nE 's/^➜ Test (.*) skipped: "?([^"]*)"?$/    SKIPPED \1: \2/p' "$log.txt"
  failed_runs="$(grep -cE '^✘ Test run with' "$log.txt" || true)"
  if [ "$status" -ne 0 ] || [ "$failed_runs" -ne 0 ]; then
    echo "error: Swift tests failed (full log: $log)" >&2
    exit 1
  fi
  echo "    $passed Swift tests passed, $skipped skipped"
  SWIFT_TESTS_PASSED="$passed"
}

case "$MODE" in
  parity)
    swift_build
    step "parity suites (swift test --filter ParityTests)"
    swift_test --filter ParityTests
    if [ "${SWIFT_TESTS_PASSED:-0}" -eq 0 ]; then
      echo "    no parity suites yet"
    fi
    ;;
  swift)
    swift_build
    step "swift test $*"
    swift_test "$@"
    ;;
  all)
    step "source rules"
    python3 scripts/check_source.py
    step "string tables"
    python3 scripts/check_strings.py
    step "script self-tests"
    python3 -m unittest discover -q -s scripts/tests 2>"$LOGS/python-tests.log" \
      || { cat "$LOGS/python-tests.log" >&2; exit 1; }
    tail -n 3 "$LOGS/python-tests.log" | grep -E '^Ran' | sed 's/^/    /'
    swift_build
    step "swift test (all suites)"
    swift_test
    if [ "${ZY_SKIP_APP_BUILD:-0}" = 1 ]; then
      echo "SKIPPED app build: ZY_SKIP_APP_BUILD=1"
    else
      need xcodegen "install it with: brew install xcodegen"
      step "app build check (Debug, unsigned)"
      xcodegen generate --quiet --spec project.yml
      xcbuild check-app ZyDive Debug -derivedDataPath build/DerivedData-check CODE_SIGNING_ALLOWED=NO
      xcbuild check-fixture FixtureApp Debug -derivedDataPath build/DerivedData-check CODE_SIGNING_ALLOWED=NO
      echo "    ZyDive, zydive-mcp and FixtureApp compile without warnings"
    fi
    echo "==> all checks passed"
    ;;
  *)
    echo "usage: scripts/test.sh [parity | swift [ARGS...]]" >&2
    exit 2
    ;;
esac
