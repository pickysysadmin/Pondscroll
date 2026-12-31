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
#   scripts/run-tests.sh                 # unit tests, iPhone simulator
#   scripts/run-tests.sh changed         # before a commit: see below
#   scripts/run-tests.sh changed both    # the same, with its UI tests on the iPad too
#   DRY=1 scripts/run-tests.sh changed   # only say what it would run
#   BASE=HEAD~3 scripts/run-tests.sh changed   # changes since another commit
#   scripts/run-tests.sh ui              # UI tests, iPhone
#   scripts/run-tests.sh ui ipad         # UI tests, iPad
#   scripts/run-tests.sh ui both         # UI tests, iPhone then iPad
#   scripts/run-tests.sh unit mac        # unit tests, macOS
#   scripts/run-tests.sh fast mac        # unit tests minus the slow suites
#   scripts/run-tests.sh all             # unit then UI, iPhone
#   scripts/run-tests.sh all both        # the full pre-release sweep
#   ONLY=LayoutTests scripts/run-tests.sh ui ipad   # just these classes
#   REPEAT=5 scripts/run-tests.sh ui     # repeat, keeping every bundle
#   WORKERS=1 scripts/run-tests.sh ui    # UI tests with no simulator clone
#   GENTLE=1 scripts/run-tests.sh ui     # slower and cooler: see below
#   SIM_OS=27.2 scripts/run-tests.sh     # not the newest iOS with simulators
#
# The default is the unit tests, and UI tests have to be asked for by name. The
# default used to be `ui`, so the plain command ran the slow, hot suite on every
# change and no unit tests at all (#128).
#
# `changed` is for a commit, and `all both` for a release (#131). `changed` runs every
# unit test, on the Mac too if a changed file has code of its own per platform, and only
# the UI tests scripts/ui-tests-for.sh picks for the changed files. "Changed" is anything
# not on origin/main yet, committed or not. With only documents and scripts changed, it
# runs no tests. docs/notes/06-tests-before-a-commit.md.
#
# ONLY takes one or more classes, separated by spaces or commas, and works with
# `ui` and `unit`. A UI test can also be given as Class/testMethod. A name that isn't in the target is
# refused, and a run where nothing passed or failed counts as a failure:
# xcodebuild can report success without having run a single test.
#
# One simulator up at a time. On 2026-11-08 back-to-back runs with two
# simulators booted (and xcodebuild cloning each) overheated the machine and
# crashed unrelated system processes. Before each device this script shuts down
# every other simulator, and it shuts the device down when it's done. A serial
# run (the unit target, or WORKERS=1) passes `-parallel-testing-enabled NO`, so
# it runs in the booted simulator with no clone at all. Runs one after another
# are fine; two at once are not. (Learned here, applied in Pondping first, and
# brought back on 2026-11-26.)
#
# GENTLE=1 trades speed for heat, to keep a run under about 80% CPU. macOS has
# no hard CPU cap (no cgroups, and `nice` only reorders work), so it lowers
# priority instead, which on Apple silicon mostly moves work onto the six
# efficiency cores:
#   - xcodebuild runs under `taskpolicy -c utility` with `-jobs 3`, so the
#     compile uses three cores rather than ten, and its children inherit it.
#   - One worker, so there's no clone.
#   - A watcher marks the booted simulator's processes `taskpolicy -b` every
#     3 s. The simulator isn't a child of xcodebuild, and its daemons don't
#     inherit a mark on `launchd_sim`, so each one is marked by PID. Two things
#     it must get right, both found the hard way in Pondping:
#       * The processes a UI test talks to (accessibility, testmanagerd, the
#         runner, the app, SpringBoard, backboardd) stay at normal priority.
#         Marking them starved the accessibility server: "Timed out waiting for
#         AX loaded notification".
#       * A PID still named `xpcproxy` is left for the next pass. launchd_sim
#         starts every process as xpcproxy, which then execs the real program
#         under the same PID, and the mark survives the exec. Marking at first
#         sight marked the runner, which crashed in `handleStalledWait`.
#   - PerformanceTests is skipped, because its ceilings measure a machine at
#     full speed and would fail on a deliberately slowed one.
# In Pondping's 4-test UI suite it held the median at 62% CPU (over 80% for 3%
# of the run, against 90% at two workers) and took about 2.5x as long as one
# worker. `scripts/bench-tests.sh` measures it here.
#
set -u
cd "$(dirname "$0")/.."

