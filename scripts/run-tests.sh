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
# A fourth thing, learned from #30: the iPhone is not a full UI run. Test plans
# carry no destinations, so the device is whatever the command line says, and
# `LayoutTests.testIPadKeepsItsLayoutAcrossBackgroundAndRotation` is gated
# `XCTSkipUnless(UITest.isPad)` — it skips in 0.168s on iPhone and on macOS and
# reports green while never having run. It guards the Reeder Classic layout
# regression this project exists for. `both` is here so a full check cannot omit
# the iPad by forgetting a second command.
#
# Usage:
#   scripts/run-tests.sh                 # UI tests, iPhone
#   scripts/run-tests.sh ui ipad         # UI tests, iPad
#   scripts/run-tests.sh ui both         # UI tests, iPhone then iPad
#   scripts/run-tests.sh unit            # unit tests, iPhone simulator
#   scripts/run-tests.sh unit mac        # unit tests, macOS
#   scripts/run-tests.sh fast mac        # unit tests minus the slow suites
#   scripts/run-tests.sh all             # unit then UI, iPhone
#   scripts/run-tests.sh all both        # the full pre-release sweep
#   REPEAT=5 scripts/run-tests.sh ui     # repeat, keeping every bundle
#
set -u
cd "$(dirname "$0")/.."

TARGETS="${1:-ui}"
DEVICES="${2:-iphone}"
REPEAT="${REPEAT:-1}"
WORKERS="${WORKERS:-2}"

# Suites the `fast` lane leaves out, so a per-commit run stays quick enough to
# actually be run on every commit.
#
# Only one thing belongs on this list at a time, and it has to earn its place:
# `ArticlePlainTextMemoryTests` allocates megabytes per case and samples a
# kernel counter on a thread of its own to catch a transient peak. That is the
# regression test for issue #42's *cost* — the semantic half lives in
# `ArticlePlainTextPropertyTests` and is not skipped, because the size property
# it asserts is cheap and is the one that would catch a rewrite first.
#
# `fast` is not a substitute for `unit`. Run the full target before a release.
SLOW_SUITES=(
  PondscrollTests/ArticlePlainTextMemoryTests
)

# `both` is iPhone then iPad — the two destinations that between them run every
# UI test in the target. macOS stays opt-in: it needs someone signed in at the
# machine to grant automation permission.
[[ "$DEVICES" == "both" ]] && DEVICES="iphone ipad"

# The runtime the simulators come from — the deployment target. Device names
# repeat across installed runtimes (an iPhone 17 on 26.5 and on 27.0), so a name
# alone is ambiguous: xcodebuild skips the copy that can't run the app, but
# `simctl bootstatus` by name can boot that one and leave the real destination
# cold. Each device is resolved to this runtime's UDID instead.
SIM_OS="${SIM_OS:-27.0}"

# The UDID of the simulator called $1 on iOS $SIM_OS, or nothing.
sim_udid() {
  xcrun simctl list devices available | awk -v header="-- iOS $SIM_OS --" -v name="$1 (" '
    /^-- / { inRuntime = ($0 == header); next }
    inRuntime {
      line = $0; sub(/^ +/, "", line)
      if (index(line, name) == 1 && match(line, /\([0-9A-F]+(-[0-9A-F]+)+\)/)) {
        print substr(line, RSTART + 1, RLENGTH - 2); exit
      }
    }'
}

# Sets DESTINATION and SIM for one device, and rejects an unknown or missing one
# before any test runs rather than partway through a sweep. SIM is the UDID.
resolve_device() {
  local name
  case "$1" in
    iphone) name="iPhone 17" ;;
    ipad)   name="iPad Pro 11-inch (M5)" ;;
    mac)    DESTINATION='platform=macOS'; SIM=""; return 0 ;;
    *) print -u2 "unknown device '$1' (want: iphone, ipad, mac, both)"; return 2 ;;
  esac
  SIM="$(sim_udid "$name")"
  if [[ -z "$SIM" ]]; then
    print -u2 "no '$name' simulator on iOS $SIM_OS"
    return 2
  fi
  DESTINATION="platform=iOS Simulator,id=$SIM"
}
for device in ${=DEVICES}; do resolve_device "$device" || exit 2; done

RESULTS="TestResults"
mkdir -p "$RESULTS"

# Pre-boot. xcodebuild loses the race against a cold simulator and fails the
# runner with FBSOpenApplicationServiceErrorDomain "Application failed
# preflight checks", which reads like a real failure and is not one.
preboot() {
  [[ -z "$SIM" ]] && return 0
  print "booting $SIM…"
  xcrun simctl bootstatus "$SIM" -b >/dev/null 2>&1
}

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

run_one() { # target, parallel(yes/no), label, [skip-slow]
  local target="$1" parallel="$2" label="$3" lane="${4:-full}"
  local bundle="$RESULTS/${label}.xcresult"
  local flags=()
  # Only the UI target is parallelizable; never pass the flag for the unit
  # target, because it would override the test plan's serial setting.
  [[ "$parallel" == "yes" ]] && flags=(-maximum-parallel-testing-workers "$WORKERS")
  if [[ "$lane" == "skip-slow" ]]; then
    for suite in "${SLOW_SUITES[@]}"; do flags+=(-skip-testing:"$suite"); done
  fi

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

case "$TARGETS" in
  ui|unit|fast|all) ;;
  *) print -u2 "unknown target '$TARGETS' (want: ui, unit, fast, all)"; exit 2 ;;
esac

# Devices outermost, so a sweep boots each simulator once rather than once per
# repeat. A failure on one device does not stop the next: the point of `both` is
# to learn about the iPad on the same run, not to stop at the iPhone.
overall=0
for DEVICE in ${=DEVICES}; do
  resolve_device "$DEVICE"
  preboot
  for i in $(seq 1 "$REPEAT"); do
    stamp="$(date +%Y%m%d-%H%M%S)-$DEVICE-$i"
    case "$TARGETS" in
      ui)   run_one PondscrollUITests yes "ui-$stamp" || overall=1 ;;
      unit) run_one PondscrollTests   no  "unit-$stamp" || overall=1 ;;
      fast) run_one PondscrollTests   no  "fast-$stamp" skip-slow || overall=1 ;;
      all)  run_one PondscrollTests   no  "unit-$stamp" || overall=1
            run_one PondscrollUITests yes "ui-$stamp"   || overall=1 ;;
    esac
  done
done

print "\nbundles kept in $RESULTS/ — they are gitignored, delete when done with them"
exit $overall
