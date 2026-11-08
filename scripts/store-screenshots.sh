#!/bin/zsh
#
# App Store screenshots, and the App Review account they're taken against.
#
# Both use the second account in .env.local (PONDSCROLL_TEST_USER2 /
# PONDSCROLL_TEST_PASSWORD2), the one kept for App Review. Never the `claude`
# dev account: the screenshots would show test feeds, and the dev account's
# read state belongs to the live suite.
#
# Usage:
#   scripts/store-screenshots.sh reset        # mark everything unread again
#   scripts/store-screenshots.sh              # reset, then iPhone and iPad shots
#   scripts/store-screenshots.sh iphone       # reset, then one device
#   scripts/store-screenshots.sh ipad
#
# Run `reset` before each submission too. Every article the reviewer, or a
# screenshot run, opens is marked read on the server, and an account with
# nothing unread opens on an empty list.
#
# Shots land in docs/appstore/screenshots/<device>/, at the sizes App Store
# Connect asks for: 6.9" iPhone (1320x2868) and 13" iPad (2064x2752, landscape
# here). The simulators' status bars are set to 9:41 with a full battery.
#
# macOS isn't here. The Mac UI suite needs Eric at the machine to grant
# automation permission, and the Mac can't sign with the iCloud capability until
# MUSTARDSEED is registered on the paid team.
#
set -u
cd "$(dirname "$0")/.."

[[ -f .env.local ]] || { print -u2 "no .env.local"; exit 2; }
set -a; source .env.local; set +a
: "${PONDSCROLL_TEST_URL:?}" "${PONDSCROLL_TEST_USER2:?}" "${PONDSCROLL_TEST_PASSWORD2:?}"

API="$PONDSCROLL_TEST_URL/api/greader.php"
BUNDLE_ID="ca.pickysysadmin.Pondscroll"
SIM_OS="${SIM_OS:-27.0}"

# MARK: - Account

reset_account() {
  local auth token ids count
  auth=$(curl -s "$API/accounts/ClientLogin" \
    --data-urlencode "Email=$PONDSCROLL_TEST_USER2" \
    --data-urlencode "Passwd=$PONDSCROLL_TEST_PASSWORD2" | sed -n 's/^Auth=//p')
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

  TEST_RUNNER_PONDSCROLL_SCREENSHOTS=1 \
  TEST_RUNNER_PONDSCROLL_SCREENSHOT_URL="$PONDSCROLL_TEST_URL" \
  TEST_RUNNER_PONDSCROLL_SCREENSHOT_USER="$PONDSCROLL_TEST_USER2" \
  TEST_RUNNER_PONDSCROLL_SCREENSHOT_PASSWORD="$PONDSCROLL_TEST_PASSWORD2" \
  xcodebuild test -quiet \
    -project Pondscroll.xcodeproj -scheme Pondscroll \
    -destination "platform=iOS Simulator,id=$sim" \
    -only-testing:PondscrollUITests/StoreScreenshotTests \
    -resultBundlePath "$bundle" || { print -u2 "test failed: $bundle"; return 1; }

  local raw="TestResults/screenshots-$device-$stamp"
  xcrun xcresulttool export attachments --path "$bundle" --output-path "$raw" >/dev/null
  local out="docs/appstore/screenshots/$device"
  rm -rf "$out"; mkdir -p "$out"
  # The manifest maps exported file names back to the names the test gave.
  python3 - "$raw" "$out" <<'PY'
import json, os, shutil, sys
raw, out = sys.argv[1:]
for test in json.load(open(os.path.join(raw, "manifest.json"))):
    for a in test.get("attachments", []):
        name = a.get("suggestedHumanReadableName") or a["exportedFileName"]
        # "03-reader_0_<uuid>.png" -> "03-reader.png"
        stem = name.split("_")[0]
        shutil.copy(os.path.join(raw, a["exportedFileName"]), os.path.join(out, stem + ".png"))
        print("  " + stem + ".png")
PY
  # xcodebuild may have shut the original down to clone it.
  xcrun simctl status_bar "$sim" clear 2>/dev/null
  return 0
}

# MARK: -

case "${1:-all}" in
  reset)  reset_account ;;
  all)    reset_account && capture iphone && capture ipad && reset_account ;;
  iphone|ipad) reset_account && capture "$1" && reset_account ;;
  *) print -u2 "usage: $0 [reset|all|iphone|ipad]"; exit 2 ;;
esac
