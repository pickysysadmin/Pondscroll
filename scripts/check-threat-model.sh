#!/bin/zsh
#
# Fails when THREAT-MODEL.md and the code have drifted apart (#137). Adapted
# from Pondping's.
#
# Every invariant (I1, I2, ...) ends with "Enforced:" and the files and
# functions that keep it true. An audit trusts those pointers and looks
# elsewhere, so a stale one is worse than none. This checks that:
#
#   - each file exists, and each name after it is still in that file as a whole
#     word. `Type.init?(url:)` checks `Type` and `init`;
#   - every invariant is pinned: a test, or a check in a script, carries its tag
#     as a whole comment line (`// THREAT-MODEL I15, I24` above a test, or
#     `# THREAT-MODEL I12` above a check). Tag a test only when it would fail if
#     the rule broke. MANUAL below names any that only a person can check;
#   - no tag names an invariant the model doesn't have;
#   - the rules no unit test can reach hold. Those are the `require` lines.
#
# It's a grep, not a parser, on purpose, like check-network-rules.sh: no
# dependencies, about a second, and `scripts/run-tests.sh` calls it before every
# unit run. docs/notes/09-threat-model-and-decision-checks.md has the details.
#
set -u
cd "$(dirname "$0")/.."

MODEL=THREAT-MODEL.md

# Invariants only a person can check, with why. None today. Each would still
# need its pointers: MANUAL[I99]="why"
typeset -A MANUAL

[[ -f "$MODEL" ]] || { print -u2 "$MODEL is missing."; exit 1; }