TARGETS="${1:-unit}"
DEVICES="${2:-iphone}"
REPEAT="${REPEAT:-1}"
WORKERS="${WORKERS:-2}"
ONLY="${ONLY:-}"
GENTLE="${GENTLE:-0}"
[[ "$GENTLE" == "1" ]] && WORKERS=1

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

# The newest iOS that has simulators. A runtime can stay installed after its
# devices are deleted, so this goes by devices rather than runtimes. It isn't
# pinned to a version because old simulators get cleaned up after an Xcode
# update, and a pinned default then fails before any test runs (#127).
newest_sim_os() {
  xcrun simctl list devices available | awk '
    /^-- / { os = ($2 == "iOS") ? $3 : ""; next }
    os != "" && /\([0-9A-F]+(-[0-9A-F]+)+\)/ { print os }' | sort -V | tail -1
}

# The runtime the simulators come from. SIM_OS=27.2 picks another one. Device
# names repeat across installed runtimes (an iPhone 17 on 27.2 and on 27.3), so
# a name alone is ambiguous: `simctl bootstatus` by name can boot one copy and
# leave the real destination cold. Each device is resolved to this runtime's
# UDID instead.
SIM_OS="${SIM_OS:-$(newest_sim_os)}"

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
#
# Any other booted simulator is shut down first, so there's only ever one up.
preboot() {
  [[ -z "$SIM" ]] && return 0
  local other
  for other in $(xcrun simctl list devices booted | grep -oE '[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}'); do
    [[ "$other" != "$SIM" ]] && { print "shutting down $other…"; xcrun simctl shutdown "$other" >/dev/null 2>&1; }
  done
  print "booting $SIM…"
  xcrun simctl bootstatus "$SIM" -b >/dev/null 2>&1
}

# Shut the device down when it's done, so a sweep never has two simulators up.
shutdown_sim() {
  [[ -z "$SIM" ]] && return 0
  print "shutting down $SIM…"
  xcrun simctl shutdown "$SIM" >/dev/null 2>&1
}

# GENTLE=1: marks the booted simulator's processes as background priority
# until it's killed. See the header for the two rules it follows.
SIM_WATCHER=""
start_sim_watcher() {
  [[ "$GENTLE" != "1" || -z "$SIM" ]] && return 0
  (
    typeset -A marked
    local root pid name
    while true; do
      root="$(pgrep -f "launchd_sim.*$SIM" | head -1)"
      if [[ -n "$root" ]]; then
        # The whole tree in one `ps`, rather than a `pgrep` per process, so the
        # watcher doesn't become load of its own.
        for pid in $(ps -A -o pid=,ppid= | awk -v root="$root" '
            { parent[$1] = $2 }
            END {
              for (p in parent) {
                q = p
                while (q != "" && q != root && q != 1 && q != 0) q = parent[q]
                if (q == root) print p
              }
              print root
            }'); do
          [[ -n "${marked[$pid]-}" ]] && continue
          name="$(ps -o comm= -p "$pid" 2>/dev/null)"
          [[ "$name" == *xpcproxy* || -z "$name" ]] && continue
          if [[ "$name" == *(Accessibility|accessibility|testmanagerd|XCTest|-Runner|Pondscroll.app|backboardd|SpringBoard)* ]]; then
            taskpolicy -B -p "$pid" 2>/dev/null
          else
            taskpolicy -b -p "$pid" 2>/dev/null
          fi
          marked[$pid]=1
        done
      fi
      sleep 3
    done
  ) &
  SIM_WATCHER=$!
}

stop_sim_watcher() {
  [[ -n "$SIM_WATCHER" ]] && kill "$SIM_WATCHER" 2>/dev/null
  SIM_WATCHER=""
}
trap stop_sim_watcher EXIT INT TERM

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
if not (d.get("passedTests") or d.get("failedTests")):
    print("  NOTHING RAN: every selected test was skipped, or none matched")
    raise SystemExit(1)
'
}

