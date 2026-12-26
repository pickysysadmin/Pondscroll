#!/bin/zsh
#
# App Store screenshots, and the App Review account they're taken against.
#
# Both use the account in .env.local (PONDSCROLL_TEST_USER /
# PONDSCROLL_TEST_PASSWORD), which is also App Review's and the one
# GReaderLiveTests reads. Anything done in the app while signed in to it
# changes what the reviewer sees, so run `reset` before every submission.
#
# Usage:
#   scripts/store-screenshots.sh reset        # mark everything unread again
#   scripts/store-screenshots.sh              # reset, then iPhone and iPad shots
#   scripts/store-screenshots.sh iphone       # reset, then one device
#   scripts/store-screenshots.sh ipad
#   scripts/store-screenshots.sh mac          # needs someone at the machine
#
# On a slow connection, EXTRA_WAIT=5 scripts/store-screenshots.sh mac adds five
# seconds to every pause before a shot, for favicons and photos to arrive.
#
# Run `reset` before each submission too. Every article the reviewer, or a
# screenshot run, opens is marked read on the server, and an account with
# nothing unread opens on an empty list.
#
# Shots land in docs/appstore/screenshots/<device>/ (or $SHOTS_DIR/<device>/),
# with the username pixelated (see redact), at the sizes App Store
# Connect asks for: 6.9" iPhone (1320x2868) and 13" iPad (2064x2752, landscape
# here). The simulators' status bars are set to 9:41 with a full battery.
#
# macOS isn't in `all`: it needs someone at the machine. See capture_mac.
#
set -u
cd "$(dirname "$0")/.."

[[ -f .env.local ]] || { print -u2 "no .env.local"; exit 2; }
set -a; source .env.local; set +a
: "${PONDSCROLL_TEST_URL:?}" "${PONDSCROLL_TEST_USER:?}" "${PONDSCROLL_TEST_PASSWORD:?}"

API="$PONDSCROLL_TEST_URL/api/greader.php"
BUNDLE_ID="ca.pickysysadmin.Pondscroll"
# The newest iOS that has simulators, as in run-tests.sh. SIM_OS overrides it.
newest_sim_os() {
  xcrun simctl list devices available | awk '
    /^-- / { os = ($2 == "iOS") ? $3 : ""; next }
    os != "" && /\([0-9A-F]+(-[0-9A-F]+)+\)/ { print os }' | sort -V | tail -1
}
SIM_OS="${SIM_OS:-$(newest_sim_os)}"
# Where the shots go. Point it elsewhere for a trial run that leaves the
# committed set alone: SHOTS_DIR=~/Downloads/shots scripts/store-screenshots.sh
SHOTS_DIR="${SHOTS_DIR:-docs/appstore/screenshots}"

# MARK: - Account

reset_account() {
  local auth token ids count
  auth=$(curl -s "$API/accounts/ClientLogin" \
    --data-urlencode "Email=$PONDSCROLL_TEST_USER" \
    --data-urlencode "Passwd=$PONDSCROLL_TEST_PASSWORD" | sed -n 's/^Auth=//p')
  [[ -n "$auth" ]] || { print -u2 "reviewer sign-in failed"; return 1; }
  local header="Authorization: GoogleLogin auth=$auth"
  token=$(curl -s -H "$header" "$API/reader/api/0/token")

  # Every item id the account holds, read or not.
  ids=$(curl -s -H "$header" \
    "$API/reader/api/0/stream/items/ids?s=user/-/state/com.google/reading-list&n=10000&output=json" |
    python3 -c 'import json,sys; [print(r["id"]) for r in json.load(sys.stdin).get("itemRefs", [])]')
  count=$(print -r -- "$ids" | grep -c .)

  # In batches, so no one request carries thousands of form fields.
  print -r -- "$ids" | grep . | xargs -n 200 | while read -r batch; do
    local args=(--data-urlencode "T=$token" --data-urlencode "r=user/-/state/com.google/read")
    for id in ${=batch}; do args+=(--data-urlencode "i=$id"); done
    curl -s -o /dev/null -H "$header" "${args[@]}" "$API/reader/api/0/edit-tag"
  done

  local unread
  unread=$(curl -s -H "$header" "$API/reader/api/0/unread-count?output=json" |
    python3 -c 'import json,sys; print(next((u["count"] for u in json.load(sys.stdin)["unreadcounts"] if u["id"].endswith("reading-list")), 0))')
  print "reviewer account: $count items, $unread unread"
}

# MARK: - Screenshots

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