# One line per pointer: "<id>\t<path>\t<symbol>", with an empty symbol for the
# path itself. Only the text after "Enforced:" counts, so names in the rule's
# own wording (`.public`, `completeUntilFirstUserAuthentication`) aren't taken
# for pointers.
pointers="$(awk '
  function flush(   rest, tok, path) {
    if (id == "") return
    n = index(block, "Enforced:")
    if (n == 0) { print id "\t\t"; id = ""; return }
    rest = substr(block, n + 9)
    path = ""
    while (match(rest, /`[^`]+`/)) {
      tok = substr(rest, RSTART + 1, RLENGTH - 2)
      rest = substr(rest, RSTART + RLENGTH)
      if (tok ~ /^[A-Za-z0-9_.-]+(\/[A-Za-z0-9_.*-]+)+$/ || tok ~ /^[A-Za-z0-9_.-]+\.(swift|plist|sh|xcproj|entitlements|md)$/) {
        path = tok; print id "\t" path "\t"
      } else if (tok ~ /^[A-Za-z_.][A-Za-z0-9_.?]*(\(.*\))?$/) {
        print id "\t" path "\t" tok
      }
    }
    id = ""
  }
  /^ *- (I[0-9]+[a-z]?|G[0-9]+) / {
    flush()
    match($0, /(I[0-9]+[a-z]?|G[0-9]+)/); id = substr($0, RSTART, RLENGTH)
    block = $0; next
  }
  id != "" && /^ +[^ -]/ { block = block " " $0; next }
  { flush() }
  END { flush() }
' "$MODEL")"

failures=0
fail() { print -u2 "$MODEL $1: $2"; failures=$((failures + 1)); }

typeset -A ids
while IFS=$'\t' read -r id file sym; do
  [[ -z "$id" ]] && continue
  ids[$id]=1
  if [[ -z "$file" && -z "$sym" ]]; then
    fail "$id" "has no \"Enforced:\" pointers."
    continue
  fi
  if [[ -z "$file" ]]; then
    fail "$id" "\`$sym\` comes before any file."
    continue
  fi
  if [[ "$file" == *'*'* ]]; then
    matches=( ${~file}(N) )
    (( ${#matches} )) || fail "$id" "\`$file\` matches no file."
    continue
  fi
  if [[ ! -f "$file" ]]; then
    [[ -z "$sym" ]] && fail "$id" "\`$file\` doesn't exist."
    continue
  fi
  [[ -z "$sym" ]] && continue
  # `PushPayload.init?(userInfo:)` -> PushPayload init
  name="${sym%%\(*}"
  for part in ${(s:.:)name}; do
    part="${part%\?}"
    [[ -z "$part" ]] && continue
    if ! grep -qw -- "$part" "$file"; then
      fail "$id" "\`$part\` (from \`$sym\`) isn't in $file."
    fi
  done
done <<< "$pointers"

# Rules no unit test can reach. Each line must be there as written.
require() {  # <id> <file> <fixed string> [count]
  local n; n=$(grep -vE '^[[:space:]]*//' "$2" 2>/dev/null | grep -cF -- "$3")
  (( n >= ${4:-1} )) || fail "$1" "$2 should have \`$3\`${4:+ ($4 times)}."
}
# Fails for each line of app code matching a pattern, except in the file allowed
# to, which can be a glob naming two.
only() {  # <id> <pattern> <file allowed to> <what>
  local hit
  while IFS= read -r hit; do
    [[ -z "$hit" || "${hit%%:*}" == ${~3} ]] && continue
    fail "$1" "${hit%%:*}:${${hit#*:}%%:*} $4."
  done < <(grep -rnE --include='*.swift' "$2" Pondscroll | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//')
}

WEB=Pondscroll/Features/Articles/ArticleWebView.swift
READER=Pondscroll/Features/Articles/ArticleReaderView.swift
LOCAL=Pondscroll/Extraction/LocalReadability.swift
ENV=Pondscroll/App/AppEnvironment.swift

# The opener and the share button are the two ways a feed's address leaves the
# app, and both ask `isWebURL` first.
# THREAT-MODEL I6
only I6 '(NSWorkspace\.shared\.open|UIApplication\.shared\.open|[^.]openURL)\(' $WEB "opens a URL. ArticleWebView.openExternally does that, after checking the scheme"
only I6 '\bShareLink\(' $READER "shares something. Only the reader's share button does, after checking the scheme"
require I6 $WEB 'guard ArticleWebView.isWebURL(url) else { return }'
require I6 $READER 'if let url = article?.url, ArticleWebView.isWebURL(url) {'

# A test can't make a WKScriptMessage.
# THREAT-MODEL I10
require I10 $WEB 'guard message.frameInfo.isMainFrame else { return }'

# THREAT-MODEL I12
SUMMARIZER=Pondscroll/Intelligence/ArticleSummarizer.swift
CLOUD=Pondscroll/Intelligence/PrivateCloudSummarizer.swift
SUMMARY=Pondscroll/Features/Articles/ArticleSummaryModel.swift
only I12 '\bLanguageModelSession\(' 'Pondscroll/Intelligence/(ArticleSummarizer|PrivateCloudSummarizer).swift' "talks to a language model. Only the two summarizers do"
# Making the model contacts Apple, so only its lazy property may.
only I12 'PrivateCloudComputeLanguageModel\(' $CLOUD "uses Apple's servers. Only PrivateCloudSummarizer does"
require I12 $CLOUD 'private lazy var model = PrivateCloudComputeLanguageModel()'
only I12 '\bPrivateCloudSummarizer\(' $ENV "makes the summarizer that sends articles to Apple. Only AppEnvironment does, for ArticleSummaryModel"
only I12 '\bcloudSummarizer\b' 'Pondscroll/(App/AppEnvironment|Features/Articles/ArticleSummaryModel).swift' "reaches Private Cloud Compute without the reader's choice being checked"
require I12 $SUMMARY 'settings.summaryPreference.allowsCloud ? cloudSummarizer : nil'
require I12 $SUMMARIZER 'private let model: SystemLanguageModel'
require I12 $SUMMARIZER 'model: self.model,'

# THREAT-MODEL I13
SHEET=Pondscroll/Features/Articles/ArticleSummarySheet.swift
require I13 $SHEET 'Text(model.summary)'
only I13 '(AttributedString\(markdown|LocalizedStringKey\()' - "reads text as markdown, which a summary mustn't be"

# The parts of the extraction web view that are private, or that WebKit runs.
# THREAT-MODEL I17
require I17 $LOCAL 'if let blocker = await Self.subresourceBlocker() {'
require I17 $LOCAL 'configuration.userContentController.add(blocker)'
require I17 $LOCAL '"url-filter":".*"},"action":{"type":"block"}'
require I17 $LOCAL 'webView.navigationDelegate = observer'
require I17 $LOCAL 'guard awaitingDocumentLoad,'
require I17 $LOCAL 'awaitingDocumentLoad = false'
require I17 $LOCAL 'try await observer.wait(for: Self.timeout)'
require I17 $LOCAL 'timeout: Duration = .seconds(30)'

# THREAT-MODEL I18
require I18 Pondscroll/Extraction/BundledReadability.swift 'bundle.url(forResource: "Readability", withExtension: "js")'
require I18 $LOCAL 'BundledReadability.script()'

# THREAT-MODEL I34
require I34 $ENV '? EphemeralCredentialStore() : KeychainCredentialStore())'
require I34 $ENV '? EphemeralServiceKeyStore() : KeychainServiceKeyStore())'
require I34 $ENV 'uiTesting || Self.isHostingTests || !UbiquitousKeyValueStore.isAvailable'
require I34 $ENV 'let wantsMemory = inMemory ?? (uiTesting || Self.isHostingTests)'
require I34 $ENV 'UserDefaults(suiteName: Self.uiTestingDefaultsSuite)'

# THREAT-MODEL I36
require I36 $LOCAL 'let pageSession = session.withOwnCookies()'
require I36 $LOCAL 'defer { pageSession.finishTasksAndInvalidate() }'
require I36 Pondscroll/App/RootView.swift 'await environment.purgeSharedSessionLeftovers()'

# Every invariant is pinned by a tagged test or check, or named in MANUAL; and
# every tag names an invariant that exists. Tags come from whole comment lines
# in the unit and UI tests and in scripts, so prose that mentions one doesn't count.
typeset -A tagged
for hit in ${(f)"$(grep -rnE '^[[:space:]]*(//|#) THREAT-MODEL( [IG][0-9]+[a-z]?,?)+[[:space:]]*$' PondscrollTests PondscrollUITests scripts)"}; do
  where="${hit%%:*}:${${hit#*:}%%:*}"
  line="${hit#*THREAT-MODEL }"
  for t in ${=line//,/}; do
    tagged[$t]=1
    (( ${+ids[$t]} )) || fail "$t" "is tagged at $where, but $MODEL has no $t."
  done
done
for id in ${(on)${(k)ids}}; do
  (( ${+tagged[$id]} || ${+MANUAL[$id]} )) && continue
  fail "$id" "isn't pinned: tag the test that fails when it breaks (// THREAT-MODEL $id), or add a check here."
done
for id in ${(k)MANUAL}; do
  (( ${+ids[$id]} )) || fail "$id" "is in MANUAL, but $MODEL has no $id."
done

if (( failures > 0 )); then
  print -u2 "\n$failures problem(s) with $MODEL. Point each invariant at the code that enforces it"
  print -u2 "now, rewrite the invariant if the rule changed, fix the code a check names, or tag the test"
  print -u2 "that pins a new invariant. See docs/notes/09-threat-model-and-decision-checks.md."
  exit 1
fi

print "threat model: ok (${#ids} invariants: $(( ${#ids} - ${#MANUAL} )) pinned, ${#MANUAL} checked by hand)"
