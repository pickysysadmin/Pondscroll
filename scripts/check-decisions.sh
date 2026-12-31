#!/bin/zsh
#
# Fails when a settled decision that no unit test can reach has been undone
# (#137): what's in the project file, the entitlements and the privacy
# manifest, and which code may call what. Adapted from Pondping's.
#
# It's a grep, not a parser, on purpose, like check-network-rules.sh: no
# dependencies, about a second, and `scripts/run-tests.sh` calls it before every
# unit run. docs/notes/09-threat-model-and-decision-checks.md lists what's here.
#
# A failure is a finding. Read what it names before changing the check: if the
# decision itself changed, Eric agreed to that first, and the note and this
# script change with it.
#
set -u
cd "$(dirname "$0")/.."

PROJECT=Pondscroll.xcodeproj/project.xcproj
ENTITLEMENTS=Pondscroll.entitlements
PRIVACY=Pondscroll/Resources/PrivacyInfo.xcprivacy
failures=0
fail() { print -u2 "$1"; failures=$((failures + 1)); }

# The app's Swift matching $1, without comments.
code() { grep -rnE --include='*.swift' "$1" Pondscroll | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//'; }
# One plist value, as JSON or raw text. Dots in a key are escaped, because
# plutil splits its key path on them.
value() { plutil -extract "${2//./\\.}" "${3:-json}" -o - "$1" 2>/dev/null; }

# --- No package dependencies (CLAUDE.md, Stack)
grep -qi 'package' "$PROJECT" && fail "$PROJECT mentions a package; Pondscroll has no dependencies."
for f in ${(f)"$(find . -path ./.git -prune -o \( -name Package.swift -o -name Package.resolved \) -print 2>/dev/null)"}; do
  [[ -n "$f" ]] && fail "$f exists; Pondscroll has no package dependencies."
done

# --- The minimum is 27.0 (CLAUDE.md, Stack)
# 27.2's macOS SDK wrongly accepts 27.1, so nothing else would stop it.
for hit in ${(f)"$(grep -oE '"(IPHONEOS|MACOSX)_DEPLOYMENT_TARGET": "[^"]*"' "$PROJECT" | grep -v '"27\.0"$')"}; do
  fail "$PROJECT: $hit; the minimum is 27.0."
done
grep -qE '"IPHONEOS_DEPLOYMENT_TARGET": "27\.0"' "$PROJECT" || fail "$PROJECT has no iOS deployment target of 27.0."
grep -qE '"MACOSX_DEPLOYMENT_TARGET": "27\.0"' "$PROJECT" || fail "$PROJECT has no macOS deployment target of 27.0."

# --- The Mac app is sandboxed with the hardened runtime (THREAT-MODEL.md, System)
for setting in ENABLE_APP_SANDBOX ENABLE_HARDENED_RUNTIME; do
  grep -qF "\"$setting\": \"YES\"" "$PROJECT" && ! grep -qF "\"$setting\": \"NO\"" "$PROJECT" \
    || fail "$PROJECT: $setting must be YES."
done

# --- iCloud (#63, docs/notes/03-iCloudImplementation.md)
# The entitlements and the build flag are set together or not at all. Settings
# and the sign-in sync. Articles don't, so there's no CloudKit container.
grep -qF "\"CODE_SIGN_ENTITLEMENTS\": \"$ENTITLEMENTS\"" "$PROJECT" && grep -qF 'PONDSCROLL_ICLOUD $(inherited)' "$PROJECT" \
  || fail "$PROJECT: set CODE_SIGN_ENTITLEMENTS and PONDSCROLL_ICLOUD together (#63)."
[[ "$(value "$ENTITLEMENTS" com.apple.developer.ubiquity-kvstore-identifier raw)" == '$(TeamIdentifierPrefix)$(CFBundleIdentifier)' ]] \
  || fail "$ENTITLEMENTS: settings sync needs its key-value store (#63)."
[[ "$(value "$ENTITLEMENTS" keychain-access-groups)" == '["$(AppIdentifierPrefix)$(CFBundleIdentifier)"]' ]] \
  || fail "$ENTITLEMENTS: macOS needs the Keychain group named, and only the app's own (#63)."
grep -qE '<key>com\.apple\.developer\.icloud' "$ENTITLEMENTS" \
  && fail "$ENTITLEMENTS: no CloudKit or iCloud Drive container; articles don't sync (#63)."
hits="$(code 'import CloudKit|url\(forUbiquityContainerIdentifier|cloudKitDatabase: \.[^n]')"
[[ -z "$hits" ]] || fail "Articles don't sync through iCloud (#63):\n$hits"

# --- Private Cloud Compute (#76, docs/notes/10-private-cloud-compute.md)
# The entitlement and the build flag are set together or not at all. The flag
# alone crashes the app at the first summary sent.
pcc=0
[[ "$(value "$ENTITLEMENTS" com.apple.developer.private-cloud-compute raw)" == true ]] && pcc=$((pcc + 1))
grep -qF 'PONDSCROLL_PCC ' "$PROJECT" && pcc=$((pcc + 1))
(( pcc == 1 )) && fail "$PROJECT: set PONDSCROLL_PCC and the private-cloud-compute entitlement together (#76)."
# It reported a limit that wasn't enforced, and blocked summaries that worked.
hits="$(code '\bquotaUsage\b')"
[[ -z "$hits" ]] || fail "Let Apple refuse a request over the limit; quotaUsage is wrong too often to ask first (#76):\n$hits"

# --- Pictures and icons have one way in each
# An AsyncImage would fetch from whatever host a feed names, past FaviconLoader's
# rules (I27). check-network-rules.sh sees only URLSession.
hits="$(code '\bAsyncImage\b')"
[[ -z "$hits" ]] || fail "AsyncImage fetches past FaviconLoader's rules (THREAT-MODEL.md, I27):\n$hits"

# --- Referrers are left alone (SECURITY.md)
# Sites that stop hotlinking don't serve an image without one.
hits="$(code 'overrideReferrer')"
[[ -z "$hits" ]] || fail "Leave referrers alone, or some sites won't serve an article's images (SECURITY.md):\n$hits"

# --- Settings go through SettingsStoring (docs/notes/progress.md)
# @AppStorage can't be replaced in a test or mirrored to iCloud.
hits="$(code '@AppStorage\b|defaultAppStorage')"
[[ -z "$hits" ]] || fail "Read settings through AppSettings, not @AppStorage:\n$hits"

# --- Only source and resources go in Pondscroll/ (CLAUDE.md, Stack)
# Everything else in it is copied into the app.
hits="$(find Pondscroll -type f \( -name '*.md' -o -name '*.sh' -o -name '.env*' -o -name '*.py' \))"
[[ -z "$hits" ]] || fail "These would ship inside the app; documents go in docs/:\n$hits"

# --- The privacy manifest says what the code does (docs/appstore/)
# App Store Connect refuses a build that calls one of these APIs undeclared.
for rule in \
  'FileTimestamp:contentModificationDate|creationDate(Key)?\b|\.modificationDate\b|fileModificationDate|\b[fl]?stat(at)?\(|getattrlist' \
  'DiskSpace:volumeAvailableCapacity|volumeTotalCapacity|systemFreeSize|systemSize\b|\bf?statv?fs\(' \
  'SystemBootTime:systemUptime|mach_absolute_time' \
  'ActiveKeyboards:activeInputModes' \
  'UserDefaults:\bUserDefaults\b'; do
  category="NSPrivacyAccessedAPICategory${rule%%:*}"
  [[ -z "$(code "${rule#*:}")" ]] || grep -qF "<string>$category</string>" "$PRIVACY" \
    || fail "$PRIVACY: declare $category; the app uses it."
done
# The App Store label is "Data Not Collected".
[[ "$(value "$PRIVACY" NSPrivacyCollectedDataTypes)" == '[]' && "$(value "$PRIVACY" NSPrivacyTracking raw)" == false ]] \
  || fail "$PRIVACY: the App Store label says no data is collected and nothing tracks."

if (( failures > 0 )); then
  print -u2 "\n$failures settled decision(s) undone. See docs/notes/09-threat-model-and-decision-checks.md."
  exit 1
fi
print "settled decisions: ok"
