# Threat model: Pondscroll
<!-- threat-model-format: 1 -->

What Pondscroll protects, from whom, and which rules in the code do it. It was written on
2026-12-31 (#134) from five security audits (their issues are #35 to #60) and checked against
the code. `SECURITY.md` is the public policy; this is the detail behind it.

**Read it before changing anything an "Enforced:" line names.** A change that moves or replaces
one of those checks updates this file in the same commit. `scripts/check-threat-model.sh` checks
that each rule's code is still there and that a test or check pins it (#137).

## System

An RSS reader for iPhone, iPad and Mac (OS 27), sold through the App Store. One SwiftUI and
SwiftData app with no extensions, no package dependencies and no server of its own. It signs in
to one FreshRSS server, syncs over the Google Reader API, keeps articles in a local SwiftData
store, and shows them in a `WKWebView`. Full text comes from Mozilla's Readability.js, which is
bundled and runs on the device, or from a FiveFilters or Mercury server the reader sets up.
Summaries use Apple's on-device model, or its Private Cloud Compute if the reader turns that on. iCloud sync is optional. Tips go through StoreKit. There
are no analytics. The Mac app is sandboxed with the hardened runtime.

`PondscrollTests/`, `PondscrollUITests/`, `scripts/` and `docs/` don't ship.

## Principals

- P1 Feed publisher: anyone who writes a feed the reader subscribes to. Controls: an item's
  title, author, link, dates, categories and HTML body, as FreshRSS relays them. Trusted for:
  nothing. This is the main attacker, because subscribing is all it takes.
- P2 Article site: whoever answers when Pondscroll fetches an article's page or an image in it.
  Often P1. Controls: the response, its headers, size and redirects. Trusted for: nothing.
- P3 FreshRSS server: the one the reader signed in to, possibly compromised. Controls: every sync
  response, article ids, the feed list, favicon addresses and redirects. Trusted for: the username
  and API password, what's read and unread, and which articles exist. Not trusted for: the shape,
  size or safety of a response.
- P4 Full-text service: a FiveFilters or Mercury server the reader set up. Controls: the HTML and
  metadata it returns. Trusted for: the address of each article sent to it, and its own API key.
  Not trusted for: the HTML.
- P5 Network attacker: someone on the path. TLS stops them, using the system's trust store with no
  pinning. They can still control DNS answers. Trusted for: nothing.
- P6 Someone with the device, or with a backup of it. Out of scope while the device is unlocked
  (`SECURITY.md`, "Out of Scope").
- P7 The reader: chooses the server, services, prompt and settings. Trusted for: everything.
- P8 Apple: iCloud, Keychain, StoreKit, the on-device model and Private Cloud Compute.
  Trusted for: what each promises.
- P9 Maintainer (Eric): signs and ships the build. Trusted for: everything.

## Assets

- A1 The FreshRSS username and API password. They read and change the whole account.
- A2 A full-text service's API key.
- A3 What the reader reads: subscriptions, cached articles, read state and summaries.
- A4 Read state and the cached library: losing or silently changing them is the app's worst
  ordinary failure.
- A5 The app opening and staying usable. A hostile item must not crash it on every launch.
- A6 The devices around the reader on their own network.
- A7 What the reader sees being what it claims to be: no page or form posing as Pondscroll.

## Wanted

What an audit should look for.

- W1 Script from a feed, page or service runs, or anything of theirs navigates the reader or
  submits a form. Where: S1, S2.
- W2 A sign-in or service key goes to another party, or is readable outside the Keychain. Where:
  S3, S4, S5.
- W3 Feed content reaches a private address through a fetch the app makes itself. Where: S2, S4.
- W4 A hostile or broken response loses articles or read state, or looks like a complete answer
  when it isn't. Where: S3.
- W5 Input crashes the app, hangs sync for good, or grows memory without limit. Where: S1 to S4.
- W6 A link opens anything other than a web page. Where: S1.
- W7 Removing an account leaves its articles behind, or mixes two accounts. Where: S3, S5.

## Not wanted

Accepted risks. Don't report these again unless something they rest on has changed.

- N1 Opening an article tells image hosts the reader's IP address, and sends them a referrer.
  Reason: it's how RSS readers and browsers work, and many sites refuse images without a referrer.
  Source: `SECURITY.md`.
- N2 DNS rebinding can still win the gap between the address check and the connection. Reason: the
  request is blind and needs the reader to open that article. Source: `SECURITY.md`, #45.
- N3 The FreshRSS server sees everything the reader reads and holds the password. Reason: that's
  what it's for. Source: `SECURITY.md`.
- N4 A full-text service learns the address of each article fetched through it. Reason: the reader
  set it up. Source: `SECURITY.md`.
- N5 The FiveFilters key travels in the query string. Reason: Full-Text RSS accepts it no other
  way. It's pinned to its host instead (I31). Source: #47.
- N6 The article cache uses the system's default file protection and is in backups. Reason: the iOS
  default, and the class most readers use. Source: `SECURITY.md`.
- N7 Synced settings, including service addresses, aren't end-to-end encrypted in iCloud. Reason:
  no credential or key is among them (I33). Source: `SECURITY.md`.
- N8 A subscription list that's cut short but not empty still removes the feeds it leaves out, with
  their articles. Reason: it can't be told apart from unsubscribing, and refusing it would block a
  real one for good. Source: #49.
- N9 Marking articles read by absence reports a count and doesn't ask. Reason: it reports what
  happened on another device. Source: #54.
- N10 When a JSON object repeats a key, the first wins, unlike in most other parsers. Reason:
  Foundation has no setting for it and no known server does it. Source: #58.
- N11 A redirect to `file:` or `data:` never reaches the favicon redirect rule. Reason: the system
  refuses it, and the bytes would still have to look like an image. Source: #59.
- N12 A feed's own `<category>` can claim an item is already read. Reason: sync puts it back
  to what the server says. Source: #60.
- N13 A summary can be steered by text in the article. Reason: the result is shown as plain text
  and does nothing (I13), and the article could say the same thing itself. Source: #47.
- N14 The UI-test launch arguments work in release builds. Reason: only someone who can already run
  things as the reader can pass them, and they swap the real store and Keychain for empty ones.
  Source: audit 2, hardening note 11.
- N15 With Private Cloud Compute on, Apple receives the article's text and the summary
  instructions. Reason: the reader chose it, Settings says so, and Apple's published design keeps
  neither. Source: `SECURITY.md`, #76.

## Validation

- V1 A finding names the principal, the exact input, and the path from where it enters to where it
  does harm.
- V2 It has to give the attacker something they don't already have. A feed can already show any
  text, picture or link, and a tap on a link already opens a browser.
- V3 Reproduce it against the real code with `scripts/run-tests.sh unit` and
  `PondscrollTests/Support/StubURLProtocol.swift`, or a real `WKWebView`. Never send test traffic to
  the live server in `.env.local`.
- V4 Weakening a check named under "Enforced:" is a finding even if another layer still holds.
- V5 A real, unfixed hole stays out of this file, commits and public issues until the release that
  fixes it (`CLAUDE.md`, "GitHub mirror").

## Surfaces

### S1 The reader: showing an article

- paths: `Pondscroll/Extraction/HTMLSanitizer.swift`, `Pondscroll/Extraction/EmbedPlaceholder.swift`,
  `Pondscroll/Extraction/ImageNotes.swift`, `Pondscroll/Features/Articles/`, `Pondscroll/Intelligence/`
- reached by: P1, P2, P3, P4
- input: article HTML, title, author, link and dates
- invariants:
  - I1 Page JavaScript is off in every frame, so only the app's own scripts run. Enforced:
    `Pondscroll/Features/Articles/ArticleWebView.swift` `makeConfiguration`.
  - I2 Every body, from a feed, a page or a service, goes through one allow-list of elements,
    attributes and URL schemes (`http`, `https`, `mailto`) before it's stored. Enforced:
    `Pondscroll/Extraction/HTMLSanitizer.swift` `sanitize`; `Pondscroll/Networking/GReaderDTOs.swift`
    `contentHTML`; `Pondscroll/Extraction/FullTextExtractor.swift` `extract`.
  - I3 The scheme check reads a URL the way WebKit will, character references included (#52).
    Enforced: `Pondscroll/Extraction/HTMLSanitizer.swift` `isAllowedURL`, `decodedEntities`.
  - I4 No `<iframe>` reaches the reader. It becomes a card that names the host it opens, on a tap.
    Enforced: `Pondscroll/Extraction/HTMLSanitizer.swift` `emitOpenTag`;
    `Pondscroll/Extraction/EmbedPlaceholder.swift` `markup`.
  - I5 The reader's main frame shows only the document the app loaded. A tapped link opens outside
    the app, and a form submission is refused in every frame (#38, #46). Enforced:
    `Pondscroll/Features/Articles/ArticleWebView.swift` `route`, `policy`.
  - I6 Only `http` and `https` leave the app, by the link opener, the headline or the share button
    (#36). Enforced: `Pondscroll/Features/Articles/ArticleWebView.swift` `isWebURL`,
    `openExternally`; `Pondscroll/Features/Articles/ReaderDocument.swift` `isWebURL`;
    `Pondscroll/Features/Articles/ArticleReaderView.swift` `isWebURL`.
  - I7 The document's base URL, which decides its origin, is a web address or nothing (#35).
    Enforced: `Pondscroll/Features/Articles/ArticleWebView.swift` `webBaseURL`.
  - I8 Titles, authors and dates are escaped before they go into the document. Enforced:
    `Pondscroll/Features/Articles/ReaderDocument.swift` `escaped`.
  - I9 The reader's web view keeps no cookies or storage on disk, and asks for Global Privacy
    Control. Enforced: `Pondscroll/Features/Articles/ArticleWebView.swift` `makeConfiguration`,
    `nonPersistent`, `globalPrivacyControlEnabled`.
  - I10 The page can tell the app one thing, a scroll position, and only from the main frame. It's
    held between 0 and 1 before it's stored. Enforced:
    `Pondscroll/Features/Articles/ArticleWebView.swift` `userContentController`;
    `Pondscroll/Persistence/SwiftDataStore.swift` `setReadingProgress`.
  - I11 A feed's body is cut at 4,000,000 characters before it's parsed or stored (#42). Enforced:
    `Pondscroll/Networking/GReaderDTOs.swift` `cappedContentHTML`, `maximumContentCharacters`.
  - I12 Article text is summarised on the device and sent nowhere, unless the reader chose Private
    Cloud Compute in Settings (#76). It's off by default, chosen on each device and never synced.
    While it's off, Apple isn't contacted at all. With "for Long Articles", only an article the
    on-device model can't fit is sent. Enforced:
    `Pondscroll/Features/Articles/ArticleSummaryModel.swift` `permittedCloud`, `route`;
    `Pondscroll/Features/Settings/AppSettings.swift` `summaryPreference`;
    `Pondscroll/Intelligence/ArticleSummarizer.swift` `SystemLanguageModel`;
    `Pondscroll/Intelligence/PrivateCloudSummarizer.swift` `PrivateCloudComputeLanguageModel`.
  - I13 A summary is shown as plain text and never becomes part of the document. Enforced:
    `Pondscroll/Features/Articles/ArticleSummarySheet.swift` `Text`.

### S2 Fetching article pages and images

- paths: `Pondscroll/Extraction/LocalReadability.swift`, `Pondscroll/Extraction/PrivateNetworkGuard.swift`,
  `Pondscroll/Extraction/BoundedResponse.swift`, `Pondscroll/Intelligence/ImageText.swift`
- reached by: P1, P2, P5
- input: the link and image addresses in an item, and what those hosts answer
- invariants:
  - I14 The app fetches a page or an image itself only over `https`, and never from a host that is,
    or resolves to, a loopback, private, link-local or `.local` address (#45). Enforced:
    `Pondscroll/Extraction/PrivateNetworkGuard.swift` `validate`, `isBlocked`;
    `Pondscroll/Extraction/LocalReadability.swift` `extract`;
    `Pondscroll/Intelligence/ImageText.swift` `fetch`.
  - I15 Every redirect of those fetches passes the same check. Enforced:
    `Pondscroll/Extraction/PrivateNetworkGuard.swift` `PublicHostRedirectPolicy`.
  - I16 A page is refused past 16 MB and an image past 8 MB, counted as it arrives. Enforced:
    `Pondscroll/Extraction/BoundedResponse.swift` `data`, `BoundedBodyReader`, `maximumBytes`;
    `Pondscroll/Intelligence/ImageText.swift` `maximumBytes`.
  - I17 Readability works on the page with its own JavaScript off, every subresource blocked, no
    navigation, no lasting storage and a 30-second limit. Enforced:
    `Pondscroll/Extraction/LocalReadability.swift` `makeConfiguration`, `subresourceBlocker`,
    `LoadObserver`, `timeout`.
  - I18 Readability.js comes only from the app bundle. Enforced:
    `Pondscroll/Extraction/BundledReadability.swift` `script`.
  - I36 The app's own requests keep no cookies, cache or credentials. The one exception is an
    article page, which has cookies of its own until that fetch ends (#135). Every one of them
    asks for Global Privacy Control (#136). Enforced:
    `Pondscroll/Networking/PrivateSession.swift` `keepingNothing`, `withOwnCookies`,
    `SharedSessionLeftovers`; `Pondscroll/Extraction/LocalReadability.swift` `withOwnCookies`;
    `scripts/check-network-rules.sh`.

### S3 Sync with FreshRSS, and the store

- paths: `Pondscroll/Networking/GReader*.swift`, `Pondscroll/Networking/StreamID.swift`,
  `Pondscroll/Networking/FaviconLoader.swift`, `Pondscroll/Sync/`, `Pondscroll/Persistence/`
- reached by: P3, P1, P5
- input: every sync response, and favicons
- invariants:
  - I19 The server address must be `https`. Enforced:
    `Pondscroll/Networking/GReaderEndpoint.swift` `GReaderEndpoint`, `insecureScheme`;
    `Pondscroll/Features/Settings/ServerAddress.swift` `parse`.
  - I20 An unread list that isn't complete marks nothing read. That covers a list cut at the
    ceiling, a page of ids that can't be read, and an empty page that says there's more (#44, #50).
    Enforced: `Pondscroll/Networking/GReaderClient.swift` `allItemIDs`, `ItemIDList`;
    `Pondscroll/Sync/SyncEngine.swift` `reconcile`.
  - I21 Paging always ends: at the end of the list, at the ceiling, or after a set number of
    requests (#44). Enforced: `Pondscroll/Networking/GReaderClient.swift` `allItemIDs`,
    `requestBudgetMultiplier`, `maxUnreadIDs`.
  - I22 An empty subscription list deletes nothing (#49). Enforced:
    `Pondscroll/Sync/SyncEngine.swift` `pullFeedTree`;
    `Pondscroll/Persistence/SwiftDataStore.swift` `replaceFeeds`.
  - I23 A time from the server is held to a plausible range, and turning one into an integer can't
    trap (#37). Enforced: `Pondscroll/Networking/GReaderDTOs.swift` `plausibleSeconds`, `crawledAt`;
    `Pondscroll/Networking/GReaderClient.swift` `epochUnits`. The same goes for a number in the
    settings, which can come from iCloud (#135). Enforced:
    `Pondscroll/Features/Settings/AppSettings.swift` `wholeNumber`, `clamp`.
  - I24 Mark All Read never covers a time later than now. Enforced:
    `Pondscroll/Sync/PendingOperationQueue.swift` `markAllRead`;
    `Pondscroll/Networking/GReaderDTOs.swift` `storedCrawledAt`.
  - I25 An article id has one spelling in the store, whichever form the server sent. Enforced:
    `Pondscroll/Networking/StreamID.swift` `canonical`.
  - I26 A sign-in or edit token over 8,192 characters is refused, and an HTML page is never read as
    a sign-in answer. Enforced: `Pondscroll/Networking/GReaderClient.swift` `parseAuthToken`,
    `currentEditToken`, `maxTokenCharacters`.
  - I27 A favicon comes only from the server's own host and port over `https`, redirects included.
    It's at most 512 KB and has to begin like an image. Enforced:
    `Pondscroll/Networking/FaviconLoader.swift` `fetch`, `matches`, `SameHostRedirectPolicy`,
    `maxBytes`, `looksLikeImage`.
  - I35 Every sync answer has a size limit, counted as it arrives. One that goes over is an error,
    and no part of it is used (#135). Enforced: `Pondscroll/Networking/GReaderClient.swift`
    `bounded`, `maxResponseBytes`, `maxContentsResponseBytes`, `maxTokenResponseBytes`;
    `scripts/check-network-rules.sh`.
  - I37 A sign-in is followed only within the server's own scheme, host and port, and every other
    sync or service request only to `https`. An address with a part that can't be read matches
    nothing (#135). Enforced: `Pondscroll/Networking/GReaderClient.swift` `performLogin`,
    `RedirectRecorder`; `Pondscroll/Extraction/RemoteExtractionService.swift` `RedirectRecorder`;
    `Pondscroll/Networking/WebOrigin.swift` `isSame`; `scripts/check-origin-rules.sh`.
  - I38 A fetch from the store has a limit, goes a page at a time, or says what bounds it (#135).
    Enforced: `Pondscroll/Persistence/PagedFetch.swift` `forEachPage`;
    `Pondscroll/Persistence/SwiftDataStore.swift` `matches`; `scripts/check-fetch-rules.sh`.
  - I28 Removing or switching the account waits for the running sync to stop, then deletes
    everything cached (#43). Enforced: `Pondscroll/App/AppEnvironment.swift` `stopSync`, `signOut`,
    `purgeCachedData`; `Pondscroll/Persistence/SwiftDataStore.swift` `deleteEverything`.

### S4 Full-text services

- paths: `Pondscroll/Extraction/RemoteExtractionService.swift`,
  `Pondscroll/Extraction/FullTextExtractor.swift`
- reached by: P4, P1, P5
- input: the service's JSON and HTML
- invariants:
  - I29 The service's address and the article's link must both be `https`. Enforced:
    `Pondscroll/Extraction/RemoteExtractionService.swift` `RemoteExtractionService`, `extract`.
  - I30 A service's answer is refused past 16 MB, and its HTML goes through the same allow-list as
    a feed's (I2). Enforced: `Pondscroll/Extraction/RemoteExtractionService.swift` `extract`;
    `Pondscroll/Extraction/FullTextExtractor.swift` `extract`.
  - I31 The API key goes only to the host it was saved for. A key saved before that rule takes the
    first host it's used with (#47). Enforced: `Pondscroll/Networking/ServiceKeyStore.swift` `key`,
    `ServiceKeyHost`.

### S5 Credentials and iCloud

- paths: `Pondscroll/Networking/CredentialStore.swift`, `Pondscroll/Networking/ServiceKeyStore.swift`,
  `Pondscroll/Features/Settings/CloudSettingsStore.swift`, `Pondscroll/App/AppEnvironment.swift`
- reached by: P6, P8
- input: the reader's sign-in, keys and settings, and what iCloud delivers
- invariants:
  - I32 The sign-in and service keys are kept only in the Keychain. The device's own copy can't
    leave it and is readable only while it's unlocked. There's one in iCloud Keychain as well once
    the reader turns sync on. Enforced:
    `Pondscroll/Networking/CredentialStore.swift` `KeychainScope`, `accessibility`,
    `KeychainCredentialStore`; `Pondscroll/Networking/ServiceKeyStore.swift`
    `KeychainServiceKeyStore`.
  - I33 Only the settings on a fixed list go to the iCloud key-value store, and no credential or key
    is on it. Enforced: `Pondscroll/Features/Settings/AppSettings.swift` `synced`;
    `Pondscroll/Features/Settings/CloudSettingsStore.swift` `mirrors`.
  - I34 Tests and UI-test launches never open the real Keychain, store or iCloud. Enforced:
    `Pondscroll/App/AppEnvironment.swift` `EphemeralCredentialStore`, `isHostingTests`,
    `uiTestingDefaultsSuite`.
