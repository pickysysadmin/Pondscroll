# Pondscroll — Implementation Plan

## Context

Eric has used Reeder Classic as his daily RSS reader for over a decade. Since iOS 26 it has a layout bug on iPad — switching out of and back into the app with an article open squishes content to the left as if on an iPhone. The developer hasn't responded to multiple reports and has moved to Reeder 2, a subscription product with a feature set Eric doesn't want.

Pondscroll replaces it: a personal, single-account FreshRSS client that keeps Reeder Classic's minimalism and cuts the feature set further to just what Eric uses. One SwiftUI codebase across iPhone, iPad and Mac. Not intended for the App Store, though that may change.

Requirements come from `docs/notes/01-startingPlace.md` and the annotated screenshots in `docs/screenshots/`. Sync behaviour is additionally constrained by `docs/references/01-SyncBestPractices.md`, which collects the FreshRSS maintainer's and BazQux's guidance on how a GReader client should synchronise.

**For sync, `docs/references/02-PondscrollSyncBehaviour.md` is now the authoritative reference** and the one to read first — every request the app makes and why, the rules that cause silent data loss if broken, the FreshRSS behaviour measured where that guidance is wrong or silent, and the two places Pondscroll deliberately diverges from it. This plan still records *when and why* each decision was taken; that file records what the sync does today.

### Decisions settled during planning