capture() {
  local device=$1 name
  case "$device" in
    iphone) name="iPhone 18 Pro Max" ;;
    ipad)   name="iPad Pro 13-inch (M5)" ;;
    *) print -u2 "unknown device '$device' (want: iphone, ipad)"; return 2 ;;
  esac
  local sim; sim="$(sim_udid "$name")"
  [[ -n "$sim" ]] || { print -u2 "no '$name' simulator on iOS $SIM_OS"; return 2; }

  print "== $name ($sim)"
  xcrun simctl bootstatus "$sim" -b >/dev/null 2>&1
  xcrun simctl status_bar "$sim" override --time "9:41" \
    --batteryState charged --batteryLevel 100 \
    --wifiBars 3 --cellularMode active --cellularBars 4 --dataNetwork 5g
  # A fresh install starts at the sign-in sheet. The Keychain outlives an
  # uninstall on iOS, so it goes too, or the old sign-in comes back.
  xcrun simctl uninstall "$sim" "$BUNDLE_ID" 2>/dev/null
  xcrun simctl keychain "$sim" reset 2>/dev/null

  local stamp; stamp=$(date +%Y%m%d-%H%M%S)
  local bundle="TestResults/screenshots-$device-$stamp.xcresult"
  mkdir -p TestResults

  # Parallel testing off: it's one test, and with it on xcodebuild boots a
  # clone beside the original, two simulators where one will do. This runs on
  # a fanless MacBook Air; see the throttling note in the project memory.
  # (The comment has to sit above the variables: one between them and
  # xcodebuild ends the command there, and the test skips for want of them.)
  TEST_RUNNER_PONDSCROLL_SCREENSHOTS=1 \
  TEST_RUNNER_PONDSCROLL_SCREENSHOT_URL="$PONDSCROLL_TEST_URL" \
  TEST_RUNNER_PONDSCROLL_SCREENSHOT_USER="$PONDSCROLL_TEST_USER" \
  TEST_RUNNER_PONDSCROLL_SCREENSHOT_PASSWORD="$PONDSCROLL_TEST_PASSWORD" \
  TEST_RUNNER_PONDSCROLL_SCREENSHOT_EXTRA_WAIT="${EXTRA_WAIT:-0}" \
  xcodebuild test -quiet \
    -project Pondscroll.xcodeproj -scheme Pondscroll \
    -destination "platform=iOS Simulator,id=$sim" \
    -parallel-testing-enabled NO \
    -only-testing:PondscrollUITests/StoreScreenshotTests \
    -resultBundlePath "$bundle"
  local rc=$?

  # Shut down whatever the outcome, so `all` never has the iPhone and the iPad
  # simulators up at the same time.
  xcrun simctl status_bar "$sim" clear 2>/dev/null
  xcrun simctl shutdown "$sim" 2>/dev/null
  (( rc == 0 )) || { print -u2 "test failed: $bundle"; return 1; }

  export_shots "$bundle" "$device"
  return 0
}

# Pixelates the reviewer's username wherever it appears. It comes from
# .env.local, so it isn't written down here. Apple doesn't need to see it in
# the listing. The server's host name is left alone: it's the project's own
# domain and easy to guess, so hiding it bought nothing.
redact() {
  print "  redacting"
  swift scripts/redact-screenshots.swift \
    --redact "$PONDSCROLL_TEST_USER" "$@" |
    sed -e "s/$PONDSCROLL_TEST_USER/<username>/g"
  return ${pipestatus[1]}
}

