#!/bin/zsh
#
# Runs Pondscroll's tests the way this machine needs them run, and keeps the
# evidence when something fails.
#
# Three things it exists to stop happening again, all of them learned the hard
# way on 2026-08-07:
#
#   1. Xcode sizes parallel workers from `hw.ncpu`, which is 10 here — but this
#      is a fanless MacBook Air M4 with four performance cores. Five simulator
#      clones thrash: the same PerformanceTests cases varied 27-51% run to run
#      at five workers versus 1-2.6% at two, and `testOpeningAndClosing
#      TheReaderStaysResponsive` ran within 10% of its own 15s ceiling. Those
#      tripwires start reporting host load rather than the app.
#
#   2. PondscrollTests shares URLProtocol stubs and a global URLSession, so it
#      must run serially. That is recorded in Pondscroll.xctestplan, but a
#      `-parallel-testing-enabled YES` on the command line overrides the plan
#      and fails about eighteen tests that have nothing wrong with them. This
#      script simply never passes that flag.
#
#   3. A failure's message lives in the result bundle, not in stdout. Xcode
#      writes one to DerivedData automatically but keeps only a couple, so a
#      later run destroys the bundle of the run you actually cared about — and
#      an intermittent failure that takes an hour to reproduce is then gone.
#      Every run here gets its own timestamped bundle that nothing overwrites.
#
# Usage:
#   scripts/run-tests.sh                 # UI tests, iPhone
#   scripts/run-tests.sh ui ipad         # UI tests, iPad
#   scripts/run-tests.sh unit            # unit tests, iPhone simulator
#   scripts/run-tests.sh unit mac        # unit tests, macOS
#   scripts/run-tests.sh all             # unit then UI, iPhone
#   REPEAT=5 scripts/run-tests.sh ui     # repeat, keeping every bundle
#
set -u
cd "$(dirname "$0")/.."

TARGETS="${1:-ui}"
DEVICE="${2:-iphone}"
REPEAT="${REPEAT:-1}"
WORKERS="${WORKERS:-2}"

case "$DEVICE" in
  iphone) DESTINATION='platform=iOS Simulator,name=iPhone 17'; SIM="iPhone 17" ;;
  ipad)   DESTINATION='platform=iOS Simulator,name=iPad Pro 11-inch (M5)'; SIM="iPad Pro 11-inch (M5)" ;;
  mac)    DESTINATION='platform=macOS'; SIM="" ;;
  *) print -u2 "unknown device '$DEVICE' (want: iphone, ipad, mac)"; exit 2 ;;
esac

RESULTS="TestResults"
mkdir -p "$RESULTS"

# Pre-boot. xcodebuild loses the race against a cold simulator and fails the
# runner with FBSOpenApplicationServiceErrorDomain "Application failed
# preflight checks", which reads like a real failure and is not one.
if [[ -n "$SIM" ]]; then
  print "booting $SIM…"
  xcrun simctl bootstatus "$SIM" -b >/dev/null 2>&1
fi

# Reports what actually ran, read from the bundle rather than from stdout —
# stdout drops the odd result line and it looks exactly like a skipped test.
report() {
  xcrun xcresulttool get test-results summary --path "$1" --compact 2>/dev/null | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print("  could not read the result bundle"); raise SystemExit(1)
print("  total {} | passed {} | failed {} | skipped {}".format(
    d.get("totalTestCount"), d.get("passedTests"),
    d.get("failedTests"), d.get("skippedTests")))
for f in d.get("testFailures", []):
    print("  FAILED  {}\n          {}".format(
        f.get("testName"), (f.get("failureText") or "").strip()))
'
}

run_one() { # target, parallel(yes/no), label
  local target="$1" parallel="$2" label="$3"
  local bundle="$RESULTS/${label}.xcresult"
  local flags=()
  # Only the UI target is parallelizable; never pass the flag for the unit
  # target, because it would override the test plan's serial setting.
  [[ "$parallel" == "yes" ]] && flags=(-maximum-parallel-testing-workers "$WORKERS")

  print "\n=== $target on $DEVICE  ->  $bundle"
  xcodebuild test -scheme Pondscroll -destination "$DESTINATION" \
    -only-testing:"$target" "${flags[@]}" \
    -resultBundlePath "$bundle" > "$RESULTS/${label}.log" 2>&1
  # `rc`, not `status` — zsh makes `status` a read-only alias for `$?`.
  local rc=$?
  report "$bundle"
  [[ $rc -ne 0 ]] && print "  xcodebuild exited $rc — full log: $RESULTS/${label}.log"
  return $rc
}

overall=0
for i in $(seq 1 "$REPEAT"); do
  stamp="$(date +%Y%m%d-%H%M%S)-$DEVICE-$i"
  case "$TARGETS" in
    ui)   run_one PondscrollUITests yes "ui-$stamp" || overall=1 ;;
    unit) run_one PondscrollTests   no  "unit-$stamp" || overall=1 ;;
    all)  run_one PondscrollTests   no  "unit-$stamp" || overall=1
          run_one PondscrollUITests yes "ui-$stamp"   || overall=1 ;;
    *) print -u2 "unknown target '$TARGETS' (want: ui, unit, all)"; exit 2 ;;
  esac
done

print "\nbundles kept in $RESULTS/ — they are gitignored, delete when done with them"
exit $overall
