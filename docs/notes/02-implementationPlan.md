# Pondscroll — Implementation Plan

## Context

Eric has used Reeder Classic as his daily RSS reader for over a decade. Since iOS 26 it has a layout bug on iPad — switching out of and back into the app with an article open squishes content to the left as if on an iPhone. The developer hasn't responded to multiple reports and has moved to Reeder 2, a subscription product with a feature set Eric doesn't want.

Pondscroll replaces it: a personal, single-account FreshRSS client that keeps Reeder Classic's minimalism and cuts the feature set further to just what Eric uses. One SwiftUI codebase across iPhone, iPad and Mac. Not intended for the App Store, though that may change.

Requirements come from `docs/notes/01-startingPlace.md` and the annotated screenshots in `docs/screenshots/`. Nothing here has been built yet — the repo holds only Xcode's default template.

### Decisions settled during planning

| Area | Decision |
|---|---|
| Full text | Bundle Mozilla Readability and run it on-device first; self-hosted FiveFilters / Mercury / readability-js stay as optional configured fallbacks. Readability updates manually from Settings, never automatically on launch |
| Transport | `https://` only, everywhere. No `http://` support, no ATS exception |
| Persistence | SwiftData, with all data access behind a repository protocol so the store can be swapped without touching views |
| Testing | Broad — Swift Testing for API/sync/extraction, XCUITest for navigation and layout |
| Platforms | Adaptive from day one via `NavigationSplitView`; visionOS dropped |
| Mark read | On open; toggle via Pane 3 bottom-bar dot **and** left-to-right swipe in Pane 2. A read article stays visible and selected in Pane 2 until a different article or category is chosen |
| iCloud | Settings only, `NSUbiquitousKeyValueStore`. Credentials in Keychain. FreshRSS remains source of truth for read state |
| Search | Local cache only, scoped to current selection, live-filtering titles and bodies |

### Naming

Reeder's Pane 1 (accounts) is dropped. Pondscroll panes are numbered per Eric's notes:

- **Pane 1** — feeds sidebar, grouped by FreshRSS category, collapsible, with unread counts
- **Pane 2** — article list for the selected feed or category, date-grouped
- **Pane 3** — article reader, full screen

## Architecture

Single multiplatform target. Swift 6 language mode, strict concurrency.

```
Pondscroll/
├── App/                  PondscrollApp, RootView, AppEnvironment
├── Design/               Typography, Spacing, Palette, GlassStyles
├── Networking/           GReaderClient, Endpoints, DTOs, AuthStore
├── Persistence/          Models (SwiftData), Stores (protocols), SwiftDataStore
├── Sync/                 SyncEngine, PendingOperationQueue, CachePruner
├── Extraction/           FullTextExtractor, LocalReadability, RemoteServices
├── Intelligence/         ArticleSummarizer
├── Features/
│   ├── Feeds/            Pane 1
│   ├── Articles/         Pane 2
│   ├── Reader/           Pane 3
│   └── Settings/
└── Resources/            Readability.js, default-article.css
```

Anything placed inside `Pondscroll/` is auto-added to the app target — the project uses Xcode 16 file-system synchronized groups (`objectVersion = 77`). Keep docs and fixtures out of it; test fixtures belong in the test target's own folder.

### Data model (SwiftData)

- **`FeedCategory`** — `id` (`user/-/label/Technology`), `name`, `isCollapsed`, `sortIndex`
- **`Feed`** — `id` (`feed/123`), `title`, `siteURL`, `feedURL`, `iconData`, `categoryID`, `sortIndex`
- **`Article`** — `id` (GReader long form), `feedID`, `title`, `author`, `url`, `publishedAt`, `contentHTML`, `extractedHTML`, `aiSummary`, `isRead`, `readAt`
- **`PendingOperation`** — `id`, `kind` (`markRead` / `markUnread` / `markAllRead`), `targetID`, `streamID`, `beforeTimestamp`, `createdAt`