run_one() { # target, parallel(yes/no), label, [skip-slow]
  local target="$1" parallel="$2" label="$3" lane="${4:-full}"
  local bundle="$RESULTS/${label}.xcresult"
  local flags=()
  # Only the UI target is parallelizable, on at most $WORKERS clones. A serial
  # run says so explicitly (`NO` agrees with the plan for the unit target and
  # never overrides it the way `YES` would), which keeps it in the booted
  # simulator with no clone.
  if [[ "$parallel" == "yes" && "$WORKERS" -gt 1 ]]; then
    flags=(-maximum-parallel-testing-workers "$WORKERS")
  else
    flags=(-parallel-testing-enabled NO)
  fi
  if [[ "$lane" == "skip-slow" ]]; then
    for suite in "${SLOW_SUITES[@]}"; do flags+=(-skip-testing:"$suite"); done
  fi

  local wrapper=()
  if [[ "$GENTLE" == "1" ]]; then
    wrapper=(taskpolicy -c utility)
    flags+=(-jobs 3)
    if [[ "$target" == "PondscrollUITests" ]]; then
      flags+=(-skip-testing:PondscrollUITests/PerformanceTests)
      print "  GENTLE=1: skipping PerformanceTests, whose ceilings assume full speed"
    fi
  fi

  local selection=()
  local name
  for name in ${=ONLY//,/ }; do selection+=(-only-testing:"$target/$name"); done
  (( ${#selection} )) || selection=(-only-testing:"$target")

  print "\n=== $target${ONLY:+ ($ONLY)} on $DEVICE  ->  $bundle"
  "${wrapper[@]}" xcodebuild test -scheme Pondscroll -destination "$DESTINATION" \
    "${selection[@]}" "${flags[@]}" \
    -resultBundlePath "$bundle" > "$RESULTS/${label}.log" 2>&1
  # `rc`, not `status` — zsh makes `status` a read-only alias for `$?`.
  local rc=$?
  local reported=0
  report "$bundle" || reported=1
  [[ $rc -ne 0 ]] && print "  xcodebuild exited $rc — full log: $RESULTS/${label}.log"
  # Kept apart from `rc` so the line above only ever blames xcodebuild for its
  # own exit code.
  [[ $rc -eq 0 ]] && rc=$reported
  return $rc
}

case "$TARGETS" in
  ui|unit|fast|all) ;;
  changed)
    if [[ -n "$ONLY" || "$DEVICES" == *mac* ]]; then
      print -u2 "'changed' picks its own tests and adds the Mac itself (want: iphone, ipad, both; no ONLY)"
      exit 2
    fi ;;
  *) print -u2 "unknown target '$TARGETS' (want: changed, unit, ui, fast, all)"; exit 2 ;;
esac

# What `changed` runs. See the header.
UI_TESTS=""
UNIT_DEVICES=""
if [[ "$TARGETS" == "changed" ]]; then
  base="$(git merge-base HEAD "${BASE:-origin/main}")" || exit 2
  # Without renames, so a moved file counts under both its names.
  changed_files="$(git diff --name-only --no-renames "$base" && git ls-files --others --exclude-standard)" || exit 2
  if [[ -z "$changed_files" ]]; then
    print "nothing has changed since ${BASE:-origin/main}. BASE=<commit> compares with another."
    exit 0
  fi
  UI_TESTS="$(print -r -- "$changed_files" | scripts/ui-tests-for.sh)" || exit 1
  UI_TESTS="${UI_TESTS//$'\n'/ }"
  # Anything that goes into a build.
  if print -r -- "$changed_files" | grep -qE '^Pondscroll'; then
    UNIT_DEVICES="${DEVICES%% *}"
    while IFS= read -r file; do
      if [[ "$file" == Pondscroll.xcodeproj/* || "$file" == *.(plist|entitlements|xctestplan) ]] \
        || { [[ "$file" == *.swift && -f "$file" ]] && grep -qE 'os\((macOS|iOS)\)|AppKit|UIKit' "$file"; }; then
        UNIT_DEVICES+=" mac"
        break
      fi
    done <<< "$changed_files"
  fi
  print "changed files: $(print -r -- "$changed_files" | wc -l | tr -d ' ')"
  print "unit tests on: ${UNIT_DEVICES:-none}"
  if [[ -n "$UI_TESTS" ]]; then
    print "UI tests on $DEVICES:"
    print -l -- "  "${^=UI_TESTS}
  else
    print "UI tests: none"
  fi
  [[ "${DRY:-0}" == "1" ]] && exit 0
  [[ "$UNIT_DEVICES" == *mac* ]] && DEVICES+=" mac"
fi

# Checked before anything boots, so a typo costs a second and not a build.
if [[ -n "$ONLY" ]]; then
  case "$TARGETS" in
    ui)   only_dir=PondscrollUITests ;;
    unit) only_dir=PondscrollTests ;;
    *) print -u2 "ONLY works with 'ui' or 'unit', not '$TARGETS'"; exit 2 ;;
  esac
  for name in ${=ONLY//,/ }; do
    if ! grep -rqE "(class|struct|enum|actor) ${name%%/*}([^A-Za-z0-9_]|\$)" "$only_dir"; then
      print -u2 "no test class '${name%%/*}' in $only_dir"; exit 2
    fi
  done
fi

# The hostile-server rule (#135) is three greps, so it runs before anything
# boots: a break fails in a second instead of after a simulator run.
if [[ "$TARGETS" != "ui" ]]; then
  scripts/check-network-rules.sh || exit 1
  # Every store fetch has a limit, pages, or says why it's bounded.
  scripts/check-fetch-rules.sh || exit 1
  # Only WebOrigin reads a port or compares a host.
  scripts/check-origin-rules.sh || exit 1
  # THREAT-MODEL.md's pointers and pins (#137): a renamed function or an
  # untested rule fails here, not at the next audit.
  scripts/check-threat-model.sh || exit 1
  # Settled decisions no unit test can reach (#137).
  scripts/check-decisions.sh || exit 1
fi

# Devices outermost, so a sweep boots each simulator once rather than once per
# repeat. A failure on one device does not stop the next: the point of `both` is
# to learn about the iPad on the same run, not to stop at the iPhone.
overall=0
for DEVICE in ${=DEVICES}; do
  # Nothing to run on this one, so don't boot it.
  if [[ "$TARGETS" == "changed" && " $UNIT_DEVICES " != *" $DEVICE "* && -z "$UI_TESTS" ]]; then continue; fi
  resolve_device "$DEVICE"
  preboot
  start_sim_watcher
  for i in $(seq 1 "$REPEAT"); do
    stamp="$(date +%Y%m%d-%H%M%S)-$DEVICE-$i"
    case "$TARGETS" in
      ui)   run_one PondscrollUITests yes "ui-$stamp" || overall=1 ;;
      unit) run_one PondscrollTests   no  "unit-$stamp" || overall=1 ;;
      fast) run_one PondscrollTests   no  "fast-$stamp" skip-slow || overall=1 ;;
      all)  run_one PondscrollTests   no  "unit-$stamp" || overall=1
            run_one PondscrollUITests yes "ui-$stamp"   || overall=1 ;;
      changed)
        if [[ " $UNIT_DEVICES " == *" $DEVICE "* ]]; then
          run_one PondscrollTests no "unit-$stamp" || overall=1
        fi
        # Mac UI tests need Eric at the machine, so they're never picked here.
        if [[ "$DEVICE" != "mac" && -n "$UI_TESTS" ]]; then
          ONLY="$UI_TESTS" run_one PondscrollUITests yes "ui-$stamp" || overall=1
        fi ;;
    esac
  done
  stop_sim_watcher
  shutdown_sim
done

print "\nbundles kept in $RESULTS/ — they are gitignored, delete when done with them"
exit $overall