# Copies a run's attachments to $SHOTS_DIR/$2, named as the test
# named them. With $3 = pad, each one is scaled into a 2880x1800 canvas, the
# largest 16:10 Mac size App Store Connect takes. A Mac shot is a window, and a
# window is never exactly 16:10.
export_shots() {
  local bundle=$1 device=$2 pad=${3:-}
  local raw="${bundle%.xcresult}"
  xcrun xcresulttool export attachments --path "$bundle" --output-path "$raw" >/dev/null
  local out="$SHOTS_DIR/$device"
  rm -rf "$out"; mkdir -p "$out"
  # The manifest maps exported file names back to the names the test gave.
  python3 -I - "$raw" "$out" <<'PY2'
import json, os, shutil, sys
raw, out = sys.argv[1:]
for test in json.load(open(os.path.join(raw, "manifest.json"))):
    for a in test.get("attachments", []):
        name = a.get("suggestedHumanReadableName") or a["exportedFileName"]
        # "03-reader_0_<uuid>.png" -> "03-reader.png"
        stem = name.split("_")[0]
        shutil.copy(os.path.join(raw, a["exportedFileName"]), os.path.join(out, stem + ".png"))
        print("  " + stem + ".png")
PY2
  redact "$out"/*.png || return 1
  [[ "$pad" == pad ]] || { shrink "$out"; return 0; }
  local f w h
  for f in "$out"/*.png; do
    w=$(sips -g pixelWidth "$f" | awk '/pixelWidth/ {print $2}')
    h=$(sips -g pixelHeight "$f" | awk '/pixelHeight/ {print $2}')
    # Fit inside 90% of the canvas, then pad out to it.
    read -r nw nh <<< "$(python3 -I -c "w,h=$w,$h; f=min(2592/w,1620/h); print(round(w*f), round(h*f))")"
    sips --resampleHeightWidth "$nh" "$nw" "$f" >/dev/null
    sips -p 1800 2880 --padColor E9EEF3 "$f" >/dev/null
  done
  shrink "$out"
}

# Recompresses each shot losslessly, about 35% smaller: the photo-heavy iPad
# shots came out of the simulator at 9 MB, and a full set (40 MB) was too big
# for one push to the Forgejo server. The colour-profile chunks are kept on
# purpose: zopflipng drops them by default, and the Mac shots are Display P3.
# Skipped, not failed, without zopflipng (`brew install zopfli`).
shrink() {
  command -v zopflipng >/dev/null || { print "  zopflipng not installed; shots left uncompressed"; return 0; }
  print "  compressing"
  local f i=0
  for f in "$1"/*.png; do
    zopflipng -y --keepchunks=iCCP,sRGB,gAMA,cHRM,pHYs "$f" "$f" >/dev/null 2>&1 &
    # Four at a time; this is a fanless MacBook Air.
    (( ++i % 4 == 0 )) && wait
  done
  wait
}

# MARK: - Mac

# The Mac app's own data, which a Mac run signs in to as the reviewer.
MAC_CONTAINER="$HOME/Library/Containers/$BUNDLE_ID/Data"
KEYCHAIN_SERVICE="$BUNDLE_ID.freshrss"
OWNER_KEY="ca.pickysysadmin.Pondscroll.cacheOwner"

mac_owner() {
  defaults read "$MAC_CONTAINER/Library/Preferences/$BUNDLE_ID.plist" "$OWNER_KEY" 2>/dev/null
}

mac_sign_out() {
  security delete-generic-password -s "$KEYCHAIN_SERVICE" >/dev/null 2>&1
  rm -f "$MAC_CONTAINER/Library/Application Support/"default.store*(N)
  defaults delete "$MAC_CONTAINER/Library/Preferences/$BUNDLE_ID.plist" >/dev/null 2>&1
}

# There's no simulator to erase on a Mac. The run signs in to the real Mac app's
# Keychain item and cache, so it refuses if those belong to anyone else, and
# signs out again afterwards.
#
# Signed ad hoc without the iCloud entitlement and flag: the Mac can't sign
# with the iCloud capability until it is registered on the paid team. Both go
# together, per docs/notes/03-iCloudImplementation.md §3. Someone has to be at
# the machine for UI automation.
capture_mac() {
  local owner; owner=$(mac_owner)
  if [[ -n "$owner" && "$owner" != *"|$PONDSCROLL_TEST_USER" ]]; then
    print -u2 "the Mac app is signed in as '$owner'. Not touching it."
    return 2
  fi
  print "== Mac"
  mac_sign_out

  local stamp; stamp=$(date +%Y%m%d-%H%M%S)
  local bundle="TestResults/screenshots-mac-$stamp.xcresult"
  mkdir -p TestResults
  TEST_RUNNER_PONDSCROLL_SCREENSHOTS=1 \
  TEST_RUNNER_PONDSCROLL_SCREENSHOT_URL="$PONDSCROLL_TEST_URL" \
  TEST_RUNNER_PONDSCROLL_SCREENSHOT_USER="$PONDSCROLL_TEST_USER" \
  TEST_RUNNER_PONDSCROLL_SCREENSHOT_PASSWORD="$PONDSCROLL_TEST_PASSWORD" \
  TEST_RUNNER_PONDSCROLL_SCREENSHOT_EXTRA_WAIT="${EXTRA_WAIT:-0}" \
  xcodebuild test -quiet \
    -project Pondscroll.xcodeproj -scheme Pondscroll \
    -destination platform=macOS -derivedDataPath TestResults/dd-mac \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
    PROVISIONING_PROFILE_SPECIFIER= CODE_SIGN_ENTITLEMENTS= \
    SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG \
    -only-testing:PondscrollUITests/StoreScreenshotTests \
    -resultBundlePath "$bundle"
  local rc=$?
  mac_sign_out
  (( rc == 0 )) || { print -u2 "test failed: $bundle"; return 1; }
  export_shots "$bundle" mac pad
}

# MARK: -

case "${1:-all}" in
  reset)  reset_account ;;
  # The closing reset runs even when a capture fails: a failed run has still
  # opened articles, and the account has to go back to all-unread either way.
  all)    reset_account || exit 1
          capture iphone && capture ipad; rc=$?; reset_account; exit $rc ;;
  iphone|ipad) reset_account || exit 1
          capture "$1"; rc=$?; reset_account; exit $rc ;;
  mac)    reset_account || exit 1
          capture_mac; rc=$?; reset_account; exit $rc ;;
  *) print -u2 "usage: $0 [reset|all|iphone|ipad|mac]"; exit 2 ;;
esac