Unread counts are derived from `Article`, not stored on `Feed` — the server's counts are used only to detect drift and trigger a fuller pull.

### Repository seam

```swift
protocol ArticleStore: Sendable {
    func articles(matching: ArticleQuery) async throws -> [Article]
    func upsert(_ articles: [ArticleDTO]) async throws
    func setRead(_ id: String, _ isRead: Bool) async throws
    func prune(readBefore: Date) async throws
}
```

Views depend on the protocol, never on `ModelContext` directly. `@Query` is used only where a view genuinely needs live SwiftData observation, and those call sites are listed in the chunk that introduces them so they're easy to find if the store is ever swapped.

## Chunks

Each chunk is a self-contained unit sized to fit inside a single Pro usage window, ends in a green build plus passing tests, and gets its own commit. **Every chunk ends by appending a short status entry to `docs/notes/progress.md`** — what landed, what's stubbed, what the next chunk needs to know. That file is the handoff: a fresh session reads it plus this plan and has full context without re-deriving anything.

Chunks 1–3 have no UI at all. That's deliberate — the sync layer is where silent data loss hides, and it's far cheaper to get right against fixtures than through the UI.

---

### Chunk 0 — Foundation

Scrub the template and set up the skeleton.

- Delete `ContentView.swift`. Rewrite `PondscrollApp.swift` against the new root.
- `project.pbxproj`: `SWIFT_VERSION` 5.0 → 6.0, drop `xros`/`xrsimulator` from `SUPPORTED_PLATFORMS`, `TARGETED_DEVICE_FAMILY` `"1,2,7"` → `"1,2"`.
- Add unit test target (Swift Testing) and UI test target.
- Create the folder structure above with `Design/` populated: typography scale, spacing constants, semantic colors that resolve in light and dark.
- `.gitignore`: cover the new test targets' artifacts. `docs/DEV_INSTANCE.md` is already ignored; add `.env*` as well so environment files can't be committed either.

**Verify:** builds clean for iOS Simulator and macOS; empty test suites run green.

---

### Chunk 1 — GReader API client

Pure networking, no persistence, no UI.

- `GReaderClient` as an `actor`. Base URL is `<host>/api/greader.php`; all paths hang off `/reader/api/0/`.
- Auth: `POST accounts/ClientLogin` with `Email`/`Passwd` → parse `Auth=` from the line-based response. Send as `Authorization: GoogleLogin auth=<token>` on every subsequent call. `GET reader/api/0/token` → edit token, POSTed as `T=` on all mutations. Re-fetch both on 401 and retry once.
- Read endpoints: `subscription/list`, `tag/list`, `unread-count` (all `?output=json`); `stream/items/ids?s=&n=&xt=&c=` paginating on the returned `continuation` until absent.
- Content: `POST stream/items/contents` with repeated `i=` params, batched at 100 IDs per request.
- Mutations: `POST edit-tag` (`T`, `i`, `a`, `r`), `POST mark-all-as-read` (`T`, `s`, `ts` — **nanoseconds**).
- Stream ID constants: `feed/<id>`, `user/-/label/<name>` (URL-encoded), `user/-/state/com.google/reading-list`, `.../read`.
- **`https://` only.** URLs are rejected at validation if the scheme isn't `https`. No ATS exception in Info.plist — the default policy stands. This applies equally to the supplemental services in Chunk 8.
- Credentials to Keychain via a `CredentialStore` wrapper. Never `UserDefaults`.

**Tests:** record real JSON from the test account into test-target fixtures. Cover DTO decoding for every endpoint, continuation paging across multiple pages, malformed/empty responses, 401 → re-auth → retry, rejection of non-`https` URLs, and correct URL-encoding of category names containing spaces and punctuation.

**Verify:** `RunSomeTests` green. A live integration test reading credentials from environment variables, excluded from the default suite and skipped automatically when those variables are absent.

---

### Chunk 2 — Persistence

