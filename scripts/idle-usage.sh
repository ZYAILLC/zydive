#!/bin/sh
# CPU and memory of the built app while it sits idle, read with ps.
#
#   ZY_LIVE_TESTS=1 scripts/idle-usage.sh [SECONDS]     default 30
#
# Starts build/DerivedData/Build/Products/Release/ZyDive.app (run
# scripts/build.sh first), waits 5 seconds for it to settle, then reads
# `ps -o %cpu=,rss=` once a second for SECONDS seconds and prints the median
# and highest CPU and memory, then quits the app. Nothing is captured: the
# app does not capture the screen while idle, and this script only reads
# ps. It does show the app's island on screen, so it runs only with
# ZY_LIVE_TESTS=1, set on purpose when nobody is using the Mac.
#
# Targets: CPU below 1 %, memory below 150 MB.
set -eu
. "$(dirname "$0")/env.sh"
cd "$ROOT"

SECONDS_TO_READ="${1:-30}"
APP="$ROOT/build/DerivedData/Build/Products/Release/ZyDive.app"
if [ "${ZY_LIVE_TESTS:-}" != 1 ]; then
  echo "SKIPPED idle usage: ZY_LIVE_TESTS is not 1 (the app shows its island on screen)"
  exit 3
fi
[ -x "$APP/Contents/MacOS/ZyDive" ] || { echo "error: $APP not found; run scripts/build.sh first" >&2; exit 1; }
if pgrep -x ZyDive >/dev/null 2>&1; then
  echo "error: ZyDive is already running; quit it first" >&2
  exit 1
fi

"$APP/Contents/MacOS/ZyDive" >/dev/null 2>&1 &
PID=$!
trap 'kill -TERM "$PID" 2>/dev/null || true' EXIT INT TERM
sleep 5
SAMPLES=""
i=0
while [ "$i" -lt "$SECONDS_TO_READ" ]; do
  line="$(ps -o %cpu=,rss= -p "$PID" || true)"
  [ -n "$line" ] || { echo "error: ZyDive ended early" >&2; exit 1; }
  SAMPLES="$SAMPLES$line
"
  sleep 1
  i=$((i + 1))
done
printf '%s' "$SAMPLES" | awk '
  function median(a, count,   i, j, t) {
    for (i = 0; i < count; i++)
      for (j = i + 1; j < count; j++)
        if (a[j] < a[i]) { t = a[i]; a[i] = a[j]; a[j] = t }
    if (count % 2) return a[int(count / 2)]
    return (a[count / 2 - 1] + a[count / 2]) / 2
  }
  BEGIN { k = 0 }
  NF == 2 { cpu[k] = $1 + 0; mem[k] = $2 / 1024; k++ }
  END {
    for (x = 0; x < k; x++) {
      if (cpu[x] > cmax) cmax = cpu[x]
      if (mem[x] > mmax) mmax = mem[x]
    }
    printf "idle CPU: median %.2f %%, highest %.2f %% (target < 1 %%)\n", median(cpu, k), cmax
    printf "idle memory: median %.1f MB, highest %.1f MB (target < 150 MB)\n", median(mem, k), mmax
    printf "%d samples, one a second\n", k
  }'