| Area | Decision |
|---|---|
| Full text | Bundle Mozilla Readability and run it on-device first; self-hosted FiveFilters / Mercury stay as optional configured fallbacks. Readability updates manually from Settings, never automatically on launch. **readability-js was removed after Chunk 10** (issue #2) — the containerized server strips the formatting out of everything it returns, and on-device Readability is the same library run against the real page |
| Transport | `https://` only, everywhere. No `http://` support, no ATS exception |
| Persistence | SwiftData, with all data access behind a repository protocol so the store can be swapped without touching views |
| Testing | Broad — Swift Testing for API/sync/extraction, XCUITest for navigation and layout |
| Platforms | Adaptive from day one via `NavigationSplitView`; visionOS dropped |
| Mark read | On open; toggle via Pane 3 bottom-bar dot **and** left-to-right swipe in Pane 2. A read article stays visible and selected in Pane 2 until a different article or category is chosen |
| iCloud | Settings only, `NSUbiquitousKeyValueStore`. Credentials in Keychain. FreshRSS remains source of truth for read state. **Built in Chunk 7 and inert until the project is on a paid team** — automatic signing refuses the iCloud capability on a personal team, so the entitlement isn't set and the toggle reports itself unavailable. Decision unchanged; only its provisioning is blocked |
| Search | Local cache only, scoped to current selection, live-filtering titles and bodies |
| Read backfill | **Bounded by the retention policy, and by nothing else.** Chunk 5 settled *no backfill, ever*, on the grounds that retention capped at 30 days so any backfill was deleted by the next prune. Issue 12 adds an **Always** option and removes that premise, so the decision is overturned — see [Issue 12](#issue-12--keep-read-items). The policy is the backfill depth; there is deliberately no second setting. `ot` returns for this one call and stays out of the unread pull |
| Sync strategy | Id-diff, never `ot`. The server's unread id list is the authoritative unread set; bodies are fetched only for ids the local store is missing. See [Sync strategy](#sync-strategy) for why |
| Sync timestamps | `crawlTimeMsec` for every sync bound. **Retention is the exception from Issue 12 on**: it measures `readAt`, because "keep read items for a week" is a week from the read, not from the crawl. `crawlTimeMsec` is the fallback `readAt` for an item that arrives already read — the API carries no read timestamp — which is what keeps backfill and prune on one clock. `published` stays display-only |

### Naming

Reeder's Pane 1 (accounts) is dropped. Pondscroll panes are numbered per Eric's notes:

- **Pane 1** — feeds sidebar, grouped by FreshRSS category, collapsible, with unread counts
- **Pane 2** — article list for the selected feed or category, date-grouped
- **Pane 3** — article reader, full screen

## Architecture

Single multiplatform target. Swift 6 language mode, strict concurrency.

```
Pondscroll/
├── App/                  PondscrollApp, RootView, AppEnvironment, UITestFixture
├── Design/               Typography, Spacing, Palette, GlassStyles
├── Networking/           GReaderClient, Endpoints, DTOs, AuthStore, FaviconLoader
├── Persistence/          Models (SwiftData), Stores (protocols), SwiftDataStore
├── Sync/                 SyncEngine, PendingOperationQueue, CachePruner
├── Extraction/           ArticleExtracting, LocalReadability, RemoteExtractionService,
│                         FullTextExtractor, ReadabilityLibrary
├── Intelligence/         ArticleSummarizing, ArticleSummarizer, SummaryBudget,
│                         ArticlePlainText
├── Features/
│   ├── Feeds/            Pane 1
│   ├── Articles/         Pane 2
│   ├── Reader/           Pane 3
│   └── Settings/
└── Resources/            Readability.js, default-article.css
```

**`AppEnvironment` is where everything is constructed**, as built in Chunk 4: one
`ModelContainer`, one `SwiftDataStore` over it, and `SyncEngine`, `PendingOperationQueue`,
`CachePruner` and `FaviconLoader` all hanging off that store. It also owns the two view models
that outlive a single view: `SidebarModel` (Chunk 4) and `ArticleListModel` (Chunk 5), the latter
holding Pane 2's query and its sticky article. It's an `@Observable` passed down with
`.environment(_:)`. Later chunks reach for what's already there rather than building a second one. The container is deliberately **not** installed via `.modelContainer(_:)` — nothing
reads a `ModelContext` from the SwiftUI environment, and putting it there would only offer a way
around the seam.

Anything placed inside `Pondscroll/` is auto-added to the app target — the project uses Xcode 16 file-system synchronized groups (`objectVersion = 77`). Keep docs and fixtures out of it; test fixtures belong in the test target's own folder.

### Data model (SwiftData)

- **`FeedCategory`** — `id` (`user/-/label/Technology`), `name`, `isCollapsed`, `sortIndex`
- **`Feed`** — `id` (`feed/123`), `title`, `siteURL`, `feedURL`, `iconURL`, `iconData`, `categoryID`, `sortIndex`. Both icon fields: the API only ever hands over a URL, so `iconData` stays nil until Chunk 4 downloads it
- **`Article`** — `id` (GReader long form), `feedID`, `title`, `author`, `url`, `publishedAt`, `crawledAt`, `contentHTML`, `extractedHTML`, `aiSummary`, `isRead`, `readAt`
- **`PendingOperation`** — `id`, `kind` (`markRead` / `markUnread` / `markAllRead`), `targetID`, `streamID`, `beforeTimestamp`, `createdAt`

Unread counts are derived from `Article`, not stored on `Feed`. The server's `unread-count` response is never used to gate a pull — see Chunk 3.

**`publishedAt` and `crawledAt` are not interchangeable.** `publishedAt` comes from the feed's own `published` field and is display-only: it drives Pane 2's date grouping and the Pane 3 header, nothing else. `crawledAt` comes from `crawlTimeMsec` — when the server discovered the article — and is the only monotonic timestamp in the API. Every sync bound and every `mark-all-as-read` cutoff uses `crawledAt`. Feeds routinely declare `published` dates months in the past or the future; using it for retention would prune a backfilling feed on first sync and never prune one that dates its posts ahead.

**Retention is not on that list from [Issue 12](#issue-12--keep-read-items) on.** It measures `readAt`, a third timestamp on `Article` written locally on every read transition. The objection above is that the *feed* controls `published`; `readAt` is generated here, is monotonic, and no feed can reach it. `crawledAt` remains the fallback `readAt` for an article that arrives from the server already read, since the API carries no read timestamp of its own.

### Repository seam

As built in Chunk 2:

```swift
protocol ArticleStore: Sendable {
    func articles(matching query: ArticleQuery) async throws -> [ArticleSnapshot]
    func article(id: String) async throws -> ArticleSnapshot?
    func upsert(_ items: [PreparedItem]) async throws  // + an [ItemDTO] convenience in an extension
    func setRead(_ id: String, _ isRead: Bool) async throws
    func setRead(_ ids: [String], _ isRead: Bool) async throws
    func setExtractedHTML(_ html: String?, id: String) async throws   // Chunk 8
    func setAISummary(_ summary: String?, id: String) async throws    // Chunk 9
    func existingIDs(among ids: [String]) async throws -> Set<String>
    func unreadIDs(inScope scope: ArticleQuery.Scope) async throws -> Set<String>
    func newestCrawledAt(inScope scope: ArticleQuery.Scope) async throws -> Date?
    func unreadCounts() async throws -> UnreadCounts
    func prune(readBefore date: Date) async throws
}

// `unreadIDs()` — the whole cache — is a protocol extension over `.all`.

protocol PendingOperationStore: Sendable {
    func pendingOperations() async throws -> [PendingOperationSnapshot]
    func enqueue(_ operation: PendingOperationSnapshot) async throws
    func removeOperations(_ ids: [UUID]) async throws
}

protocol FeedStore: Sendable {
    func categories() async throws -> [CategorySnapshot]
    func feeds() async throws -> [FeedSnapshot]
    func feeds(inCategory categoryID: String) async throws -> [FeedSnapshot]
    func replaceCategories(from tags: [TagDTO]) async throws
    func replaceFeeds(from subscriptions: [SubscriptionDTO]) async throws
    func setCollapsed(_ isCollapsed: Bool, categoryID: String) async throws
    func setIconData(_ data: Data?, feedID: String) async throws
}
```

**The store deals in snapshots, not `@Model` instances.** SwiftData models are reference types bound to the context that vended them and are not `Sendable`, so returning one across the store's actor boundary doesn't compile under Swift 6. `ArticleSnapshot`, `FeedSnapshot` and `CategorySnapshot` are value copies. `SwiftDataStore` is a plain actor implementing all three protocols — one actor, because feeds, categories, articles and the operation queue share a container and queries like `unreadCounts()` join across them.

**The store is a plain actor, not a `@ModelActor` (#94).** It owns a `ModelContext` it builds in `init` and runs on the default actor executor. `@ModelActor`'s `DefaultSerialModelExecutor` runs every job on the main thread on iOS 27.0 and macOS 27.0, wherever the actor is built and whether or not default `MainActor` isolation is on. Before the fix, every store call blocked the UI for its full duration. Don't reintroduce the macro, or any `ModelContext` executor, without re-running `StoreThreadingTests`, which checks the thread and the main-actor stall.

**Bodies are sanitized before the store, not in it (#92).** `upsert` takes `PreparedItem`s, whose only initializer runs `ItemDTO.contentHTML` (pruner, then sanitizer, then re-cap), and `DTOMapping` copies that string rather than reading the DTO's property. `SyncEngine.fetchMissingBodies` builds them with `PreparedItem.prepare`, a `@concurrent` task group capped at one task per core, so the work is off the main actor whatever #94 turns out to be. Any new ingest path has to go through `PreparedItem` too. That's the point: the sanitizer is a security boundary (#55, #70), and the store can't take a body that skipped it.

**Device baseline (#95).** On an iPhone 13 Pro (iOS 27, 120 Hz) every store call is off the main thread and none blocks the main thread longer than a frame. Mark All Read on 490 real unread articles empties the list in under 0.25 s, so it stays a store-first write: **don't add an optimistic list clear** unless a new measurement shows it's needed. When reading a device trace driven by XCUITest, set aside the main-thread time under `XCTElementSnapshotRequest`/`XCTAccessibilityFramework`. That's the runner's accessibility snapshots running inside the app, and it accounted for most of the long main-thread stretches in #95's traces. The numbers and method are in #95's entry in `progress.md`.

Views depend on the protocol, never on `ModelContext` directly. `@Query` is used only where a view genuinely needs live SwiftData observation, and those call sites are listed in the chunk that introduces them so they're easy to find if the store is ever swapped.

## Chunks

Each chunk is a self-contained unit sized to fit inside a single Pro usage window, ends in a green build plus passing tests, and gets its own commit.

Chunks 1–3 have no UI at all. That's deliberate — the sync layer is where silent data loss hides, and it's far cheaper to get right against fixtures than through the UI.

### Closing a chunk

Two documents, two jobs. Keeping them straight is what makes a cold session cheap:

- **`docs/notes/progress.md` is the record.** What landed, what's stubbed, what surprised us. Append-only, newest last.
- **This plan is the forward-looking spec.** It has to describe the work still to come accurately, whatever it said before the code existed.

So a chunk ends with three things, not one:

1. **Append the status entry to `progress.md`** — what landed, what's stubbed, what the next chunk needs to know.
2. **Fold anything that changes future work back into this plan.** A finding that lives only in `progress.md` will be missed, because a fresh session reads the plan to decide *what to build* and reads `progress.md` to learn *what happened*. Signatures that came out different, ordering that turned out load-bearing, a field or method that doesn't exist yet, a constraint the language imposed: edit the affected chunk's section, and the Architecture sections above if the shape changed. Do this even when it means contradicting text written before the code existed — especially then.
3. **Commit**, one commit per chunk.

### When a finding reaches backwards

- **A finding that invalidates shipped code is a bug, not a note.** Fix it in the chunk that found it and say so in `progress.md`. Don't defer it to "the chunk that owns that file" — nothing owns a file after it lands, and a known-wrong line left in place is indistinguishable from one nobody has checked.
- **A finding that only makes a past chunk's section here historically inaccurate is left alone.** That section described the intent at the time; `progress.md` records what actually happened. Rewriting it destroys the record without helping anyone build anything.
- **A finding that overturns a settled decision** updates the decision table at the top of this file *and* gets called out in `progress.md`. That table is what stops a decision being relitigated three chunks later, so it can't be allowed to go stale.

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

- The four `@Model` types above, with indexes on `Article.feedID`, `Article.isRead`, `Article.publishedAt` and `Article.crawledAt`.
- `ArticleStore` / `FeedStore` protocols plus their SwiftData implementations.
- `ArticleQuery` value type expressing the filters Pane 2 needs: scope (all / category / feed), read filter (unread / all), search text, sort.
- Mapping from Chunk 1's DTOs into models — the only place that conversion lives.
- **Amend `ItemDTO` first.** It decodes `published` but neither `crawlTimeMsec` nor `timestampUsec`, so `Article.crawledAt` has nothing to map from. Add `crawlTimeMsec` — milliseconds, arrives as a string. `PondscrollTests/Fixtures/contents.json` already carries both fields, so no fixture needs re-recording.
- `prune(readBefore:)` compares against `crawledAt`, never `publishedAt`.
- **`FeedCategory` is built from tags whose `type` is `"folder"`**, or equivalently from the categories attached to subscriptions — not from every id shaped `user/-/label/…`. FreshRSS returns user tags in `tag/list` under exactly that shape, and `TagDTO.isCategory` keys off the shape alone, so a plain id-shape filter puts user tags in the sidebar as if they were categories.

**Tests:** in-memory `ModelContainer`. Upsert idempotency (same article twice doesn't duplicate or clobber local read state), query filtering for each scope/filter combination, pruning by date boundary including the `0 days` edge, pruning driven by `crawledAt` when `publishedAt` sits far on the other side of the boundary, and a `tag/list` payload mixing folders and user tags producing categories for the folders only.

**Verify:** tests green. No UI yet.

---

### Chunk 3 — Sync engine

Informed by `docs/references/01-SyncBestPractices.md` — Alkarex's recommended FreshRSS call sequence and BazQux's "The Right Way to Sync". Read that file before starting; the two sources disagree on one central point and the resolution is below.

#### Sync strategy

**Id-diff, never `ot`.** Each sync pulls the full list of unread item ids and treats it as the authoritative unread set. Bodies are fetched only for ids the local store doesn't already have.

Alkarex recommends the cheaper-looking alternative: `stream/contents/user/-/state/com.google/reading-list` with `ot` set to the last sync time, so only new content comes back. BazQux argues that approach is broken, and the argument holds here:

- Subscribing to a new feed brings in articles older than `ot`, which an `ot`-bounded pull never sees.
- An article marked unread on the server — at any age — is likewise invisible.
- Server-side retention and filters can move an article back into the unread set long after its crawl time.

Alkarex's efficiency objection is aimed at `stream/contents`, which Pondscroll never calls. The only content request here is `stream/items/contents` for ids already known to be missing locally, which is strictly cheaper than any `ot`-bounded stream fetch. So the id-diff costs one extra ids request and wins on correctness.

**This is settled. Do not "optimize" it into an `ot` pull later.**

Starred state is dropped from the product, so requests 5–7 of Alkarex's seven-request sequence don't exist here. Four requests remain. `ItemDTO.isStarred` exists in Chunk 1 and deliberately has no consumer.

#### Ordering

`SyncEngine.sync()` ordering matters for conflict resolution: **push pending operations first, then pull.** FreshRSS is the source of truth, so the pull overwrites local state — pushing first is what keeps local changes from being silently discarded.

Pull, in order:

1. `tag/list` → `FeedStore.replaceCategories(from:)`. Categories before feeds, so the feed pass resolves `categoryID` against folders that already exist.
2. `subscription/list` → `FeedStore.replaceFeeds(from:)`.
3. `stream/items/ids` for `reading-list` with `xt=user/-/state/com.google/read` → the unread id set, paginated.
4. `stream/items/contents` for the ids that set contains and `ArticleStore.existingIDs(among:)` doesn't return.

Both feed-tree calls are **replace, not merge** — the server owns the tree, so a folder or subscription deleted there disappears locally, and an unsubscribed feed takes its articles with it. That makes the ordering load-bearing: run them the other way round and every feed briefly points at a `categoryID` that no longer exists.

**The replace is keyed on feed id, and a feed id is only meaningful within one instance.** `feed/2` is a row in *that* FreshRSS user's database, and every instance numbers its feeds from 1. So the tree reconciles perfectly against the server it was built from and cannot reconcile at all against a different one: pointing an existing install at a new instance leaves the colliding ids **matched rather than deleted**, and `Feed.apply(_:sortIndex:)` overwrites the title, URL and icon while the old articles keep that `feedID` and go on rendering under the new feed's name. Read ones leave at the retention boundary; unread ones never do. Only ids the new server doesn't use at all get the cascade delete.

This is not worth code — an account switch is a once-ever action, and a store that tried to detect it would be guessing. **Changing instances means starting from an empty cache**, which is the procedure in [Working notes](#working-notes). Found after Chunk 10, while checking what a first real-account launch would do to the dev cache; nothing shipped is wrong, but "switch the account in Settings" was the wrong advice.

`unread-count` is **not** part of the sync path. A full ids pull already yields exact per-feed counts, and using the endpoint as a skip-the-pull pre-check is unsafe: one article read and one arriving leaves the total unchanged. If it's kept at all it is for diagnostics and must never gate the pull.

#### Reconciling read state

The diff runs in both directions, and Chunk 2 provides a method for each half. The additive half — `existingIDs(among:)`, fetch bodies for what it doesn't return — is the obvious one. The other half is `unreadIDs()`, and it's what actually propagates read state:

**A local unread article absent from the server's unread id set is read.** Flip it with `setRead(_:_:)`. Without this, marking an article read on another device never reaches Pondscroll, and Pane 1's unread counts drift upward forever with no way to recover short of a cache wipe.

**And the mirror of it: a cached article the server *does* list as unread but which is read locally goes back to unread.** "Authoritative unread set" means both directions or neither. Without this half, an article marked unread on another device never returns — it's already cached, so no body fetch touches it, and `upsert` wouldn't change its read state if one did. This is exactly the case BazQux cites as the reason `ot` can't work, so dropping it would give back the correctness the id-diff was chosen for.

**`upsert` will not do either of these for you.** It deliberately leaves read state alone on an article already cached, because a content fetch can carry a server view of read state that predates a local tap not yet pushed. Read state moves through `setRead` only, and the sync engine has to call it explicitly. Both methods take either id form and canonicalize, so nothing here needs to think about decimal versus long.

One exclusion: articles carrying a queued `PendingOperation` are left out of **both** halves for that sync. Push runs first, so a successfully-pushed change is already reflected in the ids the server returns; an op still in the queue means its push *failed*, and letting the pull act on it would silently revert the user's change.

#### Bounding the pull

`allItemIDs` returns an `ItemIDList` — the ids plus an `isTruncated` flag — rather than a bare `[String]`, because a caller cannot tell a complete list from a capped one and the difference decides what reconciliation is allowed to do.

- A `maxUnreadIDs` constant, defaulting to 25 000 per BazQux's recommendation. Paging stops there, and `n` is capped to the remaining headroom so the last page can't be fetched and thrown away.
- Send `r=n` explicitly on the ids request. Default ranking is unspecified across GReader servers, and newest-first is what makes a truncated pull safe — a truncated *oldest*-first pull would drop exactly the articles the user wants.
- Truncation is surfaced, not swallowed.
- **A truncated pull suppresses the read-by-absence half of reconciliation.** The ids past the ceiling are the oldest unread ones, and treating their absence as "read on the server" would mark read everything the user hasn't got to yet — the single worst thing this app can do. The presence half still runs; it only acts on ids the server explicitly listed. The next sync, against a smaller unread set, picks up what was skipped.

#### Queue, pruning, offline

- `PendingOperationQueue`: mutations write locally and enqueue immediately so the UI never waits on the network. Queue drains on next sync, survives relaunch, and drops operations the server has since confirmed.
- **The `PendingOperation` model exists but has no store protocol.** Chunk 2 built the `@Model` and its snapshot; the enqueue / list / delete methods are Chunk 3's to add to the persistence seam. `kind` is stored as a raw string, so `PendingOperation.snapshot` is optional — an unrecognised value read back from disk yields `nil` and gets skipped rather than crashing the drain.
- **`mark-all-as-read` takes a real cutoff, never `.now`.** `PendingOperation.beforeTimestamp` is the maximum `crawledAt` among the articles actually visible in the scope when the user tapped, from `ArticleStore.newestCrawledAt(inScope:)`. `GReaderClient.markAllAsRead` no longer has a default for `olderThan:` at all — `.now` marks read anything the server ingested between the tap and the request landing, and the surest way not to use a dangerous default is not to have one.
- **The mutation is scope-wide, so the local write must be too.** `PendingOperationQueue.markAllRead(in:)` takes an `ArticleQuery.Scope`, not an `ArticleQuery`: the server call cannot honour a search filter or a row limit, so neither may the local half, or the two would disagree about which articles were marked.
- `CachePruner`: calls `ArticleStore.prune(readBefore:)`, which deletes read articles whose `crawledAt` is older than the retention setting (0–30 days, default 30) and never touches unread ones at any age. The boundary is exclusive: an article crawled exactly on it survives. **`crawledAt` here is the bug [Issue 12](#issue-12--keep-read-items) fixes** — it measures `readAt` from there on. The exclusive boundary and the never-prune-unread rule are unchanged.
- Offline: mutations queue silently, sync surfaces a non-blocking error state.

#### Edit token expiry — settled

Established against `rss.fizi.ca` rather than assumed. BazQux's 30-minute expiring token with an `x-reader-google-bad-token` header describes Google Reader and BazQux, **not FreshRSS**:

- FreshRSS's edit token is derived from the account, not from a session. It is byte-identical on re-fetch and after a fresh `ClientLogin`, and does not expire on a timer.
- A wrong token returns **401** with `google-bad-token: true` — that header name, not the `x-reader-` one BazQux documents.
- That header is not an edit-token signal at all: FreshRSS attaches it to every 401, including a plain `GET` with no `Authorization` header. It carries no information beyond the status.
- FreshRSS does not enforce the token: `edit-tag` with `T` missing or empty returns 200 and applies the mutation. Pondscroll keeps sending it anyway, because other GReader servers do enforce it.

So Chunk 1's 401 path already covers FreshRSS. The trigger is widened only defensively: a 400 or 403 carrying either bad-token header also refreshes and retries once, for a server that follows the Google Reader convention. A plain 403 without the header stays a plain failure.

#### Tests

Against a mock conforming to `GReaderAPI`, the protocol `GReaderClient` already adopts.

- Push-before-pull ordering.
- A conflict where local and server disagree — server wins.
- **Read-by-absence:** a local unread article missing from the server's unread ids becomes read.
- **The pending-op exclusion:** a failed push leaves its article untouched by the same sync's pull, rather than reverted.
- Queue survival across a simulated relaunch.
- Pruning leaves unread articles untouched, and prunes on `crawledAt` when `publishedAt` would give the opposite answer.
- A partial-failure pull leaves the store consistent.
- The ids pull stops at `maxUnreadIDs` and reports truncation.
- `mark-all-as-read` sends the scope's newest `crawledAt`, not the current time.

**Verify:** tests green. A temporary debug command that runs a real sync against `rss.fizi.ca` and prints resulting counts. **These runs mutate read state — dev account only.**

#### Open decision, deferred to Chunk 5 — since answered

Pulling unread ids only means the "All" filter in Pane 2 shows read articles solely as long as they're still cached from when they were unread. Nothing read before install appears, and nothing read then pruned comes back. Alkarex suggests backfilling read articles when the all-view is refreshed, bounded by `n` and an `ot` of the last read-including sync — the one place `ot` is defensible, since a read backfill is a convenience rather than a correctness guarantee.

Chunk 3 accepted the cache-only behaviour provisionally. **Chunk 5 made it permanent: no backfill, ever.** The reasoning is in that chunk's section and in the decision table. `ot` therefore has no defensible use left anywhere in Pondscroll.

---

### Chunk 4 — Shell and Pane 1

First visible app.

- **Install the `ModelContainer`.** Nothing does yet — Chunk 2 left `PondscrollSchema.container(inMemory:)` as the one place the model list lives, and `PondscrollApp` has to build a real one and hand a `SwiftDataStore` down. This is also where `RootView`'s placeholder goes, which breaks `PondscrollUITests/LaunchTests.swift` — see the Chunk 0 notes.
- `NavigationSplitView` with sidebar (Pane 1) + detail (Pane 2); Pane 3 pushes onto the detail column. On iPhone this collapses to a stack automatically — one code path, per the single-codebase principle.
- iPad/Mac column widths roughly 30/70, with the sidebar user-resizable where the platform offers it.
- Pane 1 contents, top to bottom: settings icon top-left; server host; last sync time; total unread; `Feeds` header; then categories.
- Categories collapsible, showing category unread count; feeds nested beneath with favicon left of the name and their own unread count.
- Sidebar data comes from `FeedStore.categories()` and `feeds(inCategory:)`; every count on the screen — per feed, per category, total — comes from the single `ArticleStore.unreadCounts()` call, never from the server's `unread-count`. Disclosure state round-trips through `setCollapsed(_:categoryID:)`, which survives a category refresh.
- **Favicons are Chunk 4's job to download.** `Feed.iconURL` arrives from `subscription/list`; `Feed.iconData` is nil until something fetches it and calls `setIconData(_:feedID:)`. Cache it — the store already drops the cached bytes by itself whenever the icon URL changes, so a refetch only happens when the icon actually moves. The fallback for a feed with no icon at all still needs a synthetic fixture; the dev instance has no favicon-less feed.
- Pull-to-refresh triggers `SyncEngine.sync()`. **Nothing constructs the sync objects yet** — Chunk 3 built `SyncEngine`, `PendingOperationQueue` and `CachePruner` but wired none of them into the app, for the same reason the `ModelContainer` isn't installed. All four go together, hanging off the one `SwiftDataStore`, which conforms to all three store protocols. `CachePruner` takes a retention in days; pass the default 30 until Chunk 7's slider exists.
- `sync()` returns a `SyncReport`. The last-sync time, the total unread and the non-blocking error state all read off it: `pushFailure` non-nil means the server refused a queued change and it is still queued, and `isTruncated` means the unread list was capped at 25 000. A thrown error means the pull failed outright.
- Liquid Glass materials for chrome, per Apple's iOS 26 guidance. No decorative animation — navigation stays instant.
- **List the `@Query` call sites here** if any are introduced, per the repository-seam rule. The sidebar can be driven entirely through the store protocols, so the expectation is none. **As built: none.** `SidebarModel` has no SwiftData import; the cost is that reloads are explicit rather than observed.

**Verify:** run on iPhone and iPad simulators plus Mac. Confirm the iPad rotation and app-switch case that broke Reeder Classic: open an article, background the app, return, rotate — layout must hold.

---

### Chunk 5 — Pane 2 article list

Chunk 4 left `ArticleListPlaceholderView` standing in for Panes 2 and 3 — a flat list of titles
and a plain-text reader, so the iPad rotation case had something to open. **Replace it, don't
extend it.** It has no date grouping, no bottom bar, no swipe and no read-state change of any
kind, which is why Chunk 4 never had to touch `PendingOperationQueue`.

- Header: category or feed name, unread count beneath.
- Date group headers in small text: `TODAY`, `YESTERDAY`, then `MONDAY, JULY 13, 2026`.
- Rows: favicon, feed name in caps, publish time right-aligned, title. No image previews, no text preview — matching the reference screenshots.
- Bottom bar, three positions (Reeder's star filter is dropped): mark-all-as-read on the left with a confirmation, unread/all filter toggle centred, search on the right.
- Left-to-right swipe on a row toggles read/unread. **Every read-state change goes through `PendingOperationQueue`, never through `ArticleStore.setRead` directly** — the store call writes locally without queueing a push, so the change would be reverted by the next sync's read-by-absence pass.
- Mark-all-as-read calls `PendingOperationQueue.markAllRead(in:)` with the current scope. It resolves its own cutoff and returns nil when the scope has nothing unread, which is also the right moment to skip the confirmation. It ignores the search field by design — see the Chunk 3 note.
- **Sticky read behaviour:** when an article is opened and marked read, it stays visible and selected in Pane 2 on return even under the Unread filter, giving a last chance to mark it unread. It disappears once a different article or category is selected. Implement as a `stickyArticleID` on the list view model, layered over the query result — not as a mutation of the stored read state.
- Search filters the local cache live over title and body within the current scope. `ArticleQuery` already expresses all of this — scope, read filter, search text, sort, limit — so the view model builds one value and re-runs the fetch. Matching is case- and diacritic-insensitive, and happens in memory after the scoped fetch rather than in the predicate; the `limit` is applied after search for the same reason.
- **The read-backfill question Chunk 3 deferred is answered: no backfill.** The `all` filter shows read articles only while they remain cached from when they were unread. The deciding argument is retention, not effort: `CachePruner` deletes read articles older than the retention setting (0–30 days), so a backfill reaching deeper than retention is deleted by the very next prune, and a backfill shallower than retention fills a window that ordinary use fills anyway. After 30 days of running Pondscroll the `all` view is already complete; the only permanent gap is "articles read before install", which shrinks to nothing on its own. **Do not reintroduce this as an optimization**, and note that it leaves `ot` with no defensible use anywhere in the app.

> **Superseded by [Issue 12](#issue-12--keep-read-items).** The argument above is sound *given a 30-day cap*, which is exactly what the **Always** option removes. Backfill is back, bounded by the retention policy, and `ot` with it — on the read pull only. The unread pull is unchanged and still uses no `ot`. The paragraph above stands as the record of why it was right at the time.
- **`@Query` call sites introduced: none.** `ArticleListModel` goes entirely through `ArticleStore` and `PendingOperationQueue` and has no SwiftData import, same as `SidebarModel`. Reloads are explicit: scope change, filter change, keystroke, sync, read-state change, and foregrounding.

**Verify:** run against real data. Check group boundaries around midnight, the sticky-read flow end to end, and that mark-all-as-read applies only to the current scope.

**As built**, for the chunks that follow:

- **`RootView` owns the detail column's `NavigationStack` path** (`@State private var path: [String]`), and passes the binding to `ArticleListView`. Selecting a different feed or category pops it. Pane 2 doesn't drive it — it *watches* it, because a push is how the list learns which article became sticky.
- **Sticky read is already wired and keyed on the reader opening**, not on read state. `ArticleListModel.open(_:)` runs on every push, so the row will stay put the moment Chunk 6 starts marking read on open. Chunk 6 needs to add no list-side behaviour at all.
- **The bottom bar is a `.safeAreaInset(edge: .bottom)`, not a toolbar.** `ToolbarItemPlacement.bottomBar` differs across platforms; a floating glass capsule in a safe-area inset is one code path for all three. Pane 3's bottom bar should follow the same shape.

---

### Chunk 6 — Pane 3 reader

Chunk 5 left `ArticleReaderPlaceholderView` standing — a plain-text reader with no bottom bar and
no read-state change. Replace it.

- Full screen. Back to Pane 1/2 via left-edge swipe and an X button. Both pop `RootView`'s `path`, which Chunk 5 introduced; there is no separate dismissal mechanism to build.
- Header: publish date and time, title, author, source.
- Body in a `WKWebView` wrapped for both UIKit and AppKit, with injected CSS for font family, size and theme. `WKWebView` rather than `AttributedString` because feed HTML carries images and embeds that need a real renderer.
- Bottom bar: read/unread dot, full-text button (stubbed this chunk), next article, share sheet. Star and Bionic Reading are both dropped per the notes.
- Typography controls: font size, system font family, reset to defaults. Persisted through the settings layer.
- **Marks read on open — through `PendingOperationQueue`, never `ArticleStore.setRead`.** Pane 2 already handles the consequence: opening an article makes it Pane 2's sticky row, so it stays visible and highlighted on return under the Unread filter with no list-side change. The reader is pushed by Pane 2's `NavigationLink(value:)`, and Pane 2 reloads on every path change, so the row's read state updates on return by itself.

**Verify:** read several real articles on all three platforms. Confirm font changes apply live and survive relaunch.

**As built**, for the chunks that follow:

- **The typography settings were brought forward from Chunk 7**, as `Features/Settings/ReaderSettings.swift`: a `SettingsStoring` protocol, a `UserDefaults` conformance, and an `@Observable ReaderSettings` owning font size and family. Chunk 7 keeps the type and grows into it — see its section below.
- **The body web view reloads on a `documentID`, never on the HTML string.** The HTML carries the current typography inline, so it changes whenever the font does; reloading for that drops the scroll position and re-requests every image. A typography or theme change goes through `ReaderDocument.styleScript` and rewrites CSS custom properties in place. **Chunk 8's original/extracted toggle is a second `documentID` value for the same article** — that is how it gets its reload.
- **`ReaderDocument.html` and `ReaderDocument.styleScript` must set the same custom properties**, and a test pins that they do. Drift means a font change silently stops applying to whichever property the script forgot, in already-loaded articles only.
- **The navigation delegate uses the `async` `decidePolicyFor` form.** WebKit annotates the completion-handler block `WK_SWIFT_UI_ACTOR`; a signature that doesn't match it exactly compiles and is then never called.
- **`navigationBarBackButtonHidden(true)` disables the left-edge swipe**, because UIKit ties `interactivePopGestureRecognizer` to the back button's presence. The plan asks for both, so `Features/Articles/InteractivePopGesture.swift` re-enables the recognizer with a delegate that allows it only when the stack has something to pop. Verified by A/B on the simulator.
- **The header is native SwiftUI above the web view**, not injected into the document, so its text is a real accessibility element on every platform. It doesn't scroll away with the body.
- **`@Query` call sites introduced: none.** One article by id is `ArticleStore.article(id:)`, and read state moves through `PendingOperationQueue`.

---

### Chunk 7 — Settings

- Presented from the Pane 1 top-left icon. **On macOS, make it a `Settings` scene on ⌘, instead.** Chunk 4's sheet works but the gear lands in the unified window toolbar beside the Pane 2 title rather than over the sidebar, because `ToolbarItem(placement: .navigation)` resolves there; a `Settings` scene is the idiomatic answer and sidesteps the placement entirely.
- **The account section already exists.** Chunk 4 built `Features/Settings/AccountView.swift` and `ServerAddress.swift`, because the Keychain is empty on a fresh install and the app was otherwise unrunnable. Keep them and build the rest of this screen around them; `AccountView` already prefills the current server and username, validates by real login, and is non-dismissible while no account exists.
- Account: FreshRSS URL, username, API password. `https://` required — non-`https` input is rejected inline with a clear message, not a warning-and-proceed. A bare host gains `https://`; an explicit `http://` is rejected rather than upgraded, so the transport rule never surprises anyone. Validate by attempting a real login before saving.
- **The settings layer already exists in part.** Chunk 6 built `Features/Settings/ReaderSettings.swift` because the reader had to persist its font before this screen existed — the same call Chunk 4 made with `AccountView`. It holds font size and family, exposes `reset()`, and reads and writes through a `SettingsStoring` protocol with a `UserDefaultsSettingsStore` conformance. **Keep the type**: add this chunk's remaining keys to it (retention days, per-service URLs, the AI system prompt), and put the iCloud toggle behind a second `SettingsStoring` conformance over `NSUbiquitousKeyValueStore` rather than changing any call site. Note that the protocol's `double`/`string` accessors return nil for a key that was never written — the distinction `UserDefaults.double(forKey:)` loses, and one the key-value store needs too.
- Appearance: theme (automatic / light / dark), font, size, reset. **Font size and family are done** — this section is a second surface onto `ReaderSettings`, not new storage. **Theme is not a `ReaderSettings` key**: the reader's CSS follows `\.colorScheme` from the SwiftUI environment, so the picker is one `.preferredColorScheme` on `RootView` and the web view follows with no reader-side change.
- Cache: retention slider 0–30 days. It feeds one argument — `CachePruner(articles:retentionDays:)` in `AppEnvironment.init`, which currently passes the default 30. **[Issue 12](#issue-12--keep-read-items) replaces the slider with a `RetentionPolicy` picker** and the raw `Int` with the enum.
- Supplemental services: enable/disable and URL per service, same `https`-only validation.
- Full text: Readability version row — current version, check-for-update button, rollback. Detail in Chunk 8.
- AI: system prompt editor with reset-to-default.
- iCloud toggle. `NSUbiquitousKeyValueStore` for all of the above except credentials, which stay in Keychain and sync through Apple's own mechanism.

**Verify:** change a setting on one device, confirm it appears on another. Confirm credentials never land in the key-value store.

**As built**, for the chunks that follow:

- **The iCloud half is written and cannot be provisioned.** `CloudBackedSettingsStore` mirrors
  local + iCloud behind the toggle and is unit-tested against a fake key-value store, but
  `com.apple.developer.ubiquity-kvstore-identifier` fails signing on a personal development team.
  `Pondscroll.entitlements` sits in the repo unreferenced; setting `CODE_SIGN_ENTITLEMENTS` in
  both app configurations is the whole change once the account can carry it. **The cross-device
  verification above is still owed** and moves to Chunk 10 or to whenever that happens.
- **The settings type covers the whole app now** and is reached as `environment.settings`.
  `SettingsStoring` gained `bool`/`setBool`; every accessor returns nil for an unwritten key. A key
  that must not sync goes to the local store directly, as `CloudBackedSettingsStore.enabledKey`
  does. It was called `ReaderSettings` through Chunk 9 and **is `AppSettings` from Chunk 10 on** —
  the rename this section deferred. `ReaderFontFamily` and `ReaderTypography` keep their names.
- **Theme is a key on that type** — a persisted, mirrored setting needs the one owner — but it
  reaches neither `ReaderTypography` nor `ReaderDocument`. Applying it is
  `preferredColorScheme` on the `WindowGroup`'s content *and* on the sheet's: it's a preference
  that travels up to its host, and a sheet is hosted separately, so setting it in one place
  leaves the other light.
- **Retention takes effect at the next prune, not on the drag.** `CachePruner.setRetentionDays(_:)`
  changes what the next prune does; `AppEnvironment.applyRetention()` calls it. 0 means "delete
  every read article", and a drag from 30 to 5 passes over 0.
- **One control per `Form` row.** A row containing a `Toggle` takes the whole row's taps, so a
  `TextField` beside it in the same row can never be focused — invisible on iPhone, fatal on iPad.

---

### Chunk 8 — Full-text extraction

- **Local first:** bundle `Readability.js` (Mozilla, Apache 2.0) in `Resources/`. Fetch the article URL, load the HTML into an offscreen `WKWebView` with the correct base URL so relative links resolve, inject the script, evaluate `new Readability(document.cloneNode(true)).parse()`, take the returned JSON. A real DOM is required, which is why this runs in a web view rather than `JSContext`.
- **Remote fallbacks:** FiveFilters Full-Text RSS, Mercury Parser, readability-js, each behind a common service protocol. **Their configuration already exists** — Chunk 7's `FullTextService` enum names exactly those three, and `settings.setting(for:)` returns `isEnabled`, `urlString`, a parsed `url` and `isUsable`. Only `isUsable` services belong in the button's menu, and the enum is the name to extend if a fourth service ever appears. Pick a different name for the calling protocol; `FullTextService` is taken by the settings enum.
- Bottom-bar button behaviour: local extraction runs first. If more than one remote service is also configured, long-press or a follow-up menu offers the choice; with exactly one configured, it's used directly with no menu — per the notes.
- Result cached to `Article.extractedHTML`, with a toggle back to the original feed content. **The store has no setter for it yet** — Chunk 8 adds one. The field already survives a re-upsert, so a re-synced article keeps its extraction.
- **The bottom-bar button is already there**, as `reader.bar.fullText`, present and disabled — enabling it doesn't change the bar's shape. The toggle between original and extracted is a second `documentID` value handed to `ArticleWebView`, which is what makes it reload rather than restyle; the CSS and typography come along unchanged.

#### Readability updater

> **Removed 2026-11-05, before the first App Store submission.** Guideline 2.5.2 bars apps
> from downloading code that changes what they do. Readability now ships only in the bundle;
> see `BundledReadability`. The section below is kept as history.

Updating is **manual and user-initiated**. Not on launch: a launch-time fetch would either block startup or swap the engine mid-session, leaving no way to tell which version produced a bad extraction. Fetching and executing remote JavaScript is also a supply-chain surface, and that JS runs against article HTML — worth keeping deliberate and auditable.

- The bundled copy in `Resources/` is a permanent floor. Always present, works offline, never deleted by an update.
- Settings row shows the active version and offers a check for a newer one. **The row is already on screen** as `settings.fulltext.version` ("Bundled") and `settings.fulltext.update`, present and disabled — the same shape as the reader's full-text button, so enabling it doesn't change the section's layout.
- Downloads the pinned asset and **verifies its SHA-256 before accepting**. On mismatch, refuse and keep the current version.
- Downloaded versions land in Application Support. The previous version is retained so rollback is one tap; rollback to bundled is always available as a floor.
- Extraction runs in a non-persistent `WKWebsiteDataStore`, so injected script can't reach cookies or site storage.

Optional later addition, not in this chunk: a silent background *check* that badges the Settings row. Never auto-applies.

**Tests:** saved HTML fixtures from feeds known to be partial-text, asserting extraction recovers the body. Mock each remote service's response shape. Updater tests cover SHA mismatch → refusal, rollback restoring the prior version, and a corrupt download leaving the active version untouched.

**Verify:** run against a real partial-text feed from the test account and compare local extraction against the FiveFilters instance at `rss-ft.fizi.ca`. Exercise update and rollback end to end.

**As built**, for the chunks that follow:

- **The GitHub releases API this section named does not exist for this library.** `mozilla/readability`
  publishes no GitHub releases at all — `releases/latest` is a 404 and every tag carries zero
  assets — so there is no release asset to pin. The updater uses **jsDelivr** instead, which has the
  shape this section actually wanted: `data.jsdelivr.com` lists versions *and* declares a base64
  SHA-256 per published file, `cdn.jsdelivr.net` serves the bytes. Metadata host and content host
  are separate, so the digest is a claim about the file rather than a checksum over it. Swapping
  the source later is a second `ReadabilityCataloguing` conformance and nothing else.
- **Which version is installed lives on disk, not in `SettingsStoring`.** A `manifest.json` beside
  the downloaded scripts. It is a property of *this device's* file system, and mirroring it through
  iCloud would tell another device it was running a file it hasn't got.
- **`ReadabilityLibrary.bundledVersion` and the file in `Resources/` move together.** Bumping one
  without the other reports a version the app isn't running.
- **The reader's full-text control is a `Button` with a `.contextMenu`, not a `Menu` with a
  `primaryAction`.** The `Menu` form was built first and is unusable on macOS: AppKit has no long
  press, a `Menu` opens only from its indicator, and `.menuStyle(.button)` in a 44×44 glass capsule
  draws no indicator — so every remote service was unreachable there. `.contextMenu` is long-press
  on iOS and right-click on macOS from one declaration.
- **The calling protocol is `ArticleExtracting`; `ExtractionSource` is what the user picks.** The
  latter is `FullTextService.allCases` filtered by `isUsable`, plus a `.local` case the
  configuration enum doesn't have. `LocalReadabilityExtractor` deliberately doesn't conform to
  `ArticleExtracting` — that protocol is `nonisolated` and `Sendable`, which suits the remote value
  types, and local extraction has to stay on the main actor for the whole of its work.
- **The reader's seam is `FullTextExtracting`**, so `ArticleReaderModel`'s tests drive the whole
  extract-cache-toggle flow without a `WKWebView` — which the unit-test target cannot run at all.
- **`Article.aiSummary` needs the setter `extractedHTML` just got.** `setAISummary(_:id:)` beside
  `setExtractedHTML(_:id:)`, for the same reason and with the same re-upsert guarantee.
- **`@Query` call sites introduced: none.**

---

### Chunk 9 — Apple Intelligence summary

- `FoundationModels`: `SystemLanguageModel.default.availability` gates the feature. Hide the button entirely when unavailable rather than showing a dead control, and distinguish the unavailable reasons (`deviceNotEligible`, `appleIntelligenceNotEnabled`, `modelNotReady`) in any message shown.
- `LanguageModelSession(instructions:)` seeded with the user's configurable system prompt from Chunk 7 — `settings.aiSystemPrompt`, with `ReaderSettings.defaultAISystemPrompt` behind it and `resetAISystemPrompt()` on the Settings row. Already built and persisted; Chunk 9 only reads it.
- Stream the response into the sheet via `streamResponse(to:)` so output appears progressively.
- Cache to `Article.aiSummary`. The field survives a re-upsert, and Chunk 8's `ArticleStore.setExtractedHTML(_:id:)` is the template for the setter this one still needs — same signature, same reason it isn't part of `upsert`. On-device only — no third-party API surface, per the notes.

#### Length pre-check

The on-device model has a small context window, and long articles will exceed it. Handle it up front rather than discovering it at runtime:

- **It does expose one, and the assumption above was out of date.** `SystemLanguageModel.tokenCount(for:)` is public as of iOS/macOS 26.4 and Pondscroll deploys to 26.5, so the exact count is the normal path. `SystemLanguageModel.contextSize` is public too — 26.0, back-deployed, reporting 4 096 — so the window is **read from the model** rather than compiled in.
- The ~4-characters-per-token estimate survives only as a fallback for when `tokenCount` throws, and is deliberately conservative in the direction that refuses an article rather than failing mid-generation.
- Over the threshold: the summarize button is disabled and states why — that the article is too long for on-device summarization — rather than silently failing or appearing broken. A disabled control can't be tapped to find out, so the reason goes in the line above the bar.
- Catch `LanguageModelSession.GenerationError.exceededContextWindowSize` regardless, as a backstop for when the estimate is wrong.
- **One file owns the numbers: `Intelligence/SummaryBudget.swift`.** Because the window is an API, a wider model on iOS 27 widens Pondscroll's threshold with nothing edited at all; what is left in that file is the reserve kept back for the response, the fallback ratio and the fallback window. The greying-out, threshold and messaging all follow from it.

**Verify:** summarize several real articles including one long enough to trip the threshold. Confirm the button greys with a readable explanation rather than failing. Confirm graceful behaviour on a device with Apple Intelligence disabled.

**As built**, for the chunks that follow:

- **A simulator runs Apple Intelligence.** It inherits the host Mac's, so with the
  feature switched on for the Mac both simulators reported `available` and generated real
  summaries. This is the opposite of `WKWebView` in the unit-test target and of the assumption
  this section was written under. What still cannot run it is `PondscrollTests`, which is why the
  seam exists.
- **The seam is `ArticleSummarizing`**, with `SummaryAvailability`, `SummaryLengthCheck` and
  `SummarizationError` beside it in `Intelligence/`. `ArticleSummarizer` is the only file that
  builds a `LanguageModelSession`, and `ArticleSummaryModel` — one instance on `AppEnvironment`,
  shadowing the reader — is the only place a summary is generated or cached.
- **A fresh session per summary.** A `LanguageModelSession` carries its transcript, and the
  transcript spends the same context window the article does; reusing one would shrink the budget
  with every summary.
- **`ToolbarItem(placement: .primaryAction)` inside a sheet draws on iOS and draws nothing on
  macOS.** The regenerate control was there first and was simply absent on the Mac, taking the only
  way to ask for a second summary with it. It lives in the sheet's own content now — one code path,
  and the same class of trap as Chunk 8's `Menu` in the reader's bar.
- **The bar has two shapes and both are load-bearing.** Five controls where the model is available,
  four where it isn't, with `Spacer(minLength: 0)` between each so the remainder redistribute
  rather than leaving a hole. Verified on all three platforms in both shapes.
- **The summary sheet needs its own `.preferredColorScheme`**, for the reason `RootView` already
  documents: a sheet is hosted separately.
- **`@Query` call sites introduced: none.** The cached summary arrives on the `ArticleSnapshot` the
  reader already fetched and is written back through `ArticleStore.setAISummary(_:id:)`.

---

### Chunk 10 — UI tests and polish

- XCUITest: navigation across all three panes, iPhone stack vs iPad split, the iPad background/foreground/rotate case that motivated the project, sticky-read behaviour, settings round-trip.
- Performance pass against a realistic cache — scrolling and pane switches must stay smooth.
- Accessibility: Dynamic Type, VoiceOver labels on all bar buttons.
- Light/dark verification across every screen.

Two things Chunk 7 leaves open for this chunk:

- **The iCloud cross-device check is still owed.** The mirror is built and unit-tested but carries
  no entitlement, so "change a setting on one device, confirm it appears on another" has never
  run. It needs a paid team and an iCloud account on two devices; until then the toggle is
  correctly disabled and there is nothing to test through the UI.
- **On macOS, clicking the already-selected article row doesn't re-push the reader.** Close the
  reader and click the same row again and nothing happens; a different row opens normally. It
  predates Chunk 7 — reproduced against Chunk 6's committed code with the account sheet — and the
  likely fix is clearing Pane 2's list selection when the reader pops.

Thirty-three things Chunks 4 through 10 learned the hard way, so nothing rediscovers them:

- **Assert frames, not screenshots, for the rotation case.** An XCUITest screenshot of a landscape device is captured unrotated with black margins and reads exactly like the layout bug being tested for. `app.frame` flipping 834×1210 → 1210×834 is the decisive check.
- **A selectable `List` row merges its whole subtree into one accessibility element**, taking a nested button's identifier and label with it. Rows carrying a control need `.accessibilityElement(children: .contain)`, and Chunk 4's sidebar rows already do.
- **An accessibility identifier on a container overwrites the identifier of every descendant.** The exact opposite direction from the point above, and it cost Chunk 5 a debugging round: an `.accessibilityIdentifier` on the bottom bar's `HStack` left all three buttons reporting that same identifier, so none of them could be addressed. Identify the leaves, never the container.
- **`.overlay` applied *after* `.safeAreaInset` covers the inset**, and takes it out of the accessibility tree entirely. Pane 2's empty state hid its own bottom bar until the two were swapped. Order the overlay first.
- **`XCUIElement.swipeRight()` reveals a swipe action rather than performing it**, even with `allowsFullSwipe: true` — the synthesized gesture isn't fast enough for a full swipe. Tap the revealed button by its label (`app.buttons["Read"]`). A test that swipes and then asserts is asserting on an unchanged row.
- **AppKit reports an empty accessibility label for a `Text` in a `List` row**, even with an explicit `.accessibilityLabel`. Don't write a macOS assertion that depends on one; assert on rows that set their own label, or on identifiers alone.
- **A toolbar button's identifier matches two elements** — the button and its image — so `app.descendants(matching: .any)["reader.close"]` throws "Multiple matching elements found". Bottom-bar buttons don't do this. Use `app.buttons["reader.close"].firstMatch` for anything in a toolbar. This is a third, separate identifier trap from the two above.
- **A `WKWebView` cannot be driven from the unit-test target.** An offscreen load inside the app host never completes — the host's run loop isn't spinning the way WebKit's IPC needs — and a test awaiting `didFinish` hangs rather than failing. Assert on the reader's *rendered* body through XCUITest instead: a paragraph's frame growing after a font-size change is the decisive check that a restyle landed.
- **A macOS test run that fails with "Timed out while enabling automation mode", or hangs after launch with "Unable to obtain a task name port right", is waiting on a permission prompt** — not failing. Answer the dialog and the same command runs green with no code change. Check for one before debugging the app.
- **`.fixedSize(horizontal: false, vertical: true)` on a `Text` can inflate a whole macOS screen.** It asks for the ideal height at an unspecified width, and AppKit's answer grew the reader past the window, taking the header above the top and the `.safeAreaInset` bar below the bottom — every control present in the accessibility tree and none of them clickable. Use `.lineLimit` on multi-line chrome instead. iOS absorbs the same modifier silently, so this only shows on the Mac.
- **A screenshot taken from inside the test settles "is the layout really broken?"** — `XCUIScreen.main.screenshot().pngRepresentation` written to `NSTemporaryDirectory()`. It needs no permission the runner doesn't already have, which is what makes it usable when a shell can't capture the screen. (Still assert on frames for the rotation case; this is for diagnosis, not assertions.) Chunk 7 spent five wrong hypotheses on the macOS row click before one screenshot answered it: reach for this early, not last.
- **A `Form` is lazy.** A row below the fold isn't offscreen, it doesn't exist — `exists` is false and the test fails for the wrong reason. Swipe until the identifier resolves, as `LaunchTests.scrollTo` does, and don't assume how much fits: the iPad presents a sheet, the phone a full screen.
- **A `Form` row containing a `Toggle` takes the whole row's taps.** A `TextField` beside it in the same row can never be focused — `typeText` fails with "Neither element nor any descendant has keyboard focus". One control per row. iPhone hid this; iPad exposed it.
- **`adjust(toNormalizedSliderPosition:)` never reaches either end of a slider** — it taps inside the track, so 0 reads back as 1 and 30 as 29. Press the *thumb* and drag past the edge; a press on the track moves nothing at all. Under-testing the retention slider's 0 is exactly the case where that matters.
- **Assert on a theme by measuring the screen.** `XCUIScreen.main.screenshot().pngRepresentation` drawn into a 1×1 `CGContext` gives a mean colour, and light-vs-dark becomes a number. Nothing else about a theme change is assertable.
- **`preferredColorScheme` is a preference, not an environment value.** It travels up to whatever hosts the view, and a sheet is hosted separately from the window's root — set it in one place and the other stays light. Pondscroll sets it on the `WindowGroup`'s content and on the sheet's.
- **`⌘W` in a macOS UI test closes whichever window is key**, which was the main one, and the app then relaunches with no windows and every query empty. Close a specific window by its own close button; `⌘N` recovers a windowless app.
- **AppKit reports empty accessibility labels for the rendered web document as well** as for a `Text` in a `List` row, so summing `staticTexts.label.count` gives 0 on macOS for a page visibly full of text. Element *count* under `reader.body` still moves and stands in. On iOS the label sum works and is document-wide rather than viewport-wide, which is why iPhone and iPad return identical numbers for the same article.
- **A `Form` is lazy in *both* directions.** Chunk 7's finding covered rows below the fold; Chunk 8's Full Text section sits *above* the services section, so a `scrollTo` that only swipes up finds one and loses the other. Search both ways.
- **A `Form` toggle can be present, enabled, hittable, and still ignore `.tap()`.** The identifier is on the `Toggle`, whose frame is the whole row, so the tap lands on the *label* — and a `Form` toggle only flips from its switch. Use `coordinate(withNormalizedOffset:)` at the trailing edge. This is the fourth XCUITest gesture that silently under-tests, after `swipeRight()`, the slider ends and the identifier traps.
- **`typeText` of a repeated delete key does not clear a field.** Sixty deletes in one call removed a handful of characters and the rest of the typing appended to the remainder. Check the value after each keystroke, or `⌘A` then delete on macOS.
- **`app.buttons[…]` misses a control whose element type changes with state.** Pondscroll's full-text control was a `Button` with no service configured and a `Menu` with one, and AppKit exposes those as different types — found on iOS, missed on macOS, same app. `descendants(matching: .any)[…].firstMatch` works everywhere; `XCUIElement.elementType` is the tell.
- **Enumerating `app.buttons` while a menu is open throws** — "No matches found for Element at index N", because elements go away mid-enumeration. Keep diagnostics on stable queries.
- **A toolbar item inside a sheet is a per-platform gamble.** `ToolbarItem(placement: .primaryAction)` in the summary sheet drew on both simulators and drew *nothing* on macOS — the control was absent from the screen and from the accessibility tree alike, so the feature it carried was unreachable there. `.confirmationAction` in the same toolbar drew fine. Put a sheet's own actions in its content unless the placement has been checked on the Mac.
- **AppKit's empty-label finding extends to a plain `Text` in a sheet**, not just to one in a `List` row. Chunk 9's summary rendered visibly and reported `label == ""` on macOS while both simulators reported the full string. The portable measurement is the element's **frame height**, which grows as the text fills — the same trick Chunk 6 used on the reader's paragraph.
- **Poll on a control's `isEnabled`, not on text, when waiting for async work to finish.** Chunk 9's first attempt waited for a status label to stop saying "Summarizing" — a condition that is instantly true on macOS, where the label is empty — and every assertion after it ran against a half-finished screen while the test still passed. A button that is disabled for exactly the duration of the work is a signal every platform reports.
- **A simulator inherits the Mac's Apple Intelligence.** With the feature on for the host, both simulators reported `available` and generated real on-device summaries. Don't assume a system model is un-driveable there the way `WKWebView` is un-driveable from the unit-test target.
- **`-UIPreferredContentSizeCategoryName` silently ignores a name it doesn't recognise.** The valid values are the `UICTContentSizeCategory…` constants — `…AccessibilityXXXL`, not `…AccessibilityExtraExtraExtraLarge`. Chunk 10's first Dynamic Type run passed against an unchanged font size and proved nothing; the tell was a summary measuring 262 points at "AX5" and 3 163 once the name was right. A Dynamic Type test that only asserts existence cannot detect this — assert something that must *change*.
- **`swipeUp()` on the application element fails outright on macOS** — "Unable to find hit point for Application", because an AppKit application isn't a thing you can put a finger on. Scroll a specific element with `scroll(byDeltaX:deltaY:)` there, and remember two windows may be open at once (the main one and the `Settings` scene), so a search that doesn't know which is frontmost scrolls both.
- **`XCUIApplication.screenshot()` on macOS captures the whole desktop**, not the app, so a mean-brightness reading says as much about the wallpaper as about the theme. Measure `app.windows.firstMatch.screenshot()`: it moved the light reading from 0.54 to 0.97 against the same 0.13 dark.
- **A `List` selection binding is a per-platform decision, not a preference.** macOS needs `List(selection:)` so the selection can be cleared when the reader pops — without it the row stays selected, selecting it again isn't a change, and the same article can never be reopened. iOS must *not* have one: there the binding takes the tap and the `NavigationLink` never fires. One `#if os(macOS)` around the `List` itself, with identical content inside.
- **A UI-test launch is the real app bundle, so it writes the real `UserDefaults`.** A settings test would otherwise change the developer's own font size and leave it changed, and the next run would start from wherever the last one stopped. `AppEnvironment` gives a UI-test launch a scratch suite, wiped unless `-PondscrollUITestKeepSettings` is passed — which is also the only way a persistence test can have a second launch to check.
- **Seeding a cache after launch races the views that read it.** `RootView`'s `.task` and `ArticleListView`'s `.task(id: scope)` start together, and whichever finishes last decides what is on screen — the first seeded run showed an empty list with a fully populated store behind it. Neither model observes SwiftData by design, so the seed reloads both itself.
- **AppKit *does* report a `Button`'s accessibility label.** The empty-label finding covers a `Text` in a `List` row, a `Text` in a sheet and the rendered web document — not the bar buttons. All three bars' labels are asserted on every platform.

Live UI tests need credentials, and `#filePath` doesn't help — the UI test bundle runs on the simulator, where the repo doesn't exist. `xcodebuild` forwards host environment variables prefixed `TEST_RUNNER_` into the runner with the prefix stripped, so `TEST_RUNNER_PONDSCROLL_TEST_URL=…` arrives as `PONDSCROLL_TEST_URL`. Any such test must be `.serialized` or the target made non-parallel first — `PondscrollUITests` is still parallelizable, and two workers signing into one shared account is the Chunk 3 race again.

**Verify:** full suite green on iPhone, iPad and Mac.

**As built:**

- **The articles come from a seeded fixture, not from the dev account.** The two
  honest options were a fixture cache behind the launch argument or a
  non-parallel target pointed at `rss.fizi.ca`; the fixture won, and the reason
  is that a *permanent* suite pointed at a shared account marks articles read on
  every run and has to un-mark them to stay repeatable. `UITestFixture` is
  seeded by `-PondscrollUITestFixture` alongside `-PondscrollUITesting`, decodes
  through the same `JSONDecoder` → DTO → `replaceCategories`/`replaceFeeds`/
  `upsert` path a real sync uses, and costs one seam in the app target plus
  `UITestFixtureTests` pinning its shape. The suite stays hermetic,
  parallelizable and offline; live runs against the dev account remain what they
  have been since Chunk 4 — temporary walkthroughs, deleted after.
- **A UI-test launch gets a scratch `UserDefaults` suite**,
  `AppEnvironment.uiTestingDefaultsSuite`, wiped at launch unless
  `-PondscrollUITestKeepSettings` says otherwise. Without it a settings test
  would change — and leave changed — the developer's own settings, and every run
  would start from wherever the last one stopped. The keep argument is what
  makes a persistence test possible at all.
- **The macOS already-selected row is fixed**, and the fix is per-platform:
  `List(selection:)` on macOS only. macOS needs the explicit binding so the
  selection can be cleared when the reader pops; iOS must *not* have one,
  because there a selection binding takes the tap and the `NavigationLink` never
  fires. Verified both ways on all three platforms.
- **The iCloud cross-device check is still owed and still can't run.** The
  toggle reports itself unavailable honestly, which is asserted; the entitlement
  is unchanged.

---

### Issue 12 — Keep read items

Reeder Classic's "Keep read items" — Always, Never, 1 day, 2 days, 3 days, 1 week, 2 weeks,
1 month — is the feature this replicates. Chunk 7's 0–30 day slider is not it, and the gap is
not only cosmetic.

**The slider prunes on the wrong clock.** `SwiftDataStore.prune(readBefore:)` filters
`isRead && crawledAt < cutoff`. So "keep read articles for 3 days" means *three days after the
server crawled it*, not three days after the user read it. Read a week-old post with the slider
at 3 and the next sync deletes it immediately. That is why the control reads as if it does
nothing, and it is a bug in shipped code — fix it here, per [When a finding reaches
backwards](#when-a-finding-reaches-backwards).

`Article.readAt` has existed since Chunk 2 and is written on every real read transition. Nothing
has ever read it. The [`publishedAt` vs `crawledAt` note](#data-model-swiftdata) is still correct
and does not cover this case: its objection is that the *feed* controls `published`. `readAt` is
generated locally, is monotonic, and no feed can touch it.

#### The retention policy is one value, not two

The obvious shape for "backfill amount" is a second setting. It should not be, and the reason is
the one thing the GReader API cannot tell us: **there is no server-side "when did you read this"
timestamp.** Only `crawlTimeMsec` is available for an item that arrives already read.

That forces the honest approximation, and it is what makes the pair converge:

- Read **on this device** → `readAt` is the tap. Accurate.
- Arrived **already read** from the server → `readAt` is the crawl date.

`DTOMapping.swift:83` currently stamps `.now` on an already-read import. Left alone, a backfilled
article would survive a full policy window from the moment it was fetched, never age out on
schedule, and be resurrected by the next backfill after every prune — the two would oscillate
forever. Stamping the crawl date instead puts backfill and prune on the *same clock*, so the
window each one works over is the same window, and the local read set settles at "server read
items crawled inside the policy, capped by `n`".

So: **the retention policy is the backfill depth.** One control, no second slider.

#### `ot` comes back, for read items only

Chunk 5 settled *no backfill, ever*, arguing that retention caps at 30 days so any backfill is
deleted by the very next prune. Adding **Always** removes that premise. This chunk overturns the
decision; both affected rows in the [decision table](#decisions-settled-during-planning) are
rewritten, per the rule for [a finding that overturns a settled
decision](#when-a-finding-reaches-backwards).

BazQux's objections to `ot` in `docs/references/01-SyncBestPractices.md` are all about the
*unread* pull — a missed unread item is data loss. None of them apply here: the unread pull keeps
its id-diff with no `ot` at all, and a missed *read* item is a cosmetic gap in the `all` view.
This is the use Alkarex endorses and the one [Chunk 3 already called defensible](#open-decision-deferred-to-chunk-5--since-answered).

#### Shape

**`RetentionPolicy`** — `Int`-backed so the existing `cache.retentionDays` key, its `Double`
storage and its iCloud round-trip all keep working untouched:

```swift
enum RetentionPolicy: Int, CaseIterable, Identifiable, Sendable {
    case always = -1          // never prune a read article
    case never = 0            // delete every read article at the next prune
    case oneDay = 1, twoDays = 2, threeDays = 3
    case oneWeek = 7, twoWeeks = 14, oneMonth = 30
}
```

Declaration order is picker order, which is Reeder's order; the raw value is the day count and is
independent of it. `-1` for `.always` survives the `Double` round-trip exactly where `Int.max`
would not. A stored value that matches no case — an old 12, or another build's — maps to the
nearest case rather than to the default, so an existing install lands on 2 weeks instead of
silently widening to a month. This replaces `CachePruner.retentionRange` and its clamp; the
clamp cannot stay, because it would eat `-1`.

**`CachePruner`** takes a policy. `.always` returns before touching the store — not a cutoff in
the distant past, which still runs a delete pass over every row. The exclusive boundary stays, so
`.never` leaves an article read seconds ago until the following sync, which is what the label
promises.

**`prune(readBefore:)`** filters on `readAt`. Rows predating this chunk can have `readAt == nil`
while `isRead` is true; repair them in one pass (`readAt = crawledAt` where `isRead && readAt ==
nil`) so the predicate stays a single comparison. **Verify against the compiler early** —
`#Predicate` support for optional comparison and nil-coalescing is the thing most likely to come
out different from what is written here, and the fallback is two `delete(model:where:)` calls.

**`SyncEngine.backfillReadIDs`** runs **after `reconcile` and before `prune`**. After reconcile,
because reconcile's `setRead` would otherwise be the thing that stamps the ids — its
`article.isRead != isRead` guard means an article inserted already-read is skipped and keeps its
crawl-date `readAt`, but only if it is already in the store when reconcile runs. Before prune, so
a backfill that has drifted outside the window is cleared in the same sync rather than lingering
a cycle. `itemIDs` gains `ot`; `s=reading-list`, no `xt`, `ot = now - policy.days`, and for
`.always` no `ot` at all — bounded then only by a new `maxReadBackfillIDs`, well under
`maxUnreadIDs`'s 25 000 because this is a convenience fetch. Bodies go through the existing
`fetchMissingBodies` path.

**Settings** loses the slider. Eight options is past what a segmented control can hold, so it is
a `Picker` in the `Form` row, labelled **Keep Read Items** under the existing Cache header. The
footer has to name the deletion — the current one says only what does *not* happen and when
nothing happens, which is the other half of why the control reads as inert. It also has to say
that the window cannot reach behind the install.

A bonus: [the Chunk 10 note about `adjust(toNormalizedSliderPosition:)` never reaching a
slider's ends](#chunk-10--ui-tests-and-polish) stops applying to this control. Picker taps hit
the value they name, so `.never` and `.always` become directly testable.

#### Tests

- `RetentionPolicy` round-trip: every case, a legacy in-range value, an unknown value, and `-1`
  through the key-value store.
- Prune: on `readAt`, not `crawledAt` — the regression test for this issue is an article crawled
  a month ago and read today, which must survive a 1-week policy. Plus the nil repair, `.always`
  deleting nothing at any age, `.never`, and the exclusive boundary.
- Backfill: window matches the policy; `.always` unbounded by date but capped by `n`.
- **Convergence** — sync twice against a fixture and assert the article count is stable. This is
  the test that would have caught the `.now` stamp, and it is the one worth writing first.
- `DTOMapping`: an already-read import carries the crawl date.
- `setRead` leaves an existing `readAt` alone on a no-op transition.
- UI: pick `.always` and `.never`, confirm both persist.

**Verify** against the test account: read an old article, set 1 day, sync twice, confirm it is
still there; set Never, sync, confirm it is gone and the unread set is untouched.

**As built**, for anything that touches these files later:

- **`#Predicate` was not the risk it looked like.** `if let` inside one compiles and works
  against SwiftData, so the fallback to two `delete(model:where:)` calls was never needed.
- **`delete(model:where:)` cannot see unsaved changes.** It is a bulk delete against the store
  rather than a pass over the context's objects, so the repair pass that stamps pre-#12 rows
  has to `save()` before it. Without that save every row it just stamped is still nil to the
  predicate and survives a prune it should not have. This is a trap for any future bulk delete
  that depends on a field written in the same call.
- **`nearest(toDays:)` breaks ties toward the longer window.** 5 sits exactly between 3 days and
  a week; rounding down deletes at the next sync, rounding up only keeps. Note that `min(by:)`
  returns the *first* minimal element, so the natural spelling silently picks the shorter side.
- **The live suites ran and the backfill holds up.** FreshRSS returns read items on an
  unfiltered `stream/items/ids` and tolerates `ot`; a read article reaches a fresh store only by
  way of the backfill, arrives read, and is stamped with its crawl date. `SyncLiveTests.Rig`
  gained a `policy:` argument, because with no pruner it built an engine that could not backfill
  at all — the first version of the live test passed while exercising nothing.
- **A live test that mutates the account must `await` its restore.** `defer` cannot await, and a
  detached `Task` from one races the test process's exit; the run that happens to win says
  nothing about the next. Restore on both paths explicitly instead.
- **FreshRSS honours `ot` on `stream/items/ids`.** Measured on the dev instance: the same
  reading-list pull returns 98 / 98 / 25 / 0 ids at no bound / −30d / −1d / −1h. Worth pinning
  because the reference doc never actually shows it — every logged `ot` there is on
  `stream/contents`, the one logged `stream/items/ids` call carries none, and Alkarex's
  suggestion for it is explicitly hedged ("*I think* it should be…"). Chunk 3 already found one
  place where that document describes a server other than FreshRSS.
- **The backfill asks for `s=…/state/com.google/read`, not `reading-list` unfiltered.** There is
  no `xt` for "exclude unread", so the unfiltered form lists every unread id as well — and with
  `r=n` those are the newest, so they consume `maxReadBackfillIDs` before a single read id is
  reached. An account with a backlog bigger than the budget would backfill *nothing*, and the
  larger the backlog the worse it would get. Confirmed on the dev instance that the read stream
  returns exactly the read items and honours `ot`.
- **The backfill runs on every sync, which diverges from Alkarex deliberately.** The guidance is
  to fetch read items "only when refreshing from the *all articles* view". Pondscroll's sync is
  global and does not know Pane 2's filter, and making it depend on UI state would make a sync's
  request shape non-deterministic. The cost of the divergence is one `stream/items/ids` call per
  sync — the endpoint that guidance calls cheap, as against `stream/contents`, which it calls
  expensive and which the backfill only hits for genuinely missing bodies. In steady state that
  is one ids request and zero content requests, which the live convergence test pins.
- **The `ot` bound is `now − policy`, not Alkarex's "time of the oldest local entry" or "time of
  the last read-including sync".** Both of those are incremental and depend on remembered state;
  this one is stateless, so every sync converges on the same set — "server read items crawled
  inside the policy" — and a gap left by a failed or skipped sync heals on the next one instead
  of persisting.

---

### Issue 25 — Reading progress meter

How far through the article the reader is, drawn along the bottom bar. The issue's screenshot
marks three candidates — a hairline under the top toolbar, and the top and bottom rims of the
bottom glass capsule — and asks for the bar first, because it costs no vertical space.

The measurement and the placement are separable, and the plan treats them that way: the model
gets a fraction, the view decides where to draw it. If the capsule reads badly on a real device,
moving the meter to the toolbar is a change to `ArticleReaderView` alone.

#### The body is a `WKWebView`, so there is no scroll offset to read

Chunk 6 put the article in a `WKWebView`, and `ArticleReaderView`'s own header says nothing
tracks scroll offset. That is still true, and this issue is the first thing that needs it.

**`webView.scrollView` is not the answer.** It exists on iOS only; on macOS the scroll view is
private AppKit and `WKWebView` exposes nothing equivalent. KVO on `contentOffset` would mean one
code path that works and one that cannot be written — the same trap `ArticleReaderView` describes
for `ToolbarItemPlacement.bottomBar`, which is why the bar is a `safeAreaInset` instead.

**A JS scroll listener talking to a `WKScriptMessageHandler` is identical on both platforms.**
One script, one handler, no `#if`. That is the deciding argument; it is also the only approach
that survives on the Mac at all.

#### The script belongs in `ReaderDocument`, and is injected as a `WKUserScript`

`ReaderDocument` already owns every line of CSS and JS the reader runs — `html` and
`styleScript`. A third entry point, `progressScript`, keeps that true and keeps the string
`nonisolated` and testable.

It is **not** baked into `html`. Injected as a `WKUserScript` at `.atDocumentEnd` on the
configuration in `ArticleWebView.makeWebView`, it re-runs on every navigation for free — which
means the full-text toggle's reload gets it without `html` changing shape and without
`ReaderDocumentTests` learning anything new.

```js
(function () {
  var pending = false;
  function report() {
    pending = false;
    var span = document.documentElement.scrollHeight - window.innerHeight;
    var value = span > 0 ? window.scrollY / span : -1;
    window.webkit.messageHandlers.<name>.postMessage(Math.max(-1, Math.min(1, value)));
  }
  function schedule() {
    if (pending) { return; }
    pending = true;
    requestAnimationFrame(report);
  }
  window.addEventListener('scroll', schedule, { passive: true });
  window.addEventListener('resize', schedule);
  new ResizeObserver(schedule).observe(document.body);
  report();
})();
```

Four things in there are load-bearing:

- **`-1` is the sentinel for "nothing to scroll"**, mapped to `nil` in Swift and drawn as no
  meter at all. It cannot be `0` or `1`; both are legitimate positions.
- **`requestAnimationFrame` throttling.** A raw `scroll` listener posts a message per event, and
  every one of those crosses into Swift and touches an `@Observable` the view reads. One per
  frame is the ceiling that matters.
- **`ResizeObserver` on `body`, not just `scroll`.** `scrollHeight` moves after the document is
  parsed — images finish loading, and a font-size tap reflows the whole article without
  producing a single scroll event. Without this the fraction is stale until the next drag, which
  is exactly when it is being looked at.
- **The clamp.** Rubber-banding puts `scrollY` below zero and past `span` at both ends on iOS.

**The handler name must be one Swift constant read by both sides.** If the name in the script and
the name in `add(_:name:)` drift apart, `messageHandlers.<name>` is `undefined`, the JS throws
into a console nobody is watching, and Swift sees silence — a meter that never moves and no error
anywhere. Interpolating a single `static let` into the script removes the failure mode rather
than testing for it.

#### Wiring

**`ArticleWebView`** gains an `onProgress: (Double?) -> Void` property, re-assigned onto the
coordinator in `sync` — the struct is rebuilt on every SwiftUI update, so a closure captured once
in `makeCoordinator` goes stale.

The `Coordinator` conforms to `WKScriptMessageHandler`. **It must not capture the web view.**
`WKUserContentController` retains its handlers strongly and the configuration is retained by the
web view; a handler that holds the web view back closes the cycle and leaks one `WKWebView` per
article opened. Holding the model is fine — `ArticleReaderModel` is app-scoped, built once in
`AppEnvironment`.

**The reset happens in `sync`, at the `loadHTMLString` call.** That is the one place that already
knows a reload is starting, and it is the only place that needs to know: clearing the fraction
there means the meter is blank from the first frame of the new document instead of showing the
last article's position until `.atDocumentEnd` fires. Resetting in `ArticleReaderModel.open`
instead would need the same line in `toggleFullText` and `extract` as well, and would still leave
the gap.

**`ArticleReaderModel`** gains `private(set) var scrollProgress: Double?` and a setter that
clamps and maps the sentinel. `nil` means "not scrollable, or not yet measured", which is the
state the view hides on.

#### Drawing it

An `.overlay(alignment: .bottom)` on `bottomBar`, added **after** `.glassEffect` and before the
outer padding:

```swift
private var progressMeter: some View {
    GeometryReader { proxy in
        Palette.accent
            .frame(width: proxy.size.width * fraction)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(height: 3)
    .clipShape(.capsule)
    .padding(.horizontal, Spacing.small)
    .padding(.bottom, Spacing.tight)
}
```

**The horizontal inset is what avoids clipping the parent.** The obvious spelling — overlay the
full width and `.clipShape(.capsule)` the bar so the meter's ends follow the corners — puts a
clip on a glass-effect view, and glass renders from what is behind it. Insetting by
`Spacing.small` keeps the meter clear of the capsule's curve, so nothing but the meter is
clipped, and the meter's own capsule shape rounds its ends.

**No animation on the fraction.** Scroll already arrives at frame rate; an implicit animation on
top of it only adds lag between the thumb and the line.

#### Accessibility

The meter is a real element, not decoration: `"Reading progress"` as the label, the percentage as
the value, `reader.progress` as the identifier.

Two things to check rather than assume. Adding an element inside the bar changes VoiceOver's swipe
order, and `AccessibilityTests` walks it. And the bar deliberately carries no container
identifier — one there would overwrite every button's, the defect Chunk 5 found in Pane 2 — so
confirm the overlay's identifier lands on the overlay and not on the bar.

#### Tests

- `ArticleReaderModelTests`: the clamp at both ends, `-1` mapping to `nil`, and `nil` after a
  fresh `open`.
- `ReaderDocumentTests`: the script interpolates the same handler name the web view registers.
  Thin, but it is the assertion that survives a rename.
- UI: open an article and assert `reader.progress` exists. **Assert existence, not movement** —
  driving a `WKWebView`'s scroll from XCUITest and reading a value back is the flakiest thing in
  the suite, and the movement is better verified by hand.

**Verify on the Mac specifically.** Every platform difference this project has hit showed up
there and nowhere else — `Menu` opening on both simulators and never on macOS is the standing
example. The script is the same script, but "scrolling posts events on macOS WebKit" is an
assumption until it is watched.

**As built**, for anything that touches these files later:

- **The script does work on macOS.** Proving it needed a detour: the fixture article does not
  scroll in a full-height Mac window, so the meter is correctly absent there and the check says
  nothing either way. Growing the text to its maximum through the reader's own typography control
  forces the document past the viewport — and doubles as the `ResizeObserver` test, since a font
  change moves `scrollHeight` without producing a scroll event.
- **`.accessibilityValue` on a plain element gives macOS no value at all.** The label survives and
  the value is dropped, because AppKit's `Other` role has no `AXValue` to put it in — VoiceOver
  would announce the meter without ever saying where in the article it was.
  `.accessibilityRepresentation { ProgressView(value:) }` is the fix and works on both platforms.
  They then *type* the value differently, and neither is wrong: macOS returns the fraction as a
  number, iOS as a percentage string. A test that assumes one shape passes on one machine only.
- **`app.frame` is `(inf, inf, 0, 0)` on macOS**, so `app.frame.contains(element.frame)` is
  vacuously false there. `LayoutTests` already fences its copy inside `#if os(iOS)`. `isHittable`
  is the portable spelling, and for this test it is the better assertion anyway.
- **The reload reset has to be deferred by a turn.** It belongs in `ArticleWebView.sync`, but
  `sync` runs from `updateUIView` and the meter reads that value in the body being updated, so
  writing it inline is SwiftUI's "modifying state during view update". A `Task` hop is still far
  ahead of `.atDocumentEnd`.
- **A flat horizontal inset does not fit the capsule, and no literal can.** The meter sits at the
  bottom of the bar, where the outline is already curving inwards, so a line that clears the sides
  at mid-height still overruns them down there — which is what shipped first, at `Spacing.small`.
  The inset that fits is a function of the corner radius, which is half the bar's height, which
  moves with Dynamic Type. Solve the capsule's circle at the line's own bottom edge instead:
  `radius - sqrt(radius² - (radius - gap)²)`, plus a point of daylight.
- **Masking the overlay with the bar's `Capsule` fits too, and costs more than it looks.** It
  makes the overlay cover the whole bar, and an accessibility element that size shadows every
  button under it — the UI test failed on `reader.bar.read` being unreachable, and
  `.allowsHitTesting(false)` does not fix it because XCUITest's `isHittable` is an accessibility
  hit test, not a touch one. Keeping the meter a 3pt strip avoids the problem instead.

---

### Issue 26 — Article stats

The article's length and how long it will take to read, shown once in the reader, plus the
Words Per Minute setting that makes the second number personal. The issue asks for both together
because neither is much use alone: an estimate nobody can calibrate is a number to argue with.

#### Where the numbers go, and what leaves to make room

Into the byline, the smaller grey line under the headline: `Ada Lovelace · 1,234 words · 5 min read`.

**The feed's title comes off that line.** It is already the reader's `navigationTitle`, pinned at
the top of the screen while the byline scrolls away — so the line was spending its width on the
one fact that is never off screen. `sourceName` stays where it is in `ArticleReaderView`; only
`byline` stops reading it.

That leaves the byline as author-plus-stats, either half of which can be missing. It is a join of
what is present, not a format string: no author gives `1,234 words · 5 min read`, and no words
gives the author alone. A body of no words at all is the empty-feed-item case that
`ReaderDocument` already draws as no byline element.

#### The count comes from `ArticlePlainText`, and costs no extra reload

Chunk 9 wrote `ArticlePlainText.from` to strip markup for the summarizer's length pre-check. The
same stripped text is what a word count has to be taken from — counting `bodyHTML` would count
`<div`, `class="wp-block"` and every URL in every `href` as words, on articles where the markup
outweighs the prose.

The stats are built in `ArticleReaderView` from `model.bodyHTML`, which is the same string being
handed to `ReaderDocument.html` in the same expression. So the header carrying a word count does
not make the document reload more often than it already does: the count is known before the
document is built, and it changes only when `bodyHTML` changes — which the full-text toggle
already signals through `documentID`. Extracted text gets recounted for free, and correctly: it is
a longer article than the feed's summary was.

**The stripping is not free, and is not cached.** `ArticlePlainText.from` walks the body character
by character, and this puts it on a view's computed property. Measure before adding anything: it
runs on a body already in memory, and the reader is already parsing that body in WebKit on the
same turn.

#### `ReadingEstimate` is a value, in `Features/Articles`

A `nonisolated struct` holding `words` and `minutes`, built by `ReadingEstimate.of(html:speed:)`,
with the display string on it. Same shape as every other pure piece here: no view can see the
rounding rule, and a test can.

**Minutes round up, with a floor of one.** A 40-word link post is not a "0 min read", and a
1,200-word article at 250 wpm is closer to five minutes than to the four that truncation gives.
Ceiling is also what the WordPress plugin the issue names does, which is the number Eric is
already calibrated against.

**The word count is grouped for the locale** — `1,234`, via `formatted()`, not string
interpolation of an `Int`.

#### `ReadingSpeed` is a preset picker, not a free number

Cases at 100 through 500 words per minute, raw value the number itself, `default` at 250 — the
issue's number, and the same argument `RetentionPolicy` makes: every value is reachable by a tap
that names it, which is what makes it testable at all. A stepper would be a control whose value a
UI test can only read by parsing a label.

It carries `nearest(toWordsPerMinute:)` for the same reason `RetentionPolicy` does. Nothing has
written this key yet, but iCloud means another device's build can send anything at all, and
snapping beats falling back to the default.

#### Settings

A new **Reading** section, above Cache. One row, the Words Per Minute picker, with a footer saying
what it affects — the estimate is the only thing in the app that reads it, and that is not
guessable from the setting's name.

`AppSettings.wordsPerMinute` follows the pattern the other values already have: stored as a
`Double` under `ca.fizi.Pondscroll.reading.wordsPerMinute` because `SettingsStoring` has no `Int`,
loaded through `nearest`, and added to `Key.synced` so the mirror carries it. Reading speed is a
property of the reader, not of the device — it is exactly the kind of value that should follow
someone to their iPad.

**Changing it while a reader is open reloads the document**, because the byline is baked into the
document and a changed byline is a changed `Header.identity`. That drops the scroll position. It
is accepted rather than solved: the alternative is lifting the stats out of the document into
native chrome, which gives up the scroll-away header that Chunk 6 deliberately built, for a case
that happens when someone changes a setting they will change approximately once.

#### Tests

- `ReadingEstimateTests`: markup and entities not counted as words, the ceiling and the one-minute
  floor, an empty body giving no display text, and `nearest` snapping a junk stored value.
- `AppSettingsTests`: `wordsPerMinute` round-trips through storage, appears in `Key.synced`, and
  survives a value no case names.
- `ReaderDocumentTests` needs nothing new — the byline is still one escaped string to it.
- `CloudSettingsStoreTests` counts `Key.synced` deliberately, so a new key has to be added there by
  hand. That is the test doing its job, not a test to route around.

**No UI test.** The plan first asked for one in `SettingsRoundTripTests`, "the same shape as the
retention picker's test" — and the retention picker has no test, for a reason that applies here
too: `Menu` does not open under XCUITest on macOS, which is this project's standing platform
difference, and a menu `Picker` is a `Menu`. An iOS-only round trip would be a test that passes on
one machine, which is exactly what the meter's accessibility value taught in Issue 25. The round
trip is covered in `AppSettingsTests` instead, where it is the same assertion without the
simulator.

**As built**, for anything that touches these files later:

- **The byline's stats are not visually verified yet.** Everything under test is green on both
  platforms, but the line itself is drawn by WebKit and nothing in the suite reads it. Driving the
  Mac build by hand from a script is blocked at the OS — `osascript` is refused permission to send
  keystrokes to it — so the check is Eric opening an article.

---

### Issue 27 — Placeholder text in the Mac's form fields

The hints in Settings and the account sheet read as grey placeholder inside the box on iOS and as
a black label beside the box on macOS. Same code, two looks, and the Mac one is wrong: it puts
`rss.example.com` where a field's name belongs, so the Mac reads as if the field is called
"rss.example.com" and is empty for no stated reason.

#### The cause is the argument, not the platform

`TextField("rss.example.com", text:)` passes that string as the field's **label**. iOS has nowhere
to draw a label in a grouped row with a full-width field, so it folds it into the placeholder;
macOS has the leading label column that `Form` is built around, so it draws it there, in label
colour. Neither platform is misbehaving — the app has been asking for a label and reading the iOS
result as a placeholder.

SwiftUI has the separate argument for this: `prompt:` is the in-field grey text on both platforms,
and it clears the moment there is typed content. So every affected field becomes a real label plus
a prompt, with `.labelsHidden()` so the visible result on iOS is unchanged and the Mac loses the
leading column rather than gaining a second piece of text.

**The label is kept, not dropped.** `TextField("", text:, prompt:)` would give the same pixels and
leave VoiceOver reading the prompt, or nothing, depending on state. The accessibility identifiers
that the UI tests use are unaffected either way — none of them query by label — but the names are
what VoiceOver speaks, so they get written properly rather than left as the hint text they have
been standing in for: "Server address", "Username", "API password", "<service> URL", "API key".

#### The fields

- `AccountView`: address, username, API password.
- `SettingsView.serviceRow`: the service URL field, both services, prompt still from
  `FullTextService.placeholder`.
- `SettingsView.apiKeyRows`: the FiveFilters key.

The search field in `ArticleListView` is deliberately left alone. It is `.plain` outside a `Form`,
where macOS already renders the title as the field's placeholder, so it is the one field that
already looks the same on both.

#### A stored key shows dots

The key field's hint doubles as state today — `"A key is stored"` where a placeholder goes. That
becomes a run of bullets, `••••••••••`, so a configured key looks configured at a glance instead
of being announced in prose.

**It is a prompt, never content.** Nothing changes about the rule this row was built on: the view
never reads the key back out of the Keychain, `hasStoredKey` asks only whether the item exists, and
the field's text stays empty until someone types. The dots are drawn because a key exists, so they
vanish on the first keystroke and the typed key masks itself from there — which is the same thing
the user sees either way.

**The run is a fixed length**, not the key's. A placeholder as long as the secret would put the
secret's length on screen for anyone looking, which is a fact worth nothing to the person who
typed it and something to an attacker sizing up the format.

The state that prose was carrying is still on screen, in the buttons the row already has: "Remove
Key" appears only when a key is stored, and the footer says what the key is for.

#### Tests

Nothing to add. There is no assertion anywhere on these strings — `hasStoredKey` is only ever
queried through the Keychain, and the UI tests address these fields by identifier. The check is
opening Settings and the account sheet on both platforms and looking at them, which is what the
issue is about.

---

### Issue 31 — Where the progress meter lives

Issue 25 drew the meter along the bottom bar. The issue that follows it says the bottom of the
screen is not where a reader is looking, and asks for a setting: **Disabled**, **Top** — the new
default — or **Bottom**, which is what ships today.

The issue's screenshot settles what "top" means, and it is not what the prose alone suggests. The
red box spans the full width of the screen, immediately under the pinned toolbar row (X · feed name
· AA) and above the article's own date line. Edge to edge, not inset; a band in the layout, not a
capsule floating over the text.

#### The measurement does not change

This is the payoff for the split Issue 25 made deliberately: the model produces a fraction, the view
decides where to draw it. Nothing in `ReaderDocument.progressScript`, `ArticleWebView`, or
`ArticleReaderModel.scrollProgress` is touched. The whole issue lives in `AppSettings`,
`SettingsView` and `ArticleReaderView`.

**Disabled hides the view and nothing else.** The obvious economy — stop injecting the script when
nobody is looking at the meter — would break a feature that has no visible connection to this one.
`scrollProgress` is also what `flushScrollProgress` writes as the reading position, which is how
Issue 32 puts the reader back where they were after a relaunch. Turning off the meter must not
quietly turn off that, so `disabled` is a drawing decision taken in `progressMeter` and the
measurement keeps running underneath.

#### The setting

`ReadingProgressPlacement`, a `String`-raw enum beside `AppTheme` in `AppSettings.swift` — the
storage pattern that file already has for a three-way picker, and there is no legacy numeric key to
preserve here the way `RetentionPolicy` had one.

Mirrored through iCloud, for the same reason `wordsPerMinute` is: where someone wants the meter is a
fact about the person, not about the device they picked the article up on. That means a new entry in
`Key.synced`, and `CloudSettingsStoreTests` asserts that list's exact length — the count moves from
10 to 11 with the key, not later.

A segmented picker in the Reading section, `settings.reading.progressPlacement`, laid out the way
the two Appearance pickers are: a `Text` above a `labelsHidden` segmented control, because a
segmented picker in a `Form` hides its own label on iOS. Three short words fit segments on a phone;
this is not the retention menu's eight-option problem.

#### Drawing the top one

`.safeAreaInset(edge: .top)`, matching the bottom bar's own construction and for the same reason
given at the top of `ArticleReaderView`: an inset is one code path on all three platforms. It lands
below the toolbar and above the web view, which is where the screenshot's box is, and it pushes the
document down by the meter's own height instead of covering the first 3pt of it.

**None of the bottom meter's geometry carries over.** The inset arithmetic there solves the glass
capsule's curve at the line's bottom edge; a full-width band has no curve to clear, so the top
variant is a plain leading-aligned fill at the container's width. Sharing a "meter" helper between
them would mean parameterising away everything they have in common, so the two spellings stay
separate and small.

The two placements are exclusive, so `reader.progress` is on exactly one element at a time — the
identifier stays unique without any extra care, and `disabled` puts it on none.

#### Tests

- `AppSettingsTests`: the default is `top`; a placement survives a relaunch; an unrecognized stored
  raw value leaves the default alone rather than crashing; the key is in `Key.synced`.
- `CloudSettingsStoreTests`: the synced-key count.
- UI: with the placement set to Disabled through the picker, no `reader.progress` element exists in
  the reader. **The negative assertion needs the document to be scrollable first**, or it passes
  vacuously on a machine where the fixture does not scroll — the enlargement dance
  `NavigationTests.testReadingProgressMeterDoesNotDisplaceTheReadersBar` already performs is what
  makes it mean anything, so it moves into `UITest` where both tests can call it.
- The default flipping to Top changes what that existing bar test is watching. It asserts the meter
  does not cover the bar's buttons, which is a claim about the *bottom* placement — so it sets the
  placement to Bottom explicitly rather than relying on a default that no longer selects it.

**Verify on the Mac specifically**, as Issue 25 did: `safeAreaInset(edge: .top)` sits under a
toolbar whose height and safe area differ on macOS, and every platform difference this project has
hit showed up there first.

**As built**, for anything that touches these files later:

- **`spacing: 0` on the top inset is not tidiness.** The default spacing is the system's, and it is
  applied whether or not the inset draws anything — so the two placements that put nothing up there
  would leave a gap under the toolbar.
- **A UI helper that opens Settings has to bring the caller back to Pane 2.** `openSettings` walks
  back to Pane 1 on a phone to reach the gear, so stopping at `closeSettings` strands the next
  `openFirstArticle` on a sidebar with no rows. `UITest.setProgressPlacement` returns through
  `openArticleList` for that reason, and any future helper of this shape should.
- **Adding a row to Settings moves where every scroll below it comes to rest**, and a lazy `Form`
  does not build the row under the one that stopped the scroll.
  `LayoutTests.testVersionIsVisibleInTheSidebarAndInSettings` asserted `exists` on the row after the
  one it scrolled to and started failing on the iPad for that reason alone. Scroll to the row you
  are asserting on, always — `exists` after a `scrollTo` on its neighbour is not a check, it is a
  coincidence.
- **`XCUIElement.frame` is `(inf, inf, 0, 0)` for this element on macOS**, the same nothing
  `app.frame` gives there. A position check is the only way to tell Top from Bottom — they draw the
  same identifier — so that assertion is fenced to iOS, and the Mac asserts presence and absence
  instead. Fence a frame comparison from the start rather than discovering it in a Mac run.
- **The Mac UI target can be run after all**, and it caught the above. It needs someone signed in
  at the machine: `Timed out while enabling automation mode` is the OS asking for a permission
  nobody is there to grant, not a dead end. Ask before writing the platform off.

---

## Test account

A dedicated FreshRSS user exists for development. Credentials and layout are in **`docs/DEV_INSTANCE.md`**, which is gitignored and untracked — verified via `git check-ignore`. Eric will disable the account and rotate the credentials once the project is done.

This is deliberately not his main account: Chunk 3 and Chunk 5 call `mark-all-as-read` for real, and those must never touch his actual read state. **All development and testing points at this account.** The real instance is only ever used for read-only visual checks.

The account covers, per that file:

- Three categories whose names carry a space, a comma and an ampersand — these are the URL-encoding fixtures for `user/-/label/<name>` in Chunk 1
- A category with no feeds in it, exercising empty-category rendering in Pane 1
- Partial-text feeds (Ars Technica, Bleeping Computer) and a full-text feed (Krebs on Security), which is what Chunk 8 needs to prove extraction actually recovers content

One known gap:

- **No favicon-less feed.** All three feeds have icons, so Pane 1's icon fallback isn't covered by live data — Eric checked and hasn't got a feed without one. Covered synthetically in Chunk 4 by `FeedIconTests` and `FaviconLoaderTests`, which are the only coverage the fallback and the bad-bytes paths get anywhere.

Category name spelling was a typo in the notes only; the FreshRSS side is correct. Fixtures still get generated from `tag/list` rather than transcribed, so the authoritative strings come from the API either way.

**The API password is the `API Key` line in that file, not the `Password` line.** `ClientLogin`
answers 401 for the latter; `.env.local` has always carried the right one. Chunk 8 lost time to
reading the file top-to-bottom.

Despite the file being gitignored, tests never hardcode credentials. The live integration suite reads `PONDSCROLL_TEST_URL`, `PONDSCROLL_TEST_USER` and `PONDSCROLL_TEST_PASSWORD` from the environment and skips cleanly when they're unset, so a fresh clone stays green and no secret can leak through a committed test file.

## Verification throughout

- Build via `BuildProject`; tests via `RunSomeTests` / `RunAllTests`.
- **`PondscrollTests` is not parallelizable** in the shared scheme. Xcode's parallel workers run the same test in more than one host process, and the live suites mutate one shared FreshRSS account — two workers toggling the same article race each other and one of them fails. `PondscrollUITests` is left parallelizable, and Chunk 10 kept it that way by seeding a fixture rather than signing in: verified running five simulator clones at once. On macOS the parallel worker is a process rather than a cloned device, so two tests there would share the one scratch defaults suite — in practice macOS UI tests run serially because there is one app instance per machine, but a future macOS test that both writes a setting and relies on it should not assume otherwise.
- From Chunk 4 on, every chunk is exercised manually against the test account on at least two platforms. Final checks before a chunk is called done can use the real account where read state isn't mutated.
- The iPad regression that motivated the project — background, foreground, rotate with an article open — gets checked at Chunk 4, Chunk 6 and Chunk 10.

## Working notes

### Changing which FreshRSS instance an install points at

Including the one that matters most: moving a development machine off the dev
account and onto the real one. **Not** Settings ▸ Change Account on its own —
see [the id-collision note in Chunk 3](#ordering) for why the cached tree can't
follow. Quit Pondscroll, then:

```
rm -rf ~/Library/Containers/Honk-Tech.Pondscroll
security delete-generic-password -s "ca.fizi.Pondscroll.freshrss" -a primary
```

The first removes the SwiftData store and the app's `UserDefaults`; the second
removes the credentials, which live in the login keychain and outlive the
container. On iOS, deleting the app does both. Relaunching gives an empty cache
and the non-dismissible sign-in sheet, and the first sync builds the tree from
nothing — which is the only state the tree is correct in.

Note that a live UI walkthrough leaves exactly this behind, by design: it
launches without `-PondscrollUITesting` so it can drive a real sync, so it
writes the real keychain and the real store. Committed tests never do.

### Everything else

- Docs and screenshots stay in `docs/`, outside `Pondscroll/`, so synchronized groups can't sweep them into the app bundle.
- One commit per chunk, so a bad chunk can be dropped without unpicking others.
- `docs/notes/progress.md` is the cross-session handoff. Read it first, append to it last.