- The four `@Model` types above, with indexes on `Article.feedID`, `Article.isRead`, `Article.publishedAt`.
- `ArticleStore` / `FeedStore` protocols plus their SwiftData implementations.
- `ArticleQuery` value type expressing the filters Pane 2 needs: scope (all / category / feed), read filter (unread / all), search text, sort.
- Mapping from Chunk 1's DTOs into models — the only place that conversion lives.

**Tests:** in-memory `ModelContainer`. Upsert idempotency (same article twice doesn't duplicate or clobber local read state), query filtering for each scope/filter combination, pruning by date boundary including the `0 days` edge.

**Verify:** tests green. No UI yet.

---

### Chunk 3 — Sync engine

- `SyncEngine.sync()` ordering, which matters for conflict resolution: **push pending operations first, then pull.** FreshRSS is the source of truth, so the pull overwrites local state — pushing first is what keeps local changes from being silently discarded.
- Pull: feeds and categories → unread counts → unread IDs (paginated) → diff against local → fetch bodies for missing IDs only.
- `PendingOperationQueue`: mutations write locally and enqueue immediately so the UI never waits on the network. Queue drains on next sync, survives relaunch, and drops operations the server has since confirmed.
- `CachePruner`: deletes read articles older than the retention setting (0–30 days, default 30). Unread articles are never pruned.
- Offline: mutations queue silently, sync surfaces a non-blocking error state.

**Tests:** a mock `GReaderClient` conforming to a protocol the real one adopts. Cover push-before-pull ordering, a conflict where local and server disagree (server must win), queue survival across a simulated relaunch, pruning leaving unread articles untouched, and a partial-failure pull leaving the store consistent.

**Verify:** tests green. A temporary debug command that runs a real sync against `rss.fizi.ca` and prints resulting counts.

---

### Chunk 4 — Shell and Pane 1

First visible app.

- `NavigationSplitView` with sidebar (Pane 1) + detail (Pane 2); Pane 3 pushes onto the detail column. On iPhone this collapses to a stack automatically — one code path, per the single-codebase principle.
- iPad/Mac column widths roughly 30/70, with the sidebar user-resizable where the platform offers it.
- Pane 1 contents, top to bottom: settings icon top-left; server host; last sync time; total unread; `Feeds` header; then categories.
- Categories collapsible, showing category unread count; feeds nested beneath with favicon left of the name and their own unread count.
- Pull-to-refresh triggers `SyncEngine.sync()`.
- Liquid Glass materials for chrome, per Apple's iOS 26 guidance. No decorative animation — navigation stays instant.

**Verify:** run on iPhone and iPad simulators plus Mac. Confirm the iPad rotation and app-switch case that broke Reeder Classic: open an article, background the app, return, rotate — layout must hold.

---

### Chunk 5 — Pane 2 article list

- Header: category or feed name, unread count beneath.
- Date group headers in small text: `TODAY`, `YESTERDAY`, then `MONDAY, JULY 13, 2026`.
- Rows: favicon, feed name in caps, publish time right-aligned, title. No image previews, no text preview — matching the reference screenshots.
- Bottom bar, three positions (Reeder's star filter is dropped): mark-all-as-read on the left with a confirmation, unread/all filter toggle centred, search on the right.
- Left-to-right swipe on a row toggles read/unread.
- **Sticky read behaviour:** when an article is opened and marked read, it stays visible and selected in Pane 2 on return even under the Unread filter, giving a last chance to mark it unread. It disappears once a different article or category is selected. Implement as a `stickyArticleID` on the list view model, layered over the query result — not as a mutation of the stored read state.
- Search filters the local cache live over title and body within the current scope.

**Verify:** run against real data. Check group boundaries around midnight, the sticky-read flow end to end, and that mark-all-as-read applies only to the current scope.

---

### Chunk 6 — Pane 3 reader

- Full screen. Back to Pane 1/2 via left-edge swipe and an X button.
- Header: publish date and time, title, author, source.
- Body in a `WKWebView` wrapped for both UIKit and AppKit, with injected CSS for font family, size and theme. `WKWebView` rather than `AttributedString` because feed HTML carries images and embeds that need a real renderer.
- Bottom bar: read/unread dot, full-text button (stubbed this chunk), next article, share sheet. Star and Bionic Reading are both dropped per the notes.
- Typography controls: font size, system font family, reset to defaults. Persisted through the settings layer.
- Marks read on open.

**Verify:** read several real articles on all three platforms. Confirm font changes apply live and survive relaunch.

---

### Chunk 7 — Settings

- Presented from the Pane 1 top-left icon.
- Account: FreshRSS URL, username, API password. `https://` required — non-`https` input is rejected inline with a clear message, not a warning-and-proceed. Validate by attempting a real login before saving.
- Appearance: theme (automatic / light / dark), font, size, reset.
- Cache: retention slider 0–30 days.
- Supplemental services: enable/disable and URL per service, same `https`-only validation.
- Full text: Readability version row — current version, check-for-update button, rollback. Detail in Chunk 8.
- AI: system prompt editor with reset-to-default.
- iCloud toggle. `NSUbiquitousKeyValueStore` for all of the above except credentials, which stay in Keychain and sync through Apple's own mechanism.

**Verify:** change a setting on one device, confirm it appears on another. Confirm credentials never land in the key-value store.

---

### Chunk 8 — Full-text extraction

- **Local first:** bundle `Readability.js` (Mozilla, Apache 2.0) in `Resources/`. Fetch the article URL, load the HTML into an offscreen `WKWebView` with the correct base URL so relative links resolve, inject the script, evaluate `new Readability(document.cloneNode(true)).parse()`, take the returned JSON. A real DOM is required, which is why this runs in a web view rather than `JSContext`.
- **Remote fallbacks:** FiveFilters Full-Text RSS, Mercury Parser, readability-js, each behind a common `FullTextService` protocol.
- Bottom-bar button behaviour: local extraction runs first. If more than one remote service is also configured, long-press or a follow-up menu offers the choice; with exactly one configured, it's used directly with no menu — per the notes.
- Result cached to `Article.extractedHTML`, with a toggle back to the original feed content.

#### Readability updater

Updating is **manual and user-initiated**. Not on launch: a launch-time fetch would either block startup or swap the engine mid-session, leaving no way to tell which version produced a bad extraction. Fetching and executing remote JavaScript is also a supply-chain surface, and that JS runs against article HTML — worth keeping deliberate and auditable.

- The bundled copy in `Resources/` is a permanent floor. Always present, works offline, never deleted by an update.
- Settings row shows the active version and offers a check against the mozilla/readability GitHub releases API.
- Downloads the pinned release asset and **verifies its SHA-256 before accepting**. On mismatch, refuse and keep the current version.
- Downloaded versions land in Application Support. The previous version is retained so rollback is one tap; rollback to bundled is always available as a floor.
- Extraction runs in a non-persistent `WKWebsiteDataStore`, so injected script can't reach cookies or site storage.

Optional later addition, not in this chunk: a silent background *check* that badges the Settings row. Never auto-applies.

**Tests:** saved HTML fixtures from feeds known to be partial-text, asserting extraction recovers the body. Mock each remote service's response shape. Updater tests cover SHA mismatch → refusal, rollback restoring the prior version, and a corrupt download leaving the active version untouched.

**Verify:** run against a real partial-text feed from the test account and compare local extraction against the FiveFilters instance at `rss-ft.fizi.ca`. Exercise update and rollback end to end.

---

### Chunk 9 — Apple Intelligence summary

- `FoundationModels`: `SystemLanguageModel.default.availability` gates the feature. Hide the button entirely when unavailable rather than showing a dead control, and distinguish the unavailable reasons (`deviceNotEligible`, `appleIntelligenceNotEnabled`, `modelNotReady`) in any message shown.
- `LanguageModelSession(instructions:)` seeded with the user's configurable system prompt from Chunk 7.
- Stream the response into the sheet via `streamResponse(to:)` so output appears progressively.
- Cache to `Article.aiSummary`. On-device only — no third-party API surface, per the notes.

#### Length pre-check

The on-device model has a small context window, and long articles will exceed it. Handle it up front rather than discovering it at runtime:

- **First, at implementation time, check whether Foundation Models exposes a public token-counting API.** As of writing it does not appear to, so the plan assumes estimation — but confirm before building the fallback, since an exact count is strictly better.
- Estimate from character count of the extracted text (~4 characters per token) with a conservative margin.
- Over the threshold: the summarize button is disabled and states why — that the article is too long for on-device summarization — rather than silently failing or appearing broken.
- Catch `LanguageModelSession.GenerationError.exceededContextWindowSize` regardless, as a backstop for when the estimate is wrong.
- **Put the window size and margin in one constant, in one file.** When iOS 27 expands the model's capabilities, changing that number is the entire migration — the greying-out, threshold and messaging all follow from it.

**Verify:** summarize several real articles including one long enough to trip the threshold. Confirm the button greys with a readable explanation rather than failing. Confirm graceful behaviour on a device with Apple Intelligence disabled.

---

### Chunk 10 — UI tests and polish

- XCUITest: navigation across all three panes, iPhone stack vs iPad split, the iPad background/foreground/rotate case that motivated the project, sticky-read behaviour, settings round-trip.
- Performance pass against a realistic cache — scrolling and pane switches must stay smooth.
- Accessibility: Dynamic Type, VoiceOver labels on all bar buttons.
- Light/dark verification across every screen.

**Verify:** full suite green on iPhone, iPad and Mac.

---

## Test account

A dedicated FreshRSS user exists for development. Credentials and layout are in **`docs/DEV_INSTANCE.md`**, which is gitignored and untracked — verified via `git check-ignore`. Eric will disable the account and rotate the credentials once the project is done.

This is deliberately not his main account: Chunk 3 and Chunk 5 call `mark-all-as-read` for real, and those must never touch his actual read state. **All development and testing points at this account.** The real instance is only ever used for read-only visual checks.

The account covers, per that file:

- Three categories whose names carry a space, a comma and an ampersand — these are the URL-encoding fixtures for `user/-/label/<name>` in Chunk 1
- A category with no feeds in it, exercising empty-category rendering in Pane 1
- Partial-text feeds (Ars Technica, Bleeping Computer) and a full-text feed (Krebs on Security), which is what Chunk 8 needs to prove extraction actually recovers content

One known gap:

- **No favicon-less feed.** All three feeds have icons, so Pane 1's icon fallback isn't covered by live data. Cover it with a synthetic fixture in Chunk 4 — Eric checked and hasn't got a feed without one.

Category name spelling was a typo in the notes only; the FreshRSS side is correct. Fixtures still get generated from `tag/list` rather than transcribed, so the authoritative strings come from the API either way.

Despite the file being gitignored, tests never hardcode credentials. The live integration suite reads `PONDSCROLL_TEST_URL`, `PONDSCROLL_TEST_USER` and `PONDSCROLL_TEST_PASSWORD` from the environment and skips cleanly when they're unset, so a fresh clone stays green and no secret can leak through a committed test file.

## Verification throughout

- Build via `BuildProject`; tests via `RunSomeTests` / `RunAllTests`.
- From Chunk 4 on, every chunk is exercised manually against the test account on at least two platforms. Final checks before a chunk is called done can use the real account where read state isn't mutated.
- The iPad regression that motivated the project — background, foreground, rotate with an article open — gets checked at Chunk 4, Chunk 6 and Chunk 10.

## Working notes

- Docs and screenshots stay in `docs/`, outside `Pondscroll/`, so synchronized groups can't sweep them into the app bundle.
- One commit per chunk, so a bad chunk can be dropped without unpicking others.
- `docs/notes/progress.md` is the cross-session handoff. Read it first, append to it last.
