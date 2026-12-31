# Pondscroll — Chunk Progress

**Closed on 2026-12-31 (#132), and kept as history.** New notes go in their own file in
`docs/notes/`, indexed in [docs/README.md](../README.md).

Cross-session handoff. Read this plus [the implementation plan](02-implementationPlan.md)
before starting a chunk. Append a new entry at the bottom when a chunk lands — newest last.

---

## Chunk 0 — Foundation ✅ 2026-08-04

**Landed**

- Template scrubbed. `ContentView.swift` deleted; app entry moved to `Pondscroll/App/PondscrollApp.swift`.
- `Pondscroll/App/RootView.swift` — placeholder root rendering the Design tokens. **Chunk 4 replaces this** with the adaptive `NavigationSplitView`.
- `Pondscroll/Design/` — `Palette.swift`, `Spacing.swift`, `Typography.swift`.
- Two test targets added to `project.pbxproj` by hand: `PondscrollTests` (Swift Testing) and `PondscrollUITests` (XCUITest).
- Shared scheme committed at `Pondscroll.xcodeproj/xcshareddata/xcschemes/Pondscroll.xcscheme` so test runs don't depend on Xcode auto-generating one per clone.
- `.gitignore` expanded: `*.xcresult`, `.env*`, `*.local.*` alongside the existing `docs/DEV_INSTANCE.md`.

**Build settings changed**

| Setting | From | To |
|---|---|---|
| `SWIFT_VERSION` | 5.0 | 6.0 |
| `SUPPORTED_PLATFORMS` | `iphoneos iphonesimulator macosx xros xrsimulator` | `iphoneos iphonesimulator macosx` |
| `TARGETED_DEVICE_FAMILY` | `1,2,7` | `1,2` |
| `XROS_DEPLOYMENT_TARGET` | 26.5 | removed |
| `ENABLE_OUTGOING_NETWORK_CONNECTIONS` | absent | `YES` |

**Verified**

- Builds clean, zero warnings: iOS Simulator and macOS.
- 6 tests, 6 passed, 0 failed — on both macOS and iPad Pro 11-inch (M5) simulator.

**Notes for the next chunk**

- **`ENABLE_APP_SANDBOX = YES` was already set by the template.** Without `ENABLE_OUTGOING_NETWORK_CONNECTIONS = YES` the macOS build would have silently failed every network call in Chunk 1. It's set now via build setting, so no `.entitlements` file is needed. If networking ever fails on macOS but works on iOS, check here first.
- **`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`** is on (template default). Consequences already hit: `XCTestCase` subclasses must be declared `nonisolated` or they fail to compile against the framework's nonisolated overrides — see `PondscrollUITests/LaunchTests.swift`. Expect the same for any non-UI type; `GReaderClient` is an `actor` so it's unaffected, but DTOs and stores will likely want `nonisolated`.
- **Design token enums are marked `nonisolated`** for the same reason, so they're usable from tests and background work.
- **Folder structure is partial by design.** Only `App/` and `Design/` exist — git doesn't track empty directories, so `Networking/`, `Persistence/`, `Sync/`, `Extraction/`, `Intelligence/`, `Features/` and `Resources/` get created by the chunk that first puts a file in them. Directory names come from the plan.
- **`Assets.xcassets` stays at `Pondscroll/` root**, not under `Resources/`. Moving it gains nothing and risks the `AppIcon`/`AccentColor` lookup.
- `PondscrollUITests/LaunchTests.swift` asserts on the accessibility identifier `root.placeholder`. **Chunk 4 must update this test** when `RootView` is replaced — it will fail otherwise, which is intended.
- pbxproj object IDs for the test targets use an `AA0000...` prefix to stay clearly distinct from Xcode's generated `241582...` IDs.

---

## Chunk 1 — GReader API client ✅ 2026-08-04

**Landed** — `Pondscroll/Networking/`, no persistence and no UI.

| File | Contents |
|---|---|
| `GReaderClient.swift` | `actor GReaderClient` plus the `GReaderAPI` protocol it adopts |
| `GReaderEndpoint.swift` | URL validation, request building, `GReaderFormEncoding` |
| `GReaderDTOs.swift` | Decodable types for every endpoint |
| `StreamID.swift` | Stream constants and `ItemIdentifier` id conversion |
| `CredentialStore.swift` | `GReaderCredentials`, `CredentialStoring`, Keychain implementation |
| `GReaderError.swift` | Error enum with user-facing `LocalizedError` text |

**Verified**

- Builds clean, zero warnings: macOS and iPad Pro 11-inch (M5) simulator.
- 85 tests, 85 passed, 0 failed — on both platforms, live suite included.

**Notes for the next chunk**

- **`GReaderAPI` is the seam Chunk 3 mocks.** It's already in place, so the sync engine should depend on it rather than on `GReaderClient`. Adding a method means updating the mock too.
- **Ids are stored in long form.** `stream/items/ids` returns decimal (`1785885508354392`) and `stream/items/contents` returns long (`tag:google.com,2005:reader/item/00065840df55c158`). `allItemIDs` normalizes through `ItemIdentifier.canonical`, so everything the client hands out is long form. Chunk 2's `Article.id` must match, or the Chunk 3 diff will think every article is new on every sync.
- **FreshRSS puts article bodies in `summary`, never in `content`.** `ItemDTO.contentHTML` prefers `content` and falls back, so both work — but don't "simplify" it to read only one.
- **`mark-all-as-read` takes nanoseconds** while `newestItemTimestampUsec` is microseconds. Getting it wrong is a silent no-op. There's a test pinning it.
- **Category names are never pre-escaped.** `StreamID` holds raw names; `GReaderFormEncoding` escapes once at request-build time. `URLComponents.queryItems` cannot be used here — `&` is legal in a query so it passes through unescaped and splits `Category&3` in half.
- **Read state travels in `ItemDTO.categories`**, not as a boolean. Same for starred.
- **Client-side batching is 100 ids** for both `stream/items/contents` and `edit-tag`. Callers can pass any number.
- **Paging stops on a missing continuation**, and also if a server repeats the same cursor — that guard exists so a misbehaving server can't spin a background sync forever.

**Testing notes**

- Fixtures in `PondscrollTests/Fixtures/` were recorded from the live dev instance, then trimmed: article bodies truncated, and the auth/edit tokens in the two `.txt` fixtures replaced with obvious dummies. `contents.json`'s second item was hand-marked read so read-state decoding has coverage.
- `PondscrollTests/Support/StubURLProtocol.swift` drives the client without a network. Note `URLSession` moves POST bodies onto `httpBodyStream`, so the stub drains that rather than reading `httpBody`. Suites using it are `.serialized` — its request log is static.
- The keychain round-trip tests pass on macOS and simulator. They tolerate `errSecMissingEntitlement` in case a future target loses keychain access, rather than failing opaquely.
- Feeds with no favicon are covered by a synthetic payload in `GReaderDTOTests`, since all three dev-instance feeds have icons. Chunk 4 still needs the UI-side fallback.

**Live integration suite**

`GReaderLiveTests` runs automatically — no per-run setup, no scheme editing. It reads `.env.local` from the repo root:

```
PONDSCROLL_TEST_URL=https://rss.pickysysadmin.ca
PONDSCROLL_TEST_USER=appleReviewer
PONDSCROLL_TEST_PASSWORD=<the account's API password>
```

Until 2026-11-21 this was the `claude` account on `rss.fizi.ca`. There's one account now,
shared with App Review and the store screenshots (see "Dev server moves to
rss.pickysysadmin.ca" at the end).

That file is untracked (`.env.*` in `.gitignore`) and already exists on Eric's machine. A clone without it skips the suite instead of failing, so nobody else's checkout goes red. Real environment variables still win over the file if both are set.

The suite is located via `#filePath`, which is the only thing in a test bundle that knows where the checkout lives. Verified reading it on both macOS and the iPad simulator.

These tests are read-only. Chunk 3's will not be — keep them pointed at the dev account.

**Two dead ends, so they don't get retried:**

- Unit tests run inside the app host, which does **not** inherit the shell environment. `PONDSCROLL_TEST_URL=… xcodebuild test` looks like it works and silently skips everything.
- Scheme environment variables *do* arrive, but build-setting references (`$(PONDSCROLL_TEST_URL)`) aren't expanded there — they turn up as that literal string — and Xcode rewrites the shared scheme on its own schedule, dropping the variables. Hence the file.

---

## Chunk 2 — Persistence ✅ 2026-08-04

**Landed** — `Pondscroll/Persistence/`, plus one amendment to Chunk 1's DTOs. Still no UI.

| File | Contents |
|---|---|
| `Models.swift` | The four `@Model` types, their indexes, and `PondscrollSchema` |
| `Snapshots.swift` | `Sendable` value copies of each model, `UnreadCounts` |
| `ArticleQuery.swift` | Scope / read filter / search / sort / limit |
| `Stores.swift` | `ArticleStore` and `FeedStore` protocols |
| `DTOMapping.swift` | The only DTO → model conversion in the app |
| `SwiftDataStore.swift` | `@ModelActor` implementing both protocols |

`ItemDTO` gained `crawlTimeMsec` and a `crawledAt` accessor; `TagDTO` gained `isFolder`.

**Verified**

- Builds clean, zero warnings: macOS and iPad Pro 11-inch (M5) simulator.
- 138 tests, 138 passed, 0 failed — on both platforms, live suite included. 53 of those are new.

**Two deliberate departures from the plan**

- **The store returns snapshots, not models.** The plan sketched `articles(matching:) -> [Article]`. SwiftData models are reference types bound to the context that vended them and are not `Sendable`, so returning one across the store's actor boundary doesn't compile under Swift 6. `Snapshots.swift` holds a value copy of each model, and the protocols deal in those. Views still never touch a `ModelContext`, which was the point of the seam.
- **`Feed` carries `iconURL` as well as `iconData`.** The plan lists only the data. The GReader API only ever hands over a URL, so without storing it there'd be nothing to download from. `iconData` stays nil until Chunk 4 fetches it.

**Notes for the next chunk**

- **`upsert` never touches read state on an article already cached.** A content fetch can carry a server view of read state that predates a local tap not yet pushed, and taking its word for it silently reverts the user. Read state moves through `setRead` only — Chunk 3's reconciliation has to call it explicitly. `extractedHTML` and `aiSummary` survive a re-upsert for the same reason.
- **The diff has two halves and a method each.** `existingIDs(among:)` is the additive one — fetch bodies only for what it doesn't return. `unreadIDs()` is the subtractive one — a local id in that set but absent from the server's unread ids has been read elsewhere. Both take and return the long form.
- **Ids are normalized on the way in.** `upsert`, `setRead`, `article(id:)` and `existingIDs` all accept either form and canonicalize. Nothing downstream needs to think about it.
- **Call `replaceCategories` before `replaceFeeds`.** Both are replace-not-merge, because the server owns the tree. A folder deleted server-side disappears locally; feeds that referenced it get a fresh `categoryID` from the subscription pass that follows, so the order matters.
- **Unsubscribing a feed deletes its articles.** `replaceFeeds` cascades. Left behind they'd be unreachable from Pane 1 yet still counted.
- **`isFolder`, not `isCategory`.** FreshRSS returns per-article user labels under the same `user/-/label/…` shape as folders. `isCategory` still means "label-shaped" and Chunk 1's tests still assert on it; `isFolder` adds the `type == "folder"` check and is what `FeedCategory` is built from. The recorded `tag-list.json` has no user tags in it, so that case is covered by a synthetic payload.
- **`crawlTimeMsec` falls back to `published` when absent.** FreshRSS always sends it, so the fallback is defensive only — but it means an article from a server that omits it will prune on its publish date. If a second server ever gets supported, revisit.
- **`prune(readBefore:)` is exclusive.** An article crawled exactly on the boundary survives. Retention 0 clears every read article regardless of age.
- **`PendingOperation` exists as a model with no store protocol.** Chunk 3 owns the queue, so it adds the methods. `kind` is stored as a raw string with a computed accessor, so it stays predicable and an unknown value read back from disk yields `nil` rather than crashing the drain — `PendingOperation.snapshot` is optional for that reason.
- **No `ModelContainer` is installed in the app yet.** `PondscrollSchema.container(inMemory:)` is the one place the model list lives; Chunk 4 wires a real one into `PondscrollApp`.
- **Search filters in memory, not in the predicate.** SwiftData's support for case- and diacritic-insensitive string matching in predicates is uneven across releases, and body text has no index a predicate could use anyway. Pane 2's search is always scoped, so the candidate set is small. The `limit` is applied after search for the same reason — capping the fetch first would drop matches that sort late.
- **Sorting is on `publishedAt` in both directions**, deliberately. Ordering rows by `crawledAt` under headers grouped by publish date would file articles under the wrong header.
- **Every `@Model` class is `nonisolated`.** Same `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` consequence Chunk 0 flagged — without it the models are pinned to the main actor and unreachable from the `@ModelActor` store.
- `#Unique` and `#Index` are used rather than `@Attribute(.unique)`. Note that `#Unique` is incompatible with a CloudKit-backed container; that's fine here, because iCloud is settings-only through `NSUbiquitousKeyValueStore` and the article cache never syncs.

**Testing notes**

- `PondscrollTests/Support/PersistenceSupport.swift` builds test DTOs by encoding a dictionary and decoding it, rather than through a memberwise initializer. `ItemDTO` and `SubscriptionDTO` only have `Decodable` inits, and routing test payloads down the same path a server response takes means a decoding rule can't be right for the fixtures and wrong for the tests.
- `TestDate` pins everything to a fixed instant, so no pruning test depends on the wall clock.
- Store tests build an in-memory container per test via `makeTestStore()`. They're not `.serialized` — each has its own container, so there's no shared state to order.
- The two recorded fixtures get exercised through the mapping as well as the decoder: `tag-list.json` produces its four folders, `subscription-list.json` its three feeds with categories attached.

---

## Chunk 3 — Sync engine ✅ 2026-08-04

**Landed** — `Pondscroll/Sync/`, plus amendments to Chunk 1's client and Chunk 2's seam. Still no UI.

| File | Contents |
|---|---|
| `SyncEngine.swift` | `SyncReport` and the `actor SyncEngine` that produces it |
| `PendingOperationQueue.swift` | `PushReport`, local-write-then-enqueue, and the drain |
| `CachePruner.swift` | Retention in days over `ArticleStore.prune(readBefore:)` |

Networking gained `ItemIDList`, a `maxUnreadIDs` ceiling, `r=n`, and a wider token-refresh
trigger. Persistence gained `unreadIDs(inScope:)`, `newestCrawledAt(inScope:)` and the
`PendingOperationStore` protocol, all implemented on `SwiftDataStore`.

**Verified**

- Builds clean, zero warnings: macOS and iPad Pro 11-inch (M5) simulator.
- 168 tests, 168 passed, 0 failed — on both platforms, live suites included. 30 of those are new.
- A real sync against `rss.fizi.ca`: 4 categories, 3 feeds, 45 unread ids, 45 bodies fetched,
  local unread 45, nothing marked read or unread. Account left exactly as found.

**The edit-token question, answered**

This was open research, so here is what the dev instance actually does. BazQux's 30-minute
expiring token with an `x-reader-google-bad-token` header describes Google Reader and BazQux,
**not FreshRSS**:

- **FreshRSS's edit token doesn't expire.** It's derived from the account, not a session —
  byte-identical on re-fetch and after a fresh `ClientLogin`. (It also arrives padded with a
  run of `Z`s, which is cosmetic but startling the first time.)
- **A wrong token is a 401**, carrying `google-bad-token: true`. Not `x-reader-google-bad-token`,
  and not a 400 or 403.
- **That header means nothing on its own.** FreshRSS attaches it to *every* 401, including a
  plain `GET` with no `Authorization` header at all. Don't build a check that keys off it alone.
- **FreshRSS doesn't enforce the token.** `edit-tag` with `T` missing or empty returns 200 and
  applies the mutation. We keep sending it because other GReader servers do enforce it.

So Chunk 1's 401 path already handled FreshRSS correctly and nothing was broken. The trigger was
widened defensively anyway: a 400 or 403 carrying either header spelling now refreshes and
retries once. A plain 403 stays a plain failure, and there's a test pinning both.

**Three things that came out different from the plan**

- **Reconciliation runs in both directions, not one.** The plan spelled out read-by-absence.
  Its mirror — an article the server lists as unread that this device has read — needs the same
  treatment, or an article marked unread on another device never comes back: it's already
  cached, so no body fetch touches it, and `upsert` wouldn't change read state if one did. That
  is precisely the case BazQux cites against `ot`, so leaving it out would have given back the
  correctness the id-diff was chosen for. Folded into the plan.
- **A truncated pull must not mark anything read by absence.** With `r=n` the ids past the
  ceiling are the *oldest* unread, so reading their absence as "read on the server" would mark
  read everything the user hasn't got to yet. The absence pass is skipped entirely when
  `isTruncated`; the presence pass still runs, since it only acts on ids the server listed.
  Also folded in.
- **`allItemIDs` returns `ItemIDList`, not `[String]`.** A bare array can't say whether it's the
  whole stream or the first 25 000, and that distinction decides the above. Chunk 1's live test
  and three client tests were updated.

**Notes for the next chunk**

- **Nothing is wired into the app.** `SyncEngine`, `PendingOperationQueue` and `CachePruner`
  exist and are tested but nothing constructs them, the same way no `ModelContainer` is
  installed. All four go together in Chunk 4, hanging off one `SwiftDataStore` — it now conforms
  to `ArticleStore`, `FeedStore` **and** `PendingOperationStore`.
- **Never call `ArticleStore.setRead` from the UI.** It writes locally without queueing a push,
  so the next sync's absence pass reverts it. Read-state changes go through
  `PendingOperationQueue`; that's what the seam is for.
- **`markAllAsRead` has no default date any more.** The old `olderThan: Date = .now` was a
  loaded gun — `.now` also marks read whatever the server ingested between the tap and the
  request landing. The cutoff comes from `newestCrawledAt(inScope:)`.
- **`markAllRead(in:)` takes a Scope, not an `ArticleQuery`.** The server call can't honour a
  search filter or a row limit, so the local half mustn't either, or the two disagree about
  which articles were marked. It returns nil when the scope has nothing unread — a good moment
  for Pane 2 to skip its confirmation dialog.
- **Enqueue coalesces on `targetID`.** Toggling one article three times leaves one operation,
  not three. `markAllRead` has no target and is never coalesced.
- **The drain stops at the first failure rather than skipping past it.** Mark-all-as-read
  followed by un-reading one article means something different from the reverse, and the server
  can't reconstruct the intent. Batching likewise never reorders across a kind boundary.
- **Push failures are reported, not thrown.** Offline is the normal state for a reader; the pull
  still runs. `SyncReport.pushFailure` and `pendingOperations` are what a UI error state reads.
  A *pull* failure does throw.
- **`unread-count` is still never called from the sync path.** It's in the client and has no
  consumer, which is correct.
- **Chunk 5's deferred read-backfill question is still deferred.** Nothing here changed it.

**Testing notes**

- `PondscrollTests/Support/MockGReaderAPI.swift` is a locked class rather than an actor, so a
  test can configure it and read its call log synchronously — `await mock.setTags(…)` on every
  line buries what the test is about. Its `Call` enum is `Equatable` and ordering assertions
  (push before pull, categories before feeds) read straight off the log.
- The sync tests use the real `SwiftDataStore`, not a fake. Most of what they check is how the
  engine and the store divide the work, and a fake store would let a mistake about that pass.
- `SyncLiveTests` is the plan's "temporary debug command that runs a real sync and prints
  resulting counts", as a test — there's no executable target to hang a command off, and a test
  already has the credential handling solved. `xcodebuild` only forwards the `print` when the
  test target isn't parallelized; Xcode's console always shows it.
- **`PondscrollTests` is no longer parallelizable in the shared scheme.** Xcode's parallel
  workers ran the same test in two host processes, and both of them raced to toggle the same
  article on the shared dev account — `markReadRoundTrips` failed in one worker and passed in
  the other while `xcodebuild` still exited 0. `PondscrollUITests` is left parallelizable. The
  whole unit suite runs in about 1.5 seconds either way.
- `#require` can't wrap a call to `firstIndex(where:)` or `lastIndex(where:)`: the macro's
  expansion resolves the throwing overload and then complains the call isn't marked `try`.
  Compute the index into a local first.
- A ceiling test needs fixtures with *changing* continuations. Pointing every page at
  `ids-page1` trips the repeated-continuation guard before the ceiling, and the test passes for
  the wrong reason.

---

## Chunk 4 — Shell and Pane 1 ✅ 2026-08-04

**Landed** — the first visible app. `Pondscroll/App/` rebuilt, `Pondscroll/Features/` created,
plus one file in `Networking/`.

| File | Contents |
|---|---|
| `App/AppEnvironment.swift` | `SyncState` and the `@Observable` object that owns the container, the store and all three sync objects |
| `App/RootView.swift` | The adaptive `NavigationSplitView`, replacing Chunk 0's placeholder |
| `App/PondscrollApp.swift` | Builds `AppEnvironment` once and hands it down |
| `Features/Feeds/SidebarModel.swift` | Pane 1's tree and counts, assembled from the store protocols |
| `Features/Feeds/FeedSidebarView.swift` | Pane 1, plus `SyncStatusText` |
| `Features/Feeds/FeedIconView.swift` | `FeedIcon.resolve` and the favicon view with its fallback |
| `Features/Settings/AccountView.swift` | Account entry — Chunk 7's account section, brought forward |
| `Features/Settings/ServerAddress.swift` | Typed address → URL, or why not |
| `Features/Articles/ArticleListPlaceholderView.swift` | Scaffolding for Panes 2 and 3, replaced by Chunks 5 and 6 |
| `Networking/FaviconLoader.swift` | Downloads favicons and caches them through `FeedStore` |

**Verified**

- Builds clean, zero warnings: macOS, iPad Pro 11-inch (M5) and iPhone 17 Pro.
- 206 unit tests + 3 UI tests, all passing on all three. 38 unit tests are new.
- Live against `rss.fizi.ca` on all three platforms: sign in, sync, 4 categories, 3 feeds,
  45 unread — sidebar total 45, Category 1 30 (Ars 20 + Krebs 10), Category,2 15,
  Category&3 0, Uncategorized 0. Favicons downloaded for all three feeds. Disclosure
  collapse/expand round-tripped. Nothing marked read or unread; the account was left as found.
- The iPad case that motivated the project: article open, app backgrounded, foregrounded,
  rotated. Frames went 834×1210 → 1210×834 → 834×1210 with the reader filling the full
  landscape width and the sidebar still 280pt beside it. No squish. Same walk on iPhone
  (402×874 ↔ 874×402).

**`@Query` call sites introduced: none.** The sidebar goes entirely through `FeedStore` and
`ArticleStore`, and `SidebarModel.swift` has no SwiftData import at all. The cost is that
reloads are explicit rather than observed — `load()` runs after a sync, after a favicon lands
and after a disclosure toggle.

**Account entry was brought forward from Chunk 7**

Chunk 4 is the first chunk that runs the app, and the Keychain is empty on a fresh install.
Without somewhere to type credentials there is no way to point the app at the dev instance at
all, so `AccountView` and `ServerAddress` exist now. Chunk 7 keeps that section and builds
appearance, cache, services, AI and iCloud around it — see the plan.

**Three defects the manual verification found, all fixed**

- **iPhone launched into Pane 2.** A collapsed `NavigationSplitView` shows whichever column
  the selection points at, and the launch selection was `.all` so Pane 1 sat one back-tap
  behind. `preferredCompactColumn` does **not** override this — it was tried first, both as an
  initial `@State` value and re-asserted after the first layout pass, and lost to the selection
  both times. The fix is a nil launch selection: iPhone starts on Pane 1 with nothing pushed,
  and the detail column falls back to `.all` so iPad and Mac aren't empty either. One code
  path, no size-class branch. The only cost is no highlighted sidebar row until the first tap.
- **The disclosure chevron was unreachable.** A selectable `List` row merges its whole subtree
  into one accessibility element, so the row took the chevron button's identifier *and* its
  label — VoiceOver announced "Collapse Category 1" for the row and offered no way to collapse
  anything. `.accessibilityElement(children: .contain)` on the row keeps the button addressable.
  Feed and category rows now also carry an explicit combined label: "Ars Technica, 20 unread".
- **Unread counts truncated to "…"** in a narrow sidebar, because the title had layout priority.
  The count is `.fixedSize()` now; the feed name shortens instead, which is the right trade.

**Notes for the next chunk**

- **`AppEnvironment` is the only place the sync objects are built.** One `ModelContainer`, one
  `SwiftDataStore` over it, and `SyncEngine`, `PendingOperationQueue`, `CachePruner` and
  `FaviconLoader` all hanging off that store. Chunk 5 should reach for `environment.queue`, not
  build its own.
- **The container is deliberately *not* installed via `.modelContainer(_:)`.** Nothing reads a
  `ModelContext` from the SwiftUI environment; putting it there would only offer a way around
  the seam.
- **`AppEnvironment` forces an in-memory container when `XCTestCase` is loadable.** The unit
  tests run inside the app host, so `@main` runs first and builds an environment nothing asked
  for — against a container the XCTest device sandbox can't create, which cost a page of
  CoreData log per run. UI tests use the `-PondscrollUITesting` launch argument instead, which
  also suppresses the automatic launch sync so a UI run can't touch the dev account.
- **Chunk 4 changes no read state anywhere.** The reader placeholder doesn't mark read on open —
  that's Chunk 6's, and it goes through `PendingOperationQueue`. `ArticleStore.setRead` is still
  called from nothing but the sync engine.
- **`CachePruner` is constructed with the default 30 days.** Chunk 7's slider replaces the
  argument in `AppEnvironment.init`, nothing else.
- **`lastSyncedAt` lives in `UserDefaults`, not the iCloud key-value store.** It's a per-device
  fact; two devices syncing at different times isn't a conflict to resolve.
- **`FaviconLoader` remembers failures for the process lifetime.** "No bytes" is also the state
  of an icon nobody has tried yet, so without that a 404 would be re-requested on every refresh
  forever. A user-initiated refresh clears the list; an automatic one doesn't.
- **Favicon bytes are sniffed before caching.** A favicon URL that 404s into a themed error page
  still answers 200, and caching that body would leave the feed both permanently iconless and
  permanently considered fetched.
- **Palette.sidebarBackground goes unused, on purpose.** The system sidebar material *is* Liquid
  Glass on iOS 26 and macOS 26; painting over it opts the chrome out. `glassEffect(_:in:)` is
  used explicitly on the sync banner.
- **On macOS the settings gear lands in the detail column's toolbar region**, not over the
  sidebar, because `ToolbarItem(placement: .navigation)` resolves into the unified window
  toolbar. Left alone here — the idiomatic macOS answer is a `Settings` scene on ⌘, and that's
  folded into Chunk 7.
- **AppKit reports an empty accessibility label for a `Text` in a `List` row** even with an
  explicit `.accessibilityLabel`. The host and sync-status lines render correctly on macOS;
  they just can't be asserted on by label there. Don't write a Chunk 10 UI test that depends on
  it.

**Testing notes**

- The feed with no favicon and the bytes that aren't an image are both synthetic — the dev
  instance has no favicon-less feed, so `FeedIconTests` and `FaviconLoaderTests` are the only
  coverage those paths get.
- `FeedIconTests` and `FaviconLoaderTests` are `nonisolated` suites. `SWIFT_DEFAULT_ACTOR_ISOLATION
  = MainActor` otherwise pins a `static let` fixture to the main actor and it can't be read from
  the `@Sendable` closure `StubURLProtocol.install` takes.
- **The manual verification ran as a temporary XCUITest and was then deleted.** It isn't
  committed: it signs into the shared dev account, and `PondscrollUITests` is parallelizable —
  exactly the hazard that made `PondscrollTests` serial in Chunk 3. The recipe, if it's wanted
  again: `xcodebuild` forwards host environment variables prefixed `TEST_RUNNER_` into the
  runner process with the prefix stripped, so `TEST_RUNNER_PONDSCROLL_TEST_URL=…` reaches
  `ProcessInfo.processInfo.environment["PONDSCROLL_TEST_URL"]` inside a UI test. `#filePath`
  does **not** work there — the UI test bundle runs on the simulator, where the repo doesn't
  exist. Frame assertions beat screenshots for the rotation case: an XCUITest screenshot of a
  landscape device is captured unrotated with black margins and reads like a layout bug when
  nothing is wrong.
- Verification left the dev account's credentials in the Keychain of both simulators and the
  Mac login keychain. Expected, and harmless — it's the dev account.

---

## Chunk 5 — Pane 2 article list ✅ 2026-08-05

**Landed** — the first chunk that changes read state for real.

| File | Contents |
|---|---|
| `Features/Articles/ArticleGroup.swift` | `ArticleGroup` and the pure `ArticleGrouping` day-splitting and header wording |
| `Features/Articles/ArticleListModel.swift` | Pane 2's query, its sticky article, and the only user-driven read-state changes in the app |
| `Features/Articles/ArticleListView.swift` | Pane 2 — header, search field, date-grouped rows, swipe, floating bottom bar |
| `Features/Articles/ArticleReaderPlaceholderView.swift` | Chunk 4's reader placeholder, moved unchanged. **Chunk 6 replaces it** |

`ArticleListPlaceholderView.swift` is deleted. `AppEnvironment` gained `articleList`; `RootView`
gained the detail column's `NavigationStack` path.

**Verified**

- Builds clean, zero warnings: macOS, iPad Pro 11-inch (M5) and iPhone 17 Pro.
- macOS 239 unit + 5 UI tests, all passing. iPad and iPhone 233 unit + 5 UI, all passing.
  38 unit tests are new. (The unit count differs by platform for the same reason it always has —
  the Keychain and image-decoder suites are conditional.)
- Live against `rss.fizi.ca` on the iPad simulator, driven as a temporary XCUITest:
  - Sidebar as Chunk 4 left it: 45 unread, Category 1 30 (Ars 20 + Krebs 10), Category,2 15,
    Category&3 0, Uncategorized 0.
  - Date headers rendered `THURSDAY, JULY 30, 2026`, `TUESDAY, JULY 21, 2026`, … in publish
    order, with rows reading `BleepingComputer, 16:39, <title>, unread`.
  - **Sticky read, end to end.** Opened an article, went back, marked it read by swipe: the row
    stayed listed under the Unread filter with its label now reading `read`, and the count
    dropped 15 → 14. Opening a *different* article dropped it out, as specified.
  - Marking it unread again restored it, and a refresh confirmed the server agreed — the queued
    push went through and the pull did not revert it.
  - **Mark-all-as-read is scoped and ignores search.** With the search field narrowing Krebs to
    5 visible rows, the confirmation read "Mark 9 as Read" and all 9 unread articles in the feed
    were marked. Total went 45 → 35, Krebs 10 → 0, Ars stayed 20 and BleepingComputer stayed 15.
    The button then disabled itself.
- **The dev account was restored**, and re-checked against `unread-count`: 45 unread, Ars 20,
  Krebs 10, BleepingComputer 15 — exactly as Chunk 4 left it. The BleepingComputer article used
  for the sticky test was restored through the app itself; the 10 Krebs articles the
  mark-all-as-read check consumed were marked unread again with a direct `edit-tag` call.

**The read-backfill question, answered: no backfill**

Chunk 3 deferred it and Chunk 4 didn't touch it. Settled now, and folded into the plan's decision
table so it can't be relitigated.

The deciding argument is retention rather than effort. `CachePruner` deletes read articles older
than the retention setting (0–30 days, default 30), so a backfill reaching further back than
retention is deleted by the very next prune — it would buy a temporarily fuller `all` view and
nothing else. A backfill shallower than retention fills a window that ordinary use fills anyway:
after 30 days of running Pondscroll every article read in that window is already cached. What's
left is "articles read before install", a gap that shrinks to nothing on its own.

So the `all` filter means "everything Pondscroll has seen", not "everything the server has". That
also means `ot` now has no defensible use anywhere in the app — Chunk 3's carve-out for it is
closed.

**`@Query` call sites introduced: none.** `ArticleListModel` has no SwiftData import and goes
through `ArticleStore` and `PendingOperationQueue` only. Reloads are explicit: scope change,
filter change, keystroke, sync, read-state change, and foregrounding.

**Three defects the verification found, all fixed**

- **The empty state hid the bottom bar.** `.overlay` was applied after `.safeAreaInset`, so the
  `ContentUnavailableView` covered the bar — and took it out of the accessibility tree entirely,
  which is how the UI test found it. Overlay first, inset second.
- **All three bar buttons reported the same accessibility identifier.** An
  `.accessibilityIdentifier` on the bar's `HStack` propagates *down* and overwrites every
  descendant's, so `articles.bar.markAllRead` and the rest were all reported as `articles.bar`
  and none could be addressed. This is the exact opposite of Chunk 4's finding, where a
  selectable `List` row absorbed a nested button's identifier upward. Identify leaves, never
  containers.
- **A test asserting on row order was asserting on nothing.** Two articles seeded with the same
  `publishedAt` have no defined order, so `groups.first?.articles.first` picked an arbitrary one
  and a sticky-read test passed for the wrong reason. Tests look rows up by id now.

**Notes for the next chunk**

- **Chunk 6 needs no list-side change for sticky read.** `ArticleListModel.open(_:)` fires on
  every push onto the detail stack, so the article is already sticky before the reader has
  rendered. Adding mark-read-on-open is the whole job; the row stays visible and highlighted by
  itself. Verified by marking read via swipe, which is the same code path.
- **`RootView` owns the detail column's `path`.** Pane 2 takes the binding and *watches* it —
  `.onChange(of: path)` is how it learns which article was opened and when to re-read the cache.
  Chunk 6's X button and left-edge swipe both pop that same path; there's nothing else to build.
- **The bottom bar is a `.safeAreaInset(edge: .bottom)`, not a toolbar.**
  `ToolbarItemPlacement.bottomBar` behaves differently across the three platforms; a floating
  glass capsule in a safe-area inset is one code path everywhere. Pane 3's bar should match.
- **`ArticleListModel.load()` carries a load token.** Every keystroke starts a fetch, the store
  is an actor, and completions don't necessarily arrive in the order they were started — without
  the token a stale result can overwrite a newer one. Any future async load on a view model that
  a keystroke can retrigger needs the same guard.
- **The row limit is 500, applied after search.** Nothing in the app pages past it yet. If a
  cache ever gets big enough for that to bite, the fix is a paging fetch, not a bigger number.
- **Search text survives a scope change**, deliberately: the field is a filter over whatever's
  selected, not per-selection state. Mark-all-as-read ignores it either way, and the confirmation
  dialog says so out loud.
- **The `.all` scope's Pane 2 title is "Unread"**, matching the sidebar row it comes from, even
  under the `all` read filter. It's the name of the selection, not a description of the contents.
- **Nothing calls `ArticleStore.setRead` but the sync engine.** Still true after this chunk, and
  it's the invariant worth checking first if read state ever starts reverting.
- **`edit-tag` can apply partially and still answer `200 OK`.** Restoring the dev account, one
  POST carrying ten `i=` parameters came back `OK` having applied nine of them; the tenth took
  effect when retried on its own. Observed once, outside the app, so it isn't pinned by a test —
  but it's worth knowing that the push half can't be trusted to be all-or-nothing on the strength
  of its status alone. The id-diff design already absorbs this: the next pull's reconciliation
  sees the server's actual read state and re-applies the difference in whichever direction it
  went. That is a decent argument against ever "optimising" reconciliation into trusting the
  push.

**Testing notes**

- `ArticleGroupTests` pins a UTC gregorian calendar with an `en_US` locale, because it asserts the
  header wording exactly. The midnight test holds the article's day fixed and moves `now` across
  the boundary — the reason `ArticleGrouping.title` takes `now` as a parameter at all.
- Live data never produced a `TODAY` or `YESTERDAY` header: the dev instance's newest article is
  from late July. Those two branches are covered by unit tests only.
- **`XCUIElement.swipeRight()` reveals a swipe action, it doesn't perform it**, even with
  `allowsFullSwipe: true` — the synthesized gesture is too slow for a full swipe. The first
  verification pass swiped, saw nothing change, and concluded sticky read worked when the row was
  simply still unread. Tap the revealed button by label (`app.buttons["Read"]`).
- **`xcodebuild` swallows a UI test's `print` output** because `PondscrollUITests` is
  parallelized. `-parallel-testing-enabled NO` on the command line gets it back without touching
  the shared scheme, which is what the live walkthrough used.
- The two new committed UI tests (`testArticleListShowsItsBottomBar`,
  `testSearchButtonRevealsAReachableField`) launch with `-PondscrollUITesting`, so they run
  against an empty in-memory cache with no account and touch neither the network nor the dev
  account. Safe in a parallelized target.
- **The live walkthrough ran as a temporary XCUITest and was then deleted**, same as Chunk 4's.
  It signs into the shared dev account and mutates read state, which is exactly what must not be
  committed to a parallelizable target.
- `PondscrollTests` is still non-parallelizable in the shared scheme, deliberately. Unchanged.

---

## Chunk 6 — Pane 3 reader ✅ 2026-08-05

**Landed** — the reader, and the first piece of Chunk 7's settings layer.

| File | Contents |
|---|---|
| `Features/Articles/ReaderDocument.swift` | `ReaderFontFamily`, `ReaderTypography`, and the pure HTML/CSS/restyle-script builder |
| `Features/Articles/ArticleWebView.swift` | One `WKWebView` wrapper for UIKit and AppKit |
| `Features/Articles/ArticleReaderModel.swift` | Loads one article, marks it read through the queue, resolves "next" |
| `Features/Articles/ArticleReaderView.swift` | Pane 3 — header, body, floating bottom bar, typography popover |
| `Features/Articles/InteractivePopGesture.swift` | iOS-only shim that gives the left-edge swipe back |
| `Features/Settings/ReaderSettings.swift` | `SettingsStoring`, its `UserDefaults` conformance, and `ReaderSettings` |

`ArticleReaderPlaceholderView.swift` is deleted. `AppEnvironment` gained `reader` and `settings`;
`Typography` gained three reader header roles.

**Verified**

- Builds clean, zero warnings: macOS, iPad Pro 11-inch (M5) and iPhone 17 Pro.
- 255 unit + 5 UI tests pass on all three: macOS, iPad and iPhone. 16 unit tests are new.
- Live against `rss.fizi.ca` on both simulators **and on macOS**, driven as a temporary XCUITest:
  - Header renders real data: `August 4, 2026 at 16:39` / title / `Lawrence Abrams · BleepingComputer`.
  - **Marks read on open.** The bar's dot flipped to "Mark as unread" on every article opened.
  - **Next walks Pane 2's order.** Ars 13:34 → BleepingComputer 12:03 under the `all` scope,
    i.e. across a feed boundary and in the list's order, not the store's.
  - **Sticky read follows the reader.** After open → next → X, the row still listed and reading
    `…, read` was the *second* article; the first had been read and superseded, so it dropped out
    of the Unread filter. That is the specified behaviour, and it only holds because the reader
    calls `ArticleListModel.open(_:)` on each move.
  - **Typography applies live and persists.** 17 → 21 pt with the rendered paragraph growing
    127 → 187 pt (iPad) and 101 → 155 pt (iPhone) **without a reload**, then 21 pt and Serif
    still set after a terminate-and-relaunch. Reset put it back.
  - **X and the left-edge swipe both pop.** Swipe verified on both simulators after the shim.
  - **The iPad regression, second check.** With a real article open: 834×1210 → background →
    foreground → rotate → 1210×834 → back to 834×1210, reader and web view still present at each
    step. iPhone 402×874 ↔ 874×402. Frames, not screenshots.
  - **macOS, after the layout fix below:** header, body and all four bar buttons inside the
    window and hittable; open marked read; next moved to the following article (sticky row came
    back as the *second* article, first dropped out); X returned to Pane 2; the rendered
    paragraph grew 143 → 205 pt on a font-size change with no reload. Persistence was read at
    the source afterwards — `ca.fizi.Pondscroll.reader.fontSize = 21`,
    `…fontFamily = serif` in the app's defaults, restored to unset when the check was done.
- **The dev account was restored, twice.** Verification read 29 articles before the macOS pass
  and 34 by the end of it; each set was marked unread again, one `edit-tag` per id. Final check:
  51 items in the reading list, 51 unread — Ars 22, Krebs 10, BleepingComputer 19. Chunk 5 left
  45/45; the extra six are articles the feeds published since.

**Where the typography settings live — decided with Eric**

Chunk 7 owns Settings, but the reader needs persistence now. Same call Chunk 4 made with
`AccountView`. The alternative considered was `@AppStorage` in the reader view, which is cheaper
today and wrong by Chunk 7: the appearance section, its reset row and the iCloud mirror all need a
single owner, and view-local storage isn't injectable so the tests would have to write the real
`UserDefaults` from inside a test host that shares one domain with everything else.

So `ReaderSettings` exists now, behind a `SettingsStoring` protocol with a `UserDefaults`
conformance. Chunk 7 keeps the type, adds its remaining keys, and swaps in an
`NSUbiquitousKeyValueStore` conformance under the iCloud toggle — the reader doesn't change for
any of it. Folded into the plan's Chunk 7 section.

**`@Query` call sites introduced: none.** The reader reads one article through
`ArticleStore.article(id:)`, which already answers exactly that question, and writes read state
only through `PendingOperationQueue`.

**What a blocked permission prompt looks like from a shell**

Worth writing down, because half a chunk was spent deciding it wasn't a code problem. macOS test
runs from `xcodebuild` first failed with *"The test runner failed to initialize for UI testing.
(Underlying Error: Timed out while enabling automation mode.)"*, and then the unit-test host began
hanging after launch with *"Unable to obtain a task name port right"*. Both are the same cause: a
macOS permission prompt waiting for an answer nobody was awake to give. Once it was allowed, all
three targets ran green from the same shell with no code change.

Two things that were *not* the cause, checked at the time: the reader (the UI-test failure
reproduced on unmodified Chunk 5 code) and the build (clean throughout). If this comes back, look
for a system dialog before looking at Pondscroll.

**Four defects the verification found, all fixed**

- **`.fixedSize` on the headline pushed the whole reader out of the macOS window.** The header sat
  above the top of the window and the bottom bar 80–500pt below it — every button present in the
  accessibility tree, none of them clickable, and the article body scrolled where the header should
  have been. A screenshot taken from inside the test (`XCUIScreen.main.screenshot()`, written to
  the runner's temp directory) is what confirmed it was real and not an accessibility-frame
  artefact. The cause was `.fixedSize(horizontal: false, vertical: true)` on the title `Text`,
  which asks for the ideal height at an unspecified width; AppKit answered with something tall
  enough to inflate the reader, the detail column and the window's content in turn. `.lineLimit(4)`
  instead, and everything lands inside the window. iOS absorbed the same modifier without a mark,
  which is why five live iOS passes never saw it.
  **Two wrong turns on the way, both reverted:** the web view was the obvious suspect, so it
  briefly got a `sizeThatFits` returning the proposal — which made things *worse*, because an
  unbounded proposal comes back unbounded and the layout then grows every pass — and then a
  container `NSView` to decouple its sizing, which changed nothing. Bisecting the view down to
  `Color.red` plus the bar (which landed correctly) and building back up is what found it. Reach
  for the bisect sooner.
- **Hiding the back button killed the left-edge swipe.** The plan asks for an X button *and* the
  swipe; `navigationBarBackButtonHidden(true)` gives you the first at the cost of the second,
  because UIKit ties `interactivePopGestureRecognizer` to the back button's presence. Proved by
  A/B rather than assumed — the identical synthesized swipe pops with the button visible and does
  nothing with it hidden, so this is not the Chunk 5 "the gesture is too slow" trap.
  `InteractivePopGestureEnabler` re-enables the recognizer and gives it a delegate that allows the
  gesture only when there is more than one view controller on the stack. Replacing the delegate
  with nil instead would let a swipe fire on the root and wedge the navigation bar.
- **A toolbar button's identifier matches twice.** `reader.close` resolves to two elements — the
  button and its image — so `app.descendants(matching: .any)["reader.close"]` throws *"Multiple
  matching elements found"*. Bottom-bar buttons don't do this; toolbar ones do.
  `app.buttons["reader.close"].firstMatch` is the reliable form. Neither Chunk 4's finding
  (a `List` row absorbs a child's identifier) nor Chunk 5's (a container overwrites its
  descendants') covers this one.
- **A test asserted the wrong half of sticky read.** The first pass expected both opened articles
  to still be listed. Only the last one is sticky; the earlier one is read and unpinned, so it
  drops out of the Unread filter — which is the design, and the assertion was wrong rather than
  the app. Worth knowing before Chunk 10 writes the permanent version.

**Notes for the next chunk**

- **`ReaderSettings` is Chunk 7's to grow into**, not to replace. `SettingsStoring` has
  `double`/`string` accessors that return nil for an unwritten key, which is the distinction
  `UserDefaults.double(forKey:)` loses and `NSUbiquitousKeyValueStore` will need too.
- **Theme is deliberately not a `ReaderSettings` key.** The reader's CSS follows
  `\.colorScheme` from the SwiftUI environment, so Chunk 7's theme picker is one
  `.preferredColorScheme` on `RootView` and the web view follows with no reader-side change.
- **`ReaderDocument.html` and `ReaderDocument.styleScript` must set the same CSS custom
  properties.** A test pins that they do. If they drift, a font change silently stops applying to
  whichever property the script forgot — and only in an already-loaded article.
- **`ArticleWebView` reloads on `documentID`, never on `html`.** `html` changes with the font
  size, and reloading for that drops the scroll position and re-requests every image. Chunk 8's
  original/extracted toggle is a *second value* for `documentID` — that is how it gets its reload.
- **The full-text button is `reader.bar.fullText`, present and disabled.** Chunk 8 enables it;
  the bar doesn't change shape.
- **The reader's web view is `.nonPersistent()`.** Feed bodies pull images from third-party
  hosts and nothing they set needs to outlive the read. Chunk 8's extraction web view should
  match, which the plan already says.
- **Link taps leave the app** rather than navigating inside the reader, including `target=_blank`
  (`targetFrame == nil`). The delegate uses the `async` `decidePolicyFor` form: WebKit annotates
  the completion-handler block `WK_SWIFT_UI_ACTOR`, and a signature that doesn't match exactly is
  silently never called rather than failing to compile.
- **Don't give the reader's header `.fixedSize` vertically** — or anything else in the detail
  column that asks for an ideal height at an unspecified width. See the defect above; it is
  invisible on iOS and breaks the whole screen on macOS.
- **The header is native SwiftUI, not injected into the document.** Its text is then a real
  accessibility element on all three platforms, which is what makes `reader.title` assertable.
  The cost is that it doesn't scroll away with the body — a Chunk 10 polish candidate, not a bug.
- **Nothing calls `ArticleStore.setRead` but the sync engine.** Still true after the chunk that
  marks read on open.

**Testing notes**

- **A `WKWebView` cannot be driven from these unit tests.** An offscreen load in the app host
  never completes — the host's run loop isn't spinning the way WebKit's IPC needs — and a test
  that awaits `didFinish` hangs forever rather than failing. A first attempt at pinning the CSS
  against a real WebKit was abandoned for this; `ReaderDocumentTests` pins the strings, and the
  rendered result is checked in the live UI walkthrough by watching a paragraph's frame grow.
- `InMemorySettingsStore` in `PondscrollTests/Support/SettingsSupport.swift` exists because the
  unit tests run inside the app host, which shares one `UserDefaults` domain with every other run
  — a suite writing the real defaults would leak a font size into the next launch of the app.
- `ReaderSettingsTests` checks a relaunch by building a second `ReaderSettings` over the same
  storage, which is exactly what the next launch does.
- **The live walkthrough ran as a temporary XCUITest and was then deleted**, same as Chunks 4 and
  5. So was a temporary `TempRestoreTests` in the unit target, which is what marked the 29
  articles unread again — one id per request, because Chunk 5 saw a ten-id `edit-tag` answer 200
  having applied nine.
- The `-parallel-testing-enabled NO` flag is still what gets a UI test's `print` output out of
  `xcodebuild`, and `TEST_RUNNER_`-prefixed environment variables are still how credentials reach
  the runner.
- A simulator that has just had a build installed answers the next launch with *"Application
  failed preflight checks … Busy"*. It is transient; re-run.

---

## Chunk 7 — Settings ✅ 2026-08-05

**Landed** — the Settings screen, the rest of the settings layer under it, and the iCloud mirror
(built, unit-tested, and unprovisionable on this developer account — see below).

| File | Contents |
|---|---|
| `Features/Settings/SettingsView.swift` | The screen: account, appearance, cache, full text, services, summaries, iCloud — plus `SettingsSheet`, the iOS presentation |
| `Features/Settings/CloudSettingsStore.swift` | `KeyValueStoring`, `UbiquitousKeyValueStore`, `KeyValueSettingsStore`, `CloudSettingsSyncing`, `CloudBackedSettingsStore` |
| `Features/Settings/ReaderSettings.swift` | Grown, not replaced: theme, retention, per-service URL + toggle, AI prompt, iCloud flag, `reloadFromStorage()` |
| `Pondscroll.entitlements` | Written, then unreferenced. Kept as the one-line change for the day the account can carry it |

`CachePruner.retentionDays` became `var` with `setRetentionDays(_:)`. `AppEnvironment` gained
`applyRetention()`, `beginObservingCloudSettings()` and the composed settings store.
`PondscrollApp` gained a macOS `Settings` scene and the app-wide `preferredColorScheme`.
`FeedSidebarView`'s gear is now `#if !os(macOS)`. `AccountView` and `ServerAddress` are unchanged.

**Verified**

- Builds clean, zero warnings: macOS, iPad Pro 11-inch (M5), iPhone 17 Pro.
- 277 unit + 5 UI tests pass on all three. 22 unit tests are new; the committed UI test
  `testSettingsButtonOpensSettings` replaces Chunk 4's `testSettingsButtonOpensTheAccountSheet`
  and is iOS-only, because macOS draws no gear.
- Live against `rss.fizi.ca` on both simulators **and on macOS**, as a temporary XCUITest since
  deleted:
  - **Account section reads the real account** — `https://rss.fizi.ca` / `claude`.
  - **Theme is one `preferredColorScheme`.** Measured as mean screen brightness rather than
    asserted on text, because colour is the entire effect: light → dark was 0.94 → 0.16 (iPhone),
    0.83 → 0.08 (iPad), 0.50 → 0.15 (Mac). **The reader followed with no reader-side change** —
    the article body rendered at 0.17 / 0.11 / 0.13 in dark.
  - **Appearance is a second surface onto the same storage.** 17 → 21 pt set in Settings grew the
    rendered paragraph 205 → 315 pt (iPhone), 75 → 123 (iPad), 46 → 88 (Mac). Reset put it back.
  - **The retention slider reaches both ends** — "Delete read articles at the next sync" at 0 and
    "Keep read articles for 30 days" at 30 — and **deletes nothing when dragged**: the read
    article was still listed after dragging to 0, and gone only after the next sync. Retention
    was left at 30 on every device.
  - **Service URLs use the account's rule.** `http://rss-ft.fizi.ca` was rejected inline and left
    the toggle disabled; `rss-ft.fizi.ca` was stored as `https://rss-ft.fizi.ca` and enabled it;
    clearing the field cleared the service. Nothing was left configured.
  - **macOS Settings is the `Settings` scene on ⌘,** and the sidebar has no gear.
  - **The iCloud toggle renders disabled** with the "no entitlement, or no iCloud account"
    footer, which is the honest state of this build.
- **The dev account was restored.** The walkthrough read 21 articles across the three platforms;
  each was marked unread again, one `edit-tag` per id. Final check: 53 items in the reading list,
  53 unread. Chunk 6 left 51/51; the extra two are articles the feeds published since.

**iCloud: built, unit-tested, and blocked on the developer account**

The mirror is real code — `CloudBackedSettingsStore` writes local always and iCloud too when the
toggle is on, reads prefer iCloud when it holds the key, enabling merges rather than clobbers, and
`didChangeExternallyNotification` triggers `ReaderSettings.reloadFromStorage()`. Nine unit tests
cover it against a fake key-value store.

What it cannot do is run. `NSUbiquitousKeyValueStore` needs
`com.apple.developer.ubiquity-kvstore-identifier`, and adding it fails signing outright:

> Cannot create a Mac App Development provisioning profile for "Honk-Tech.Pondscroll". Personal
> development teams, including "Eric Schewe", do not support the iCloud capability.

Team 8WB2PKB5YF is a free personal team and iCloud is a paid-programme capability. Eric had
approved adding the entitlement; the account, not the decision, is what stops it. So the
entitlements file stays in the repo unreferenced, `AppEnvironment` probes
`UbiquitousKeyValueStore.isAvailable` (a `synchronize()` that answers false with no entitlement
*and* with no iCloud account), and the toggle reports itself unavailable rather than pretending to
sync. On a paid team the entire change is setting `CODE_SIGN_ENTITLEMENTS` in both app build
configurations — no Swift changes.

**The plan's "change a setting on one device, confirm it appears on another" was therefore not
run.** Eric chose the real cross-device check over a weaker substitute when asked; the check is
unavailable for the reason above, not skipped. It stays open until the app is on a paid team.

**Credentials never reach the key-value store — how that was verified**

Four independent ways, because "we didn't write them there" is not evidence:

- **Structural.** `grep` finds `NSUbiquitousKeyValueStore` in exactly three files, all under
  `App/` and `Features/Settings/`. Nothing in `Networking/` references `SettingsStoring` or
  `KeyValueStoring` in either direction, so there is no call path from `CredentialStore` to a
  settings store at all.
- **By construction.** `CloudBackedSettingsStore` only ever writes keys handed to it by
  `ReaderSettings`, and `ReaderSettings.Key.synced` is the complete list — 11 keys, none of them
  an account field.
- **Unit-tested.** `onlySettingsKeysAreMirrored` exercises every setting with the toggle on and
  asserts every key written to the fake key-value store is in `Key.synced`.
  `syncedKeysCarryNoCredentials` asserts no mirrored key contains `password`, `passwd`,
  `credential`, `token`, `auth` or `secret`, and pins the key count so a new one has to be added
  deliberately. `credentialSaveNeverTouchesTheMirror` saves through `KeychainCredentialStore`
  with the mirror live and asserts the write count doesn't move.
- **On the real machine, after the live run.** The Mac's `Honk-Tech.Pondscroll` defaults hold
  exactly `appearance.theme`, `cache.retentionDays`, `lastSyncedAt`, `reader.fontFamily` and
  `reader.fontSize` — and nothing matching `passw|token|secret|auth|credential`. No
  `SyncedPreferences` directory exists for the app at all.

**Moving the retention slider prunes at the next sync, never on the drag — decided**

`CachePruner.setRetentionDays(_:)` changes what the *next* prune does; `AppEnvironment.applyRetention()`
is what calls it, from `.onChange(of: settings.retentionDays)`. The next prune is the one
`SyncEngine.sync()` runs at the end of a pull, so a change takes effect at the next
pull-to-refresh, refresh button, or launch sync.

The alternative — prune immediately on change — is wrong for one reason: the control is a slider
and 0 means "delete every read article". Dragging from 30 to 5 passes over 0, and an immediate
prune would empty the cache on the way. Deferring also matches what the setting is: a retention
policy, not a delete command. The footer says so out loud ("A change takes effect at the next sync
— nothing is deleted while you drag"), and both halves are pinned by tests —
`changingRetentionPrunesNothing` and `retentionAppliesAtTheNextPrune` — as well as live on all
three platforms.

**Theme is stored here, and the reader still never sees it**

The plan says theme is not a `ReaderSettings` key. As built it *is* a key on that type, because a
persisted, iCloud-mirrored user setting needs the one settings owner and the alternative
(`@AppStorage` in `RootView`) is neither injectable nor mirrorable — the same argument Chunk 6
used to reject view-local storage. What the plan's rule actually protects is intact and was
verified live: `AppTheme` never reaches `ReaderTypography` or `ReaderDocument`, the reader's CSS
follows `\.colorScheme`, and applying the theme is one `preferredColorScheme`.

**Four defects the verification found, all fixed**

- **`preferredColorScheme` didn't reach the Settings sheet.** Set inside `RootView`, the app
  behind the sheet went dark and the sheet stayed light — measured, not eyeballed: brightness
  moved 0.937 → 0.886 instead of 0.937 → 0.161. It is a *preference*, travelling up to whatever
  hosts the view, and a sheet is hosted separately. It now sits on the `WindowGroup`'s content
  **and** on the sheet's, which is what makes both follow.
- **The service URL field was untypable on iPad.** A `Form` row containing a `Toggle` takes the
  whole row's taps to the toggle, so a `TextField` in the same `VStack` never became first
  responder — `typeText` failed with "Neither element nor any descendant has keyboard focus".
  One control per row fixes it. The phone never showed it.
- **The slider's ends were unreachable to the test**, which read 1 and 29 for 0 and 30 and would
  have quietly under-verified the most destructive setting in the app. That one is the harness,
  not the app — see the testing notes.
- **`⌘W` in the macOS walkthrough closed the main window**, and the app then relaunched with no
  window at all and every query empty. Closing the Settings window by its own close button is the
  fix; `⌘N` recovers a windowless app.

**A pre-existing macOS finding, not caused by this chunk**

After any modal — Chunk 4's account sheet or this chunk's Settings scene — clicking the article
row that is *already selected* does not re-push the reader on macOS. Clicking a different row
opens it normally, which is what a screenshot from inside the test settled after five other
theories. **Reproduced against Chunk 6's committed code**, with the account sheet, so it predates
Chunk 7 and is macOS `List` semantics rather than anything Settings did. Left alone here and
recorded for Chunk 10; the fix is likely clearing the list selection when the reader pops.

**`@Query` call sites introduced: none.** Settings reads no articles at all — it goes through
`ReaderSettings` and `AppEnvironment`, and the only store it touches is the pruner's retention.

**Notes for the next chunk**

- **Chunk 8's service configuration already exists.** `FullTextService` has `fiveFilters`,
  `mercury` and `readabilityJS`; `settings.setting(for:)` returns a `FullTextServiceSetting` with
  `isEnabled`, `urlString`, a parsed `url` and `isUsable`. Only usable services should reach the
  bottom-bar menu. The Readability version row is present and disabled, like the bar button.
- **Chunk 9's prompt already exists** as `settings.aiSystemPrompt`, with
  `ReaderSettings.defaultAISystemPrompt` and `resetAISystemPrompt()`.
- **`SettingsStoring` gained `bool`/`setBool`.** Any new conformance needs all six accessors, and
  all of them return nil for an unwritten key — the distinction `UserDefaults.bool(forKey:)` also
  loses, not just `double(forKey:)`.
- **A settings key that shouldn't sync goes in the local store directly**, the way the iCloud
  toggle does. `CloudBackedSettingsStore.enabledKey` never leaves the device, because a device
  that learned "syncing is on" from another device could not be switched off.
- **`ReaderSettings` is now app-wide despite its name.** Renaming it was deliberately not done —
  the plan says keep the type, and every call site reaches it as `environment.settings`. A rename
  is a Chunk 10 cleanup if it ever gets confusing.
- **Nothing calls `ArticleStore.setRead` but the sync engine.** Still true.

**Testing notes**

- **A `Form` is lazy: rows below the fold do not exist in the accessibility tree**, so `exists`
  is false rather than the row merely being offscreen. How far down the fold sits differs by
  device — the iPad presents Settings as a form sheet, the phone full screen — so
  `LaunchTests.scrollTo` swipes until the identifier resolves.
- **`XCUIElement.adjust(toNormalizedSliderPosition:)` never reaches either end of a slider.** It
  taps inside the track, so 0 came back as 1 and 30 as 29. Pressing the *thumb* and dragging past
  the edge is what reaches the extremes, and the thumb's position has to be known — a press on
  the track moves nothing. This is the third XCUITest gesture that silently under-tests, after
  `swipeRight()` and the identifier traps.
- **Screen brightness is how you assert on a theme.** `XCUIScreen.main.screenshot()
  .pngRepresentation`, drawn into a 1×1 CGContext, gives a mean colour; light vs dark is then a
  number rather than a judgement. No permission the runner doesn't already have.
- **A screenshot read by eye settles what five hypotheses couldn't.** The macOS row-click finding
  above went through window focus, `activate()`, double-clicks and keyboard before one screenshot
  showed the reader open on a *different* article, which was the whole answer. Reach for it
  sooner — Chunk 6 said the same thing about bisecting.
- **`app.buttons["id"].firstMatch` for toolbar buttons** is still required, and the identifier on
  `settings.service.<x>.apply` needed it too — `descendants(matching: .any)` matched the button
  and its label.
- The temporary live walkthrough and the temporary `TempRestoreTests` were both deleted, same as
  Chunks 4–6. `-parallel-testing-enabled NO` and `TEST_RUNNER_`-prefixed variables are still what
  make a live UI test usable.
- `FakeKeyValueStore` in `PondscrollTests/Support/SettingsSupport.swift` records every key ever
  written, which is what the credential checks assert on.

---

## Chunk 8 — Full-text extraction ✅ 2026-08-05

**Landed** — on-device Mozilla Readability, the three self-hosted services behind it, the manual
Readability updater with a real SHA-256 gate, and the reader's original/extracted toggle.

| File | Contents |
|---|---|
| `Extraction/ArticleExtracting.swift` | `ExtractedArticle`, `ArticleExtracting`, `ExtractionError`, `ExtractionSource` |
| `Extraction/LocalReadability.swift` | `LocalReadabilityExtractor` and its offscreen `WKWebView` load observer |
| `Extraction/RemoteExtractionService.swift` | One type, three request shapes, one union response |
| `Extraction/FullTextExtractor.swift` | `FullTextExtracting` + the concrete chooser |
| `Extraction/ReadabilityLibrary.swift` | Script storage, jsDelivr catalogue, install, rollback |
| `Networking/ServiceKeyStore.swift` | `ServiceKeyStoring` + `KeychainServiceKeyStore` |
| `Resources/Readability.js` | Mozilla Readability 0.6.0, Apache 2.0, the permanent floor |

`ArticleStore` gained `setExtractedHTML(_:id:)`. `ArticleReaderModel` gained the extraction state
machine and `documentID` / `bodyHTML`. `AppEnvironment` gained `extraction` and `serviceKeys`.
`SettingsView`'s full-text rows are live and its services section grew a Full-Text RSS key row.

**The plan named an API that doesn't exist**

`mozilla/readability` publishes **no GitHub releases at all** — `releases/latest` answers 404 and
every tag carries zero assets — so there was no "pinned release asset" to download or verify.
Replaced with jsDelivr, which has the shape the plan actually wanted: `data.jsdelivr.com` lists
versions *and* declares a base64 SHA-256 per published file, and `cdn.jsdelivr.net` serves the
bytes. Two hosts, so the digest is a claim made about the file rather than a checksum computed
over it. Verified by hand before building: the declared hash for
`@mozilla/readability@0.6.0/Readability.js` equals `openssl dgst -sha256` of what the CDN serves,
byte for byte.

**What unit tests can cover, decided before building**

Chunk 6 established that a `WKWebView` cannot be driven from `PondscrollTests`, and local
extraction *is* an offscreen `WKWebView` load. So the split was chosen up front rather than
discovered:

- **Unit-tested (51 new tests):** the three services' request shapes and response decoding against
  fixtures recorded off the dev instance; the API-key parameter and its absence on the other two;
  `https`-only rejection at both ends; digest match → install, mismatch → refuse, truncated body →
  refuse, 503 → refuse; rollback to the previous version and to the bundled floor; jsDelivr
  metadata decoding; `setExtractedHTML` and its survival across a re-upsert; the reader's
  extract-cache-toggle flow against a fake extractor including the `documentID` flip; the Keychain
  key store; which services reach the menu.
- **Only provable in the running app:** that local Readability recovers a partial-text body. Done
  as a temporary XCUITest, since deleted.
- **Deliberately not written:** the plan's "saved HTML fixtures from partial-text feeds, asserting
  extraction recovers the body". Those fixtures would have had no runner. The recorded *service*
  responses are the fixtures that earn their place instead.

**Verified**

- Builds clean, zero warnings: macOS, iPad Pro 11-inch (M5), iPhone 17 Pro.
- 328 unit tests pass on all three (51 new). 5 UI tests on the simulators, 4 on macOS.
- Live against `rss.fizi.ca` on both simulators **and macOS**, as a temporary XCUITest since
  deleted:
  - **Local extraction recovers the article.** Rendered-text length on the same article: 1080 →
    2679 (Ars), 221 → 4399 and 364 → 1767 (Bleeping Computer), 942 → 5267. On macOS a screenshot
    from inside the test is what showed it, because AppKit reports empty labels for the rendered
    body — see below.
  - **The toggle is exactly reversible.** 1080 → 2679 → 1080 → 2679 across taps, with the button's
    accessibility label flipping `Full text` ↔ `Show original` each time.
  - **Update and rollback, end to end, over the real network.** `0.5.0 (Bundled)` → "Version 0.6.0
    is available." → download from `cdn.jsdelivr.net`, SHA-256 verified, "Updated to 0.6.0." →
    version row `0.6.0` → "Roll Back to Bundled" → `0.5.0 (Bundled)`. On all three platforms.
    `bundledVersion` was temporarily set to `0.5.0` for these runs so 0.6.0 counted as newer, and
    put back to `0.6.0` afterwards — the bundled *file* was 0.6.0 throughout.
  - **Full-Text RSS against local, on the same article.** Ars "Texas halts data center
    connections": feed stub 1213 → FiveFilters 8304, local Readability 2345. That gap is not a
    defect: the same Mozilla engine running server-side at `readability.fizi.ca` answers 2410 on
    that URL, so Pondscroll's on-device extraction is faithful to upstream and FiveFilters simply
    has an Ars-specific site config. A short Ars piece (`EVgo`, whole page ~3975 characters) came
    back at 1450 against readability-js's 1508 — again matching, and correctly so.
  - **The API key row is Full-Text RSS's alone.** `settings.service.mercury.key` does not exist.
    The field's value read back as the placeholder, never a key.
  - **Nothing was left configured**, and the dev account was restored: 66 items, 66 unread, the
    same as before the chunk. (The plan said 53; the feeds have published since.)

**The API key is in the Keychain, and Settings can't read it back**

`KeychainServiceKeyStore` writes one generic-password item per service under
`ca.fizi.Pondscroll.serviceKey` — a different `kSecAttrService` from `KeychainCredentialStore`'s,
so clearing the account can't take service keys with it. The settings row binds to
`hasKey(for:)`, which asks the Keychain for the item's **attributes** and never passes
`kSecReturnData`; the secret is not copied into the view layer at all. `key(for:)` exists and has
exactly one caller — `FullTextExtractor`, immediately before the request that needs it. The
`SecureField` starts empty on every appearance and is cleared after a save, so what's on screen is
what the user is typing.

Checked on the real machine after the live run: the Mac's `Honk-Tech.Pondscroll` defaults hold
`appearance.theme`, `cache.retentionDays`, `lastSyncedAt`, `reader.fontFamily`, `reader.fontSize`
and nothing matching `passw|token|secret|auth|credential`. `ReaderSettings.Key.synced` is
unchanged at 11 keys, and `keysAreNotSettings` pins that no key of any kind was added to it.

**Two defects the verification found, both fixed**

- **On macOS the remote services were unreachable.** The first build used a SwiftUI `Menu` with a
  `primaryAction` — tap runs local, long-press picks a service. AppKit has no long press, a `Menu`
  there opens only from its indicator, and `.menuStyle(.button)` inside a 44×44 glass capsule
  draws no indicator at all, so the click just re-ran the primary action and no remote service
  could ever be chosen. Proved by driving all three: the menu opened on both simulators and never
  on the Mac, for the same code. Replaced with a plain `Button` plus `.contextMenu`, which is
  long-press on iOS and right-click on macOS from one declaration and leaves the bar the shape it
  was. `XCUIElement.elementType` was the tell — 16 (`menuButton`) where a `Menu` rendered, 9
  (`button`) where the plain one did.
- **A `Form` toggle can be present, enabled, hittable, and still not respond to `.tap()`.** Three
  runs "tapped" the Full-Text RSS switch without moving it. The identifier is on the `Toggle`,
  whose frame is the whole row, so `.tap()` lands on the *label* — and a `Form` toggle only flips
  from its switch. `coordinate(withNormalizedOffset:)` at the trailing edge is what moves it. This
  is the harness, not the app, but it would have silently under-verified the whole remote path.

**A finding that reads like a regression and isn't**

On one Ars article local extraction *shrank* the rendered text, 1531 → 1450. The article is
genuinely that short — its whole page carries ~3975 characters and server-side readability-js
extracts 1508 — so the feed's stub was already nearly the entire piece. Worth knowing before
someone reads a single shrinking number as a broken extractor.

**Extraction is quieter than the reader**

The page's own JavaScript never runs (`allowsContentJavaScript = false`; `evaluateJavaScript` is
unaffected), a compiled `WKContentRuleList` blocks every subresource, the data store is
`.nonPersistent()` matching the reader's, and the navigation delegate allows only the main-frame
`loadHTMLString` that starts the load. Reading an article's text doesn't announce itself to a
dozen third parties, and it's faster for the same reason.

**`@Query` call sites introduced: none.** The reader still reaches one article through
`ArticleStore.article(id:)`, and the extraction is written through `setExtractedHTML`.

**Notes for the next chunk**

- **`Article.aiSummary` needs the same treatment `extractedHTML` just got.** Add
  `setAISummary(_:id:)` beside `setExtractedHTML(_:id:)` on `ArticleStore`; the field already
  survives a re-upsert for the same reason, because `Article.apply` doesn't touch it.
- **`FullTextService` is Chunk 7's configuration enum and `ExtractionSource` is the reader's
  choice.** They are not the same list — the second has a `.local` case. If Chunk 9 adds a
  summarize control to the bar, it needs neither.
- **The bottom bar is now four controls and one of them carries a `.contextMenu`.** Adding a fifth
  is a spacing question, not a structural one.
- **`ReadabilityLibrary.bundledVersion` and the file in `Resources/` move together.** Bumping one
  without the other reports a version the app isn't running.
- **The Readability manifest is on disk, not in `SettingsStoring`.** Which build is installed is a
  property of *this device's* file system, and mirroring it through iCloud would tell another
  device it was running a file it hasn't got.

**Testing notes**

- **AppKit reports empty accessibility labels for the rendered web document too**, not just for a
  `Text` in a `List` row. Summing `staticTexts.label.count` gives 0 on macOS for a page that is
  visibly full of text. Element *count* under `reader.body` still moves (4 → 70) and stands in;
  the screenshot is what actually settles it. On iOS the label sum works and is document-wide
  rather than viewport-wide — iPhone and iPad returned identical numbers for the same article.
- **A `Form` is lazy in *both* directions.** Chunk 7 learned that a row below the fold doesn't
  exist; Chunk 8's Full Text section sits *above* the services section, so a `scrollTo` that only
  swipes up finds one and loses the other. Search both ways.
- **`typeText` of a repeated delete key doesn't clear a field.** Sixty deletes in one call removed
  a handful of characters and the rest of the typing appended to what was left, producing
  `https://rss-ft.fizi.carss-ft.fizi.ca`. Check the value after each keystroke, or `⌘A` then
  delete on macOS.
- **A live walkthrough that runs against the app's real defaults inherits the previous run's
  state.** That is what made the field-clearing bug matter at all. `xcrun simctl spawn <device>
  defaults delete Honk-Tech.Pondscroll <key>` resets a simulator between runs.
- **`app.buttons[…]` is not enough for a control whose type changes with state.** The full-text
  control was a `Button` with no service configured and a `Menu` with one, and AppKit exposes those
  as different element types — so a `.buttons` query found it on iOS and missed it on macOS, for
  the same app. `descendants(matching: .any)[…].firstMatch` works everywhere.
- **Enumerating `app.buttons` while a menu is open throws.** "No matches found for Element at index
  14" — elements go away mid-enumeration. Keep diagnostics on stable queries.
- The temporary walkthrough was deleted, same as Chunks 4–7. `-parallel-testing-enabled NO` and
  `TEST_RUNNER_`-prefixed variables are still what make a live UI test usable, and the transient
  *"Application failed preflight checks … Busy"* still just needs a re-run (or a simulator reboot).
- **The dev instance's API password is the `API Key` line in `docs/DEV_INSTANCE.md`, not the
  `Password` line.** `ClientLogin` answers 401 for the latter. `.env.local` has always had this
  right; a session reading the doc top-to-bottom will not.

---

## Chunk 9 — Apple Intelligence summary ✅ 2026-08-05

**Landed** — on-device summaries, streamed into a sheet and cached on the article.

| File | Contents |
|---|---|
| `Intelligence/ArticleSummarizing.swift` | `SummaryAvailability`, `SummarizationError`, and the `ArticleSummarizing` seam |
| `Intelligence/ArticleSummarizer.swift` | The only file that builds a `LanguageModelSession`. Availability, exact token counting, streaming, error mapping |
| `Intelligence/SummaryBudget.swift` | The reserve, the fallbacks, and `SummaryLengthCheck` |
| `Intelligence/ArticlePlainText.swift` | HTML down to words, for measuring and for the prompt |
| `Features/Articles/ArticleSummaryModel.swift` | What the control shows, and the only place a summary is generated or cached |
| `Features/Articles/ArticleSummarySheet.swift` | The sheet, its streaming text and its regenerate button |

`ArticleStore` gained `setAISummary(_:id:)`. `AppEnvironment` gained `summary` and an injectable
`summarizer`. `ArticleReaderView` gained the fifth bar control, the sheet, and one shared
above-the-bar message shape. `Typography` gained `summaryBody`.

**The plan's central assumption was out of date — there is an exact token count**

The plan says to check for a public token-counting API and expects not to find one. It exists:

- **`SystemLanguageModel.tokenCount(for:)`** — iOS/macOS **26.4**, and Pondscroll deploys to 26.5,
  so it needs no availability check and is the normal path. Overloads for a prompt and for
  `Instructions`, which is what lets the user's system prompt be measured alongside the article.
- **`SystemLanguageModel.contextSize`** — 26.0, back-deployed, reporting **4 096**.

So the window is *read from the model* rather than compiled in, and the plan's "changing one number
is the entire migration" is better than that: a wider model on iOS 27 widens the threshold with
nothing edited. `SummaryBudget` is still the one file, holding what Apple can't tell us — the
1 024-token reserve kept back for the response — plus the two fallbacks. The ~4-characters-per-token
estimate survives only for a model that is present and refuses to tokenize; measured against the
real thing it is conservative in the safe direction (40 500 characters counted 9 009 tokens, so
4.5 characters each).

**What unit tests cover and what needed the running app, decided before building**

- **Unit-tested (43 new):** availability mapping for all three reasons and the wording each gets;
  the budget arithmetic and the fits/too-long boundary; the pre-check refusing without reaching the
  model; prompt plumbing, including that an edited `settings.aiSystemPrompt` is what the session is
  instructed with and that the instructions are measured too; HTML→text, script/style removal and
  the title lead; `setAISummary` and its survival across a re-upsert; cached-summary-without-the-model;
  regenerate replacing the cache; progressive snapshots; cancellation caching nothing; moving to
  another article mid-stream; and the `exceededContextWindowSize` backstop greying the button.
- **Only provable in the running app:** that the real model generates anything at all.

**Verified**

- Builds clean, zero warnings: macOS, iPad Pro 11-inch (M5), iPhone 17 Pro.
- 371 unit tests pass on all three (43 new). UI tests: 5 on the simulators, 4 on macOS.
- Live against `rss.fizi.ca` on both simulators **and macOS**, as a temporary XCUITest since deleted:
  - **Real summaries, on all three.** Ars articles summarized in 2.4 s (Mac), 3.7–4.7 s (iPhone),
    3.4–4.6 s (iPad), each one an accurate three-or-four-sentence account of the article.
  - **It streams.** The rendered text's frame height grew in steps within a single run —
    82 → 114 pt (Mac), 64 → 130 → 240 → 306 pt (iPhone), 42 → 108 → 174 pt (iPad).
  - **The cache is real.** Reopening the article showed the identical summary at the identical
    height with no generation, and the button's label had flipped to "Show summary".
  - **The threshold, met by real feed content.** Krebs's "'Popa' Botnet Linked to Publicly-Traded
    Israeli Firm" is 18 290 characters ≈ 4 060 tokens against a 3 072-token budget: the button greyed,
    its label read "Too long to summarize on this device", and the message appeared above the bar.
    Its stablemate "FBI Seizes NetNut Proxy Platform, Popa Botnet" (7 937 characters) summarizes fine,
    so the line is in a sensible place.
  - **The unavailable path, end to end.** `ArticleSummarizer.availability` was temporarily hard-coded
    to `appleIntelligenceNotEnabled` — the same trick Chunk 8 used on `bundledVersion` — and the
    button vanished on all three platforms with the remaining four controls redistributing evenly
    (Mac 235 pt apart against 176 with five; iPhone 98 against 73; iPad 145 against 109). Both bar
    shapes look deliberate. Reverted afterwards.
- **The dev account was restored.** The walkthroughs read 15 articles across the three platforms;
  each was marked unread again. Final check: 69 items in the reading list, 69 unread, 0 read —
  Ars 36, Krebs 10, BleepingComputer 23. Chunk 8 left 66/66; the extra three are articles the feeds
  published since.

**Apple Intelligence had to be switched on, and a simulator inherits it**

The Mac reported `appleIntelligenceNotEnabled` at the start of the chunk — eligible M4 hardware with
the feature off — so Eric was asked before anything was built, and turned it on. The useful surprise
is what that did to the simulators: **both of them then reported `available` and ran the real model**,
because a simulator uses the host's Apple Intelligence. That is the opposite of Chunk 6's `WKWebView`
finding, where the constraint was the test host itself. `PondscrollTests` still can't drive the model,
which is why the seam exists — but "you can't test an on-device model on a simulator" is not true here.

**Two defects the verification found, both fixed**

- **The regenerate control didn't exist on macOS.** It was a `ToolbarItem(placement: .primaryAction)`
  inside the sheet, which draws on both simulators and draws nothing at all on the Mac — absent from
  the screen and from the accessibility tree, taking with it the only way to ask for a second summary.
  `.confirmationAction` in the same toolbar drew fine, so this is placement-specific rather than
  sheets-have-no-toolbar. Moved into the sheet's own content, which is one code path everywhere.
  Same family as Chunk 8's `Menu` finding.
- **A cancelled stream would have cached half a summary.** A cancelled `AsyncThrowingStream` *ends*
  its iteration rather than throwing, so the code after the `for try await` ran normally and wrote a
  partial summary to the store as though it were whole. An explicit `Task.checkCancellation()` after
  the loop is the fix, and `cancellationCachesNothing` pins it.

**`@Query` call sites introduced: none.** The cached summary arrives on the `ArticleSnapshot` the
reader already fetched, and is written back through `ArticleStore.setAISummary(_:id:)`.

**Notes for the next chunk**

- **The summarize button is `reader.bar.summarize`, and it isn't always there.** Any Chunk 10 test
  touching the bar has to handle both shapes: five controls where the model is available, four where
  it isn't. `reader.summarize.unavailable` is the message above the bar, present only when the article
  is over the threshold *and* has no cached summary.
- **A cached summary keeps the button live on an article that is now too long to regenerate.**
  Deliberate, and pinned by `cachedSummaryOutlivesTheThreshold`.
- **The summary is generated from `ArticleReaderModel.bodyHTML`**, keyed on `documentID` — so
  toggling full text re-measures and re-points the model at the text on screen. The article the user
  is reading and the text the model read always agree.
- **`ArticleSummaryModel` re-reads availability before every generation**, not only at prepare:
  `modelNotReady` resolves on its own and Apple Intelligence can be switched off in System Settings
  while Pondscroll is open beside it.
- **A fresh `LanguageModelSession` per summary.** Its transcript spends the same context window the
  article does, so a reused session would shrink the budget with every summary until a piece that
  fitted an hour ago no longer did.
- **Nothing calls `ArticleStore.setRead` but the sync engine.** Still true.

**Testing notes**

- **Waiting on text is not portable; waiting on a control's `isEnabled` is.** The first walkthrough
  polled a status label until it stopped saying "Summarizing" — instantly true on macOS, where AppKit
  reports an empty label — so every later assertion ran against a half-finished screen and the run
  still passed. The regenerate button is disabled for exactly as long as generation runs, and every
  platform reports that.
- **AppKit's empty-label finding covers a plain `Text` in a sheet too**, not just one in a `List` row.
  The summary rendered visibly and read back as `""` on macOS while both simulators returned the whole
  string. Frame height is the portable measurement, and it is what showed the streaming.
- **A screenshot answered it again, twice** — once showing the sheet still spinning when the harness
  thought it had finished, once showing the four-control bar looks deliberate rather than gap-toothed.
  Third chunk running that this has been the fastest route.
- **A summarized article's row can vanish before you can reopen it.** Sticky read keeps only the
  *last* opened article listed under the Unread filter, so a cache check that opens A, then B, then A
  again has to switch to the All filter first — and then scroll, because the list is lazy.
- On iPhone the split view is collapsed, so Pane 1 is a back-tap away from Pane 2; a walkthrough that
  selects a second feed has to navigate back first.
- `FakeSummarizer` in `PondscrollTests/Support/SummarySupport.swift` has a manual mode that hands the
  test the stream's continuation, so a partial summary can be observed rather than raced against.
- The temporary walkthrough was deleted, same as Chunks 4–8. `-parallel-testing-enabled NO` and
  `TEST_RUNNER_`-prefixed variables are still what make a live UI test usable, and *"Application
  failed preflight checks … Busy"* still wanted a simulator reboot rather than a re-run this time.

---

## Chunk 10 — UI tests and polish ✅ 2026-08-05

**Landed** — a permanent XCUITest suite that can actually open an article, the macOS
already-selected-row defect fixed, and the deferred rename done.

| File | Contents |
|---|---|
| `App/UITestFixture.swift` | The seeded corpus: 3 categories, 5 feeds, 120 articles over 10 days |
| `PondscrollUITests/UITestSupport.swift` | Launch, query, scroll, settings and measurement helpers |
| `PondscrollUITests/NavigationTests.swift` | Three panes, sticky read, scope selection, the reopen defect |
| `PondscrollUITests/LayoutTests.swift` | iPad background/foreground/rotate, Dynamic Type, light/dark |
| `PondscrollUITests/AccessibilityTests.swift` | VoiceOver labels across all three bars |
| `PondscrollUITests/SettingsRoundTripTests.swift` | A setting written, relaunched and reset; the iCloud toggle |
| `PondscrollUITests/PerformanceTests.swift` | Scroll, scope switch and reader round trip against 120 articles |
| `PondscrollTests/UITestFixtureTests.swift` | Pins the corpus shape the UI tests assert against |

`Features/Settings/ReaderSettings.swift` became `AppSettings.swift`. `AppEnvironment` gained
`seedUITestFixtureIfRequested()` and a scratch `UserDefaults` suite for UI-test launches.
`ArticleListView` gained a macOS-only `List(selection:)`. `ArticleSummarySheet`'s footer row stacks
at accessibility text sizes.

**The decision this chunk had to make first: where the articles come from**

**A seeded fixture behind a second launch argument, not the dev account.** Both options were real —
seed a hermetic cache, or make `PondscrollUITests` non-parallelizable and point it at `rss.fizi.ca`
the way `PondscrollTests` is pointed. The fixture won on one argument: these tests are *permanent*.
A permanent suite pointed at a shared FreshRSS user marks articles read on every run, so every run
has to un-mark them to stay repeatable; it needs the network; it inherits the Chunk 3 race that made
the unit target serial; and it fails on a fresh clone with no credentials. Chunks 4–9 deleted their
live walkthroughs for exactly those reasons, and a committed test has the problem permanently rather
than for an afternoon.

What it cost: a seam that didn't exist. `-PondscrollUITestFixture`, passed alongside
`-PondscrollUITesting`, makes `RootView`'s task call `AppEnvironment.seedUITestFixtureIfRequested()`
before the cache is read. The payloads are generated JSON decoded through the *same*
`JSONDecoder` → `TagListDTO`/`SubscriptionListDTO`/`ItemsDTO` →
`replaceCategories`/`replaceFeeds`/`upsert` path a real sync uses, so the fixture can't drift away
from the mapping the app runs, and `UITestFixtureTests` pins its shape from the unit target — the UI
target can't import the app, so `UITest.Fixture` restates the numbers and that suite is what stops
the two disagreeing. What it also cost: the fixture is not real sync. Real sync is still only
exercised by `SyncEngineTests`, `SyncLiveTests` and the temporary live walkthrough below.

Dates are relative to launch and strictly in the past, so `TODAY` and `YESTERDAY` are real group
headers. No feed carries an `iconUrl`, which means `FaviconLoader` never fetches — the run cannot
reach the network at all — and Pane 1's fallback icon is on screen for every row, which is the one
path live data has never covered.

**The macOS already-selected row — fixed, and the fix is per-platform**

Reproduced by `testReopeningTheSameRowPushesTheReaderAgain` before anything was changed: the reader
opened on the first click and the second click did nothing. Without an explicit `selection:` binding
a `List` still tracks a selection, it just doesn't tell anyone, and re-selecting the row the reader
was last opened from isn't a change.

Adding `List(selection: $selectedRow)` and clearing it when `path` empties fixed macOS **and broke
every row tap on iOS** — the binding takes the tap there and the `NavigationLink` never fires. So
the binding is `#if os(macOS)` around the `List` itself, with identical content inside. Both halves
were verified by running the same test on all three platforms in both configurations. It predates
Chunk 7 and was macOS `List` semantics, exactly as the plan guessed.

**The Dynamic Type test that tested nothing**

`-UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge` is
not a category name. UIKit ignored it silently, the run passed, and the fonts were at their default
size throughout. The tell was the summary sheet: 262 points tall at "AX5". With
`UICTContentSizeCategoryAccessibilityXXXL` the same summary measured 3 163 points. A Dynamic Type
test that only asserts existence cannot detect this — it has to assert something that must change.

At the real AX5 the sheet's `ScrollView` held everything and nothing was clipped, but the footer and
the regenerate button shared an `HStack` and each got about 150 points of a 370-point sheet — two
ten-line columns of two words a line. They stack vertically at accessibility sizes now.
`testSummarySheetIsUsableAtTheLargestTextSize` covers it, skipping where Apple Intelligence is
absent.

**Both shapes of the reader's bar, without assuming either**

Apple Intelligence is on for this Mac, so all three platforms report five controls today and a fresh
checkout may report four. Every test that touches the bar asserts the four that are always there and
treats `reader.bar.summarize` as conditional — and where it is absent, checks that
`reader.summarize.unavailable` is absent too, since a message belonging to a control that isn't
drawn would be worse than the control. The suite prints which shape it saw.

**Verified**

- Builds clean, zero Swift warnings: macOS, iPhone 17 Pro, iPad Pro 11-inch (M5).
- 375 unit tests pass on all three (4 new). 24 UI tests, with per-platform skips: 4 skipped on
  macOS (Dynamic Type ×2, rotation, iOS row labels), 1 on iPhone (rotation), none on iPad.
- **Parallel-safe, and left parallelizable.** The full iPhone suite ran across five simulator
  clones at once and passed; nothing in it touches the network or a shared account.
- **The iPad regression, pinned at last.** `testIPadKeepsItsLayoutAcrossBackgroundAndRotation`
  opens an article, presses Home, reactivates, rotates to landscape and back, and asserts at each
  stage that the reader's body is more than half the window wide. Frames, never screenshots — a
  landscape screenshot is captured unrotated with black margins and reads exactly like the bug.
  A healthy detail column measures about 73% of the window; the squished layout measured about 30%.
- **Light and dark, measured.** The theme picker is driven through Settings and the app's window is
  screenshotted into a 1×1 context: 0.14 dark against 0.97 light on macOS, 0.09/0.96 on iPhone,
  0.05/0.97 on iPad. `testThemeSurvivesRelaunch` relaunches with `-PondscrollUITestKeepSettings` and
  confirms it comes back dark.
- **Performance, against 120 articles.** Per operation, Mac / iPhone / iPad: a swipe through the
  list 0.70 / 2.67 / 2.71 s, a scope switch 3.15 / 5.27 / 3.43 s, a reader round trip
  6.21 / 6.67 / 6.56 s. These are harness-dominated and the ceilings sit at roughly double the
  slowest — they are regression tripwires, not frame-rate measurements. Nothing felt slow.
- **Live against `rss.fizi.ca` on all three**, as a temporary walkthrough since deleted: sync, real
  feeds and articles, the reader with real HTML, sticky read holding, the same row reopening, and
  Settings in dark and light. The iCloud toggle reported `enabled: false, value: 0` on a real launch
  — honest, as it should be.
- **The dev account was restored.** One article read per platform, three in total, each marked
  unread again. Final check: 69 items in the reading list, 69 unread, 0 read — Ars 36, Krebs 10,
  BleepingComputer 23. Identical to the state Chunk 9 left.

**The rename Chunk 7 deferred**

`ReaderSettings` → `AppSettings`, with the file and the test suite. It stopped being the reader's the
moment Chunk 7 put the theme, the retention slider and the AI prompt on it. `ReaderFontFamily` and
`ReaderTypography` keep their names, because those really are the reader's.

**Still owed, and still can't run: the iCloud cross-device check**

`CloudBackedSettingsStore` is written and unit-tested, `Pondscroll.entitlements` sits in the repo
unreferenced, and `com.apple.developer.ubiquity-kvstore-identifier` still fails signing on a personal
development team. Nothing was attempted. What *is* asserted, on a UI-test launch and confirmed on a
real one, is that the toggle is disabled and off rather than offering a sync it cannot do. Setting
`CODE_SIGN_ENTITLEMENTS` in both app configurations remains the whole change once the account can
carry it.

**Polish considered and deliberately not done**

- **The reader's header doesn't scroll away with the body.** It is native SwiftUI above the web
  view, which is what makes its text a real accessibility element on all three platforms; making it
  scroll means injecting it into the document and giving that up. Chunk 6 made that trade knowingly
  and it still holds.
- **`Palette.sidebarBackground` stays unused.** The system sidebar material is Liquid Glass and
  painting over it opts the chrome out.

**Testing notes**

- **`swipeUp()` on the application element fails outright on macOS** — "Unable to find hit point for
  Application". Scroll a specific element with `scroll(byDeltaX:deltaY:)` there. And two windows can
  be open at once, the main one and the `Settings` scene, so a search that doesn't know which is
  frontmost scrolls both.
- **`XCUIApplication.screenshot()` on macOS captures the whole desktop**, not the app. The first
  theme measurement read 0.13 against 0.54 with Xcode and a terminal behind the window;
  `app.windows.firstMatch.screenshot()` moved the light reading to 0.97.
- **Seeding after launch races the panes.** `RootView`'s `.task` and `ArticleListView`'s
  `.task(id: scope)` start together, and the first seeded run showed an empty list with a fully
  populated store behind it. Neither model observes SwiftData by design, so the seed reloads both
  itself.
- **A UI-test launch is the real app bundle and writes the real `UserDefaults`** unless given a
  scratch suite. It has one now, wiped at launch unless `-PondscrollUITestKeepSettings` is passed —
  which is also the only way a persistence test gets a second launch worth checking.
- **AppKit does report a `Button`'s accessibility label.** The empty-label finding covers a `Text`
  in a `List` row, a `Text` in a sheet and the rendered web document, not the bar buttons — so all
  three bars' labels are asserted on every platform, and only the article *row* labels are iOS-only.
- **Rows are addressed by predicate**, `identifier BEGINSWITH 'articles.row.'`, rather than by
  transcribing long-form ids into the test target. `element(boundBy:).identifier` gives the first
  row's id, which is what the sticky-read and reopen tests then hold on to.
- **"Application failed preflight checks … Busy"** wanted a simulator reboot twice this chunk, and
  a plain re-run never once.

### Addendum — the feed tree does not survive an account switch

Found after the Chunk 10 commit, checking what a first launch against the *real*
account would do to the dev cache still on this Mac. Nothing shipped is wrong; the
advice was.

`replaceFeeds(from:)` deletes feeds the server no longer lists and cascades their
articles, which is right — but it matches on feed id, and a FreshRSS feed id is a row
in one user's database, numbered from 1. A different instance will reuse `feed/1`,
`feed/2` and so on, so those are **matched rather than deleted**: the row takes the new
feed's title and URL while the old articles keep that `feedID` and go on rendering under
it. Read ones leave at the retention boundary; unread ones never do.

Deliberately not fixed in code. An account switch happens once, and a store trying to
detect one would be guessing at it. The plan now documents starting from an empty cache
as the way to change instances, in Working notes, with the reasoning in Chunk 3's
ordering section.

Worth knowing alongside it: **a live UI walkthrough leaves a real account and a real
cache behind**, because it launches without `-PondscrollUITesting` precisely so it can
drive a real sync. This Mac and both simulators are signed into the dev account with its
articles cached, and a rebuild launches straight into it. Committed tests never do this —
they are hermetic on the fixture.

### Addendum — `ServiceKeyStoreTests` leaked a Keychain item per run

Found in the same pass, running `security dump-keychain` to confirm nothing
credential-shaped was left on the machine. Eleven items had accumulated under
`ca.fizi.Pondscroll.tests.<UUID>`, one per test run that reached `perService` —
which wrote a key and never took it back out.

The per-run service name is what hid it. It exists so a failed run can't leave state
a later run reads, and it does that job — but a name that is never reused means
anything left under it is unreachable litter rather than a test that starts failing.
Isolation and cleanup are separate obligations; the suite had the first and not the
second.

Every test in that suite now `defer`s a `clear(_:)` that removes *every*
`FullTextService`'s key rather than only the one it wrote, so adding a line to a test
can't quietly reintroduce this. Confirmed by count: eleven before a run, eleven after,
where it used to be twelve.

The eleven already on this machine hold the literal string `one` and are removed by
hand; nothing in the repo creates them any more.

---

## Issues

Post-plan work, tracked in Forgejo at `git.pickysysadmin.ca/eric/Pondscroll`.

**Not every issue has an entry here.** From #59 on, many were closed with their write-up
in the issue's closing comment and the commits, and no entry was added here. Examples
are #59–62, #65–68, #71–75, #77, #78, #80–82, #96, #98 and #100–107. Forgejo is the
record for those. Check it for open work rather than relying on this file.

### #1 — Automatically hide the sidebar when an article opens ✅ 2026-08-06

Pane 1 now collapses when an article is opened for reading and comes back when the
reader closes. Two lines in `RootView`, driven by the detail stack rather than by the
row tap:

```swift
.onChange(of: path) { _, path in
    withAnimation { columnVisibility = path.isEmpty ? .all : .detailOnly }
}
```

`path` is the only thing every route into the reader has in common — the row tap, the
next-article button, and a scope change popping the stack all move it, so watching it
covers all three without a callback threaded through Pane 2. Collapsed iPhone ignores
`columnVisibility` altogether, which is the right answer there rather than a gap: the
stack already shows one pane at a time.

**Restoring on close was not in the issue but is not optional.** Without it the first
article a user opens hides Pane 1 for the rest of the session, and the whole existing
UI suite — every test that closes the reader and then reaches for a feed row — would
have had to learn to reveal the sidebar by hand. Coming back when the stack empties
keeps the sidebar exactly where it was for anyone not reading.

**The rotation test had to change, and it is worth knowing why.** Chunk 10's
`testIPadKeepsItsLayoutAcrossBackgroundAndRotation` asserted `sidebar.root` was on
screen in landscape *with an article open* — the second half of the Reeder Classic
signature, a split view collapsed to a stack. That assertion is now testing the new
behaviour rather than the bug, and would fail for the right reason. It is replaced by
the same claim made a step later: close the reader, Pane 1 comes back, reopen the
article, and the body still fills the detail column. A collapsed split view fails that
just as loudly.

Confirmed by measurement rather than by reasoning: `sidebar.root.exists` really does go
false when the column hides, on both iPad and macOS, which is what the new
`testOpeningAnArticleHidesTheSidebar` polls for in both directions.

Full UI suite green on all three shapes — iPad Pro 11-inch 26/26, macOS 22 passed with
its 3 standing platform skips, iPhone 17 Pro 24 passed with the two iPad-only cases
skipped. The unit suite was not re-run: nothing outside `RootView`'s body changed.

### #15 — Version and build number visible in the app ✅ 2026-08-06

`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` are build settings, so the only
honest runtime source is `Info.plist`. `AppVersion` reads `CFBundleShortVersionString`
and `CFBundleVersion` through `describe(info:)`, which takes the dictionary rather than
reaching for `Bundle.main` itself — that is what makes the formatting testable without
a bundle, and what let the blank-key and wrong-type cases be pinned in
`AppVersionTests`.

Two surfaces, as the issue asked. Settings gets an **About** section at the bottom with
Version and Build on separate rows; Pane 1 gets `1.0 (2)` in its bottom-left corner as a
`safeAreaInset(edge: .bottom, alignment: .leading)` — pinned rather than a last list
row, because a build stamp nobody can find without scrolling a long feed tree is not a
build stamp. Glass behind it, like the sync banner: feed rows scroll underneath.

**A missing key degrades to `—` rather than crashing or printing `Optional(2)`.** An
empty string counts as missing too — `GENERATE_INFOPLIST_FILE` will happily stamp one in
when a build setting is cleared, and `1.0 ()` is worse than `1.0`.

**The macOS run caught two things reasoning did not.** First, `accessibilityLabel`
applied *outside* the padding and glass reports an empty label under AppKit; moving both
accessibility modifiers onto the `Text` itself, before the decoration, is what fixed it
— the same trap the server host hit in Chunk 4. Second, even then AppKit files a
SwiftUI `accessibilityLabel` on a static text under `value` and leaves `label` empty, so
the UI test asserts on label-or-value. Measured, not assumed.

Full UI suite green on all three shapes — macOS 26/26 with its 4 standing platform
skips, iPad Pro 11-inch and iPhone 17 Pro green. Two iPhone failures in the first
parallel run (`testThemeSurvivesRelaunch`, `testSwitchingScopesStaysResponsive`) and two
iPad ones were simulator runner-launch flakes — "the request was denied by service
delegate (SBMainWorkspace)" and "(ipc/mig) server died" — and all passed on rerun.

### #2 — Remote readability-js support removed ✅ 2026-08-06

The containerized readability-js server returns content with the formatting stripped
out, and on-device Readability is the same library run against the real page, so the
remote copy had nothing left to offer. The `.readabilityJS` case is gone from
`FullTextService`, which is the enum everything else iterates — Settings' service rows,
the extractor's `availableSources`, the Keychain key store and the iCloud key list all
shrank without a line of their own changing. On-device Readability is untouched.

`RemoteExtractionService` lost its only `POST` branch with it. Both remaining services
are a `GET` with the article URL in the query, so `request(for:)` is no longer a switch,
and `Payload` lost `byline` — readability-js was the one that named the author that.

**Stored keys outlive the case that wrote them**, which is why `Key.legacy` exists:
`ca.fizi.Pondscroll.service.readabilityJS.{url,enabled}` are cleared on every launch,
locally and — when the mirror is on — from iCloud too. A key left in
`NSUbiquitousKeyValueStore` outlives every device that wrote it, so ignoring it was not
an option; the cleanup writes only when a value is actually there, so a cleaned device
does nothing and one that syncs a stale value down later still gets cleaned next launch.

Fixtures `extract-readabilityjs{,-notfound}.json` deleted with their tests. Full suite
green on iPhone 17 Pro.

### #4 — Configurable default for the full-text button ✅ 2026-08-06

The reader's full-text button ran `.local` on a plain tap, hardcoded, and every remote
service was a long-press away. Settings now names the default and the tap honours it;
the long-press menu is unchanged and still offers all of them for one article.

**The reader asks the extractor, not the settings.** `FullTextExtracting` grew
`defaultSource`, so `ArticleReaderModel` gained a default without gaining a reference to
`AppSettings` — and `FakeFullTextExtractor` gained one property rather than a whole
settings object. `FullTextExtractor.defaultSource` resolves the stored choice against
`availableSources` and falls back to `.local` when it isn't usable: Settings sits beside
the reader on iPad and Mac, so a service can be switched off under a default that names
it, and throwing `serviceUnavailable` on every tap would be the wrong answer.

**The setting itself is never clamped.** A URL can be cleared and typed straight back
in, and losing the choice in between is worse than holding one that's dormant — so
`AppSettings.defaultExtractionSource` keeps what was chosen and only the *resolution*
falls back. The Settings picker binds through `extraction.defaultSource` for the same
reason: it shows the source a tap would actually run, and can't be left pointing at a
row that isn't in its own list.

Stored as `ExtractionSource.id` under `…service.defaultSource`, added to `Key.synced`.
`ExtractionSource(id:)` fails rather than guessing for an id this build has no service
for — the mirror can hand down a default written by a version that still had one, which
is the same problem `Key.legacy` exists for. `publishUnsyncedValues` seeds it only when
it isn't `.local`: every device already assumes on-device, so publishing that could beat
a real choice made elsewhere to the mirror.

The picker appears only once a service is configured — a one-row picker says nothing,
the same rule the reader's long-press menu already follows. No UI test: reaching it
means configuring a service URL first, and the five unit tests cover the resolution.
Full suite green on iPhone 17 Pro.

### #8 — Text options off the Settings screen ✅ 2026-08-06

Chunk 7's appearance section carried a second copy of the reader's typography controls —
text size, font, reset — over the same stored values. Redundant once each pane owns its
own type, and one more surface to keep in step, so it is gone along with the "Text size
and font apply to the article body" footer. The theme picker stays; it really is
app-wide and has no other home.

`AppSettings` kept its whole API: `reset()`, `increaseFontSize()` and the rest still
have exactly one caller each, the reader's popover.

`SettingsRoundTripTests` drove the removed buttons, and it is the only test that proves
a setting reaches storage and comes back, so it moved to the reader's popover rather
than being deleted — `UITest.openFirstArticle` and `UITest.openTypography` came out of
that. It asserts on `isEnabled` of "Reset to Defaults" as before: AppKit reports an
empty label for the `Text` showing the size, so the disabled state is the only one-bit
report of "was anything written" that every platform agrees on.

### #6 — Pane 2 has its own font size and family ✅ 2026-08-06

The article list was fixed `Font.system(.textStyle)` constants; it now has the same two
controls the reader has, over its own storage. Changing one pane never moves the other —
a dense list of headlines and a long article are read at different sizes.

**Two settings, one enum.** `ReaderFontFamily` became `AppFontFamily` and moved to
`Design/Typography.swift`, where its new `design: Font.Design` sits beside the `cssStack`
the reader's web view uses. `AppSettings` grew `listFontSize`/`listFontFamily` under
`…list.fontSize`/`…list.fontFamily`, both in `Key.synced` and both clamped to the same
`fontSizeRange` — the reader's pair is untouched and neither reads the other.
`CloudSettingsStoreTests`' key count moved 6 → 8 deliberately, which is what that
assertion is for.

**Offsets from a base, not ratios.** `ListTypography` derives every Pane 2 role from the
base size at the distance the text styles gave it (body 17, title3 20, subheadline 15,
caption 12), so the shipped scale is unchanged and the gaps hold at every size. Scaling
by ratio would take the list title from 34 to 56 at the top of the range and swamp the
rows it heads. `DesignTests` pins the defaults role by role.

**Dynamic Type still works.** `Font.system(size:)` is a fixed size and ignores it, so
`ArticleListView` reads the multiplier with `@ScaledMetric(relativeTo: .body)` and hands
it to `ListTypography.dynamicTypeScale`; the user's size and the system's compose rather
than one cancelling the other. The controls themselves are pinned to `.font(.body)` —
they're chrome, not list content, and the bottom bar's `.title3` propagates into a
popover otherwise.

The popover hangs off a new `textformat.size` button at the right of Pane 2's bar, laid
out as the reader's twin. `UITest.dismissPopover` taps well inside the content area and
waits for the popover to actually go: a corner tap misses the dimming view, and a
popover still up swallows the next tap and fails as an unhittable row somewhere else.
The independence test relaunches between the two panes rather than dismissing twice,
which checks persistence in the same pass. Full suite green on iPhone 17 Pro and macOS.

### #11 — Pane 1 hides what has nothing unread ✅ 2026-08-06

Under the unread filter, a feed with no unread articles leaves the sidebar, and a
category leaves with its last unread feed. Under show-all, everything is drawn.

**One filter, one owner.** The toggle already lives on `ArticleListModel.readFilter`;
`FeedSidebarView` reads it off `environment.articleList` rather than mirroring a copy
into `SidebarModel`. A mirror would need syncing at every place the toggle is tapped,
and `@Observable` already redraws Pane 1 when Pane 2's filter changes.

**Filtered at draw, not at load.** `SidebarModel.visible(categories:…)` and
`visible(feeds:…)` are pure functions over the tree `load()` built, so flipping the
filter costs no store round trip and every count still comes from the one
`unreadCounts()` call. They're `nonisolated static`, which is what makes the hiding
rules testable without a store — five cases in `SidebarModelTests`.

**The selected row is pinned.** Reading a feed's last article would otherwise pull its
row out from under Pane 2, which is still scoped to it — and take the way back with it.
A selected feed survives at zero, a selected category survives at zero, and a category
holding a pinned feed survives so the feed stays reachable.

**The empty tree says which empty it is.** A `Feeds` header over blank space reads as a
load that failed rather than a queue that has been cleared, so `sidebar.empty` draws
"Nothing unread" when the cache has feeds and "No feeds yet" when it doesn't.

`testEmptyCategoryShowsNoArticles` now flips Pane 2 to show-all before reaching for
`Empty Shelf` — the fixture category exists precisely because it has nothing, so it is
hidden by default now. The new `testUnreadFilterHidesEmptyCategory` walks both halves,
asserting absence with `exists` rather than `waitForExistence`. Full suite green on
iPhone 17 Pro and macOS.

---

### #13 — The headline opens the original article ✅ 2026-08-06

Tapping the reader's headline hands the article's URL to the user's default browser.
The issue asks for the browser rather than an in-app web view: the cases that need it
are an embedded video the feed dropped and every extractor having failed, and both want
the real page with its own chrome.

**`@Environment(\.openURL)`, not `openExternally`.** `ArticleWebView.Coordinator` already
has a `UIApplication`/`NSWorkspace` pair for links tapped inside the body, but that only
exists because a `WKNavigationDelegate` is not a `View` and has no environment to read
from. The header is a `View`, so it gets the one-call form with no `#if` and no second
copy of the platform split.

**A small outbound arrow marks it.** This shipped without one first, on the argument that
nothing else in the reader announces itself. Wrong call: a plain-styled `Button` is
pixel-identical to the `Text` it replaced, so with no glyph the only person told the
headline does anything is a VoiceOver user, and everyone else finds it by accident.
Settled by building both and screenshotting them side by side on the simulator.

`arrow.up.right`, **concatenated into the same `Text` as the words rather than sat beside
them in an `HStack`.** Concatenation is what keeps it on the last line's baseline and lets
it wrap with the words; an `HStack` pins it to the trailing edge of the whole four-line
block, out by the margin with nothing beside it. It carries `Typography.readerByline` so
it doesn't scale to headline size and become the loudest thing in the header, and
`Palette.secondaryText` so it reads as a mark rather than a word. Header height is
unchanged — it lands in space the short last line already had.

**The glyph forces an explicit `accessibilityLabel`.** An `Image` inside a `Text` brings
its own description with it, so without one VoiceOver prefaces the hint with "arrow up
right". `headlineString` is the words alone, used both as the label and as the thing the
glyph is appended to.

`titleText(showsLinkGlyph:)` is the chrome both branches share, so only the glyph differs
between a linked headline and an unlinked one. It takes
`.frame(maxWidth: .infinity, alignment: .leading)` — the headline keeps the wrapping room
it had as a bare `Text`, and the short last line's trailing space becomes tap target
rather than a hole. The `lineLimit(4)` note stays with it: `.fixedSize` here is what
inflated the whole reader on macOS.

An article with no link is the bare `Text` with no glyph — not a dead button advertising
a tap that goes nowhere. The split `shareButton` already makes.

`testReaderTitleIsAnActivatableWayOutToTheBrowser` asserts `elementType == .button`,
hittability, and that the label doesn't contain "arrow" — the last one is what notices
the explicit `accessibilityLabel` being dropped. It **does not tap.** Activating it would
put Safari in front of the runner and leave the rest of the suite driving a browser. A
plain-styled button is pixel-identical to a `Text`, so the element type is the only thing
on screen that would notice the wiring being dropped. `UITest.element` matches `.any`, so
the four existing `reader.title` assertions are unaffected by it no longer being a
`staticText`.

Both platforms build clean. Full suite green: 401 unit tests, 29 UI tests on macOS, UI
tests green on iPhone 17 Pro.

**The iOS UI-test runner fails to launch at random.** Three runs across this work died on
`FBSOpenApplicationServiceErrorDomain Code=1 … "Simulator device failed to launch
Honk-Tech.PondscrollUITests.xctrunner"` with no failing assertion, and each passed on
rerun. It is simulator infrastructure, not the suite — don't chase a red iOS run until it
reproduces twice.

### #19 — Pick which app icon to use ✅ 2026-08-06

Settings offers Dark or Light for the home-screen icon, defaulting to Dark — the dusk
art the app already ships as its primary icon.

**The app did not actually have two icons when this started.** There was one
`AppIcon.appiconset` with `Pondscroll_DarkLogo.png` in the default, dark *and* macOS
512@2x slots — three byte-identical copies — and `Pondscroll_LightLogo.png` sitting in
the **tinted** slot. That last one was a bug on its own: the tinted slot expects
grayscale art iOS recolours, so a full-colour dawn scene went there to be desaturated
into mush on a tinted home screen. The light art moved out into its own
`AppIconLight.appiconset` and the tinted entry was dropped rather than refilled — with
no entry iOS derives a tinted rendering from the default image, which is what it does
for every app that doesn't supply one.

**`ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES[sdk=iphone*]`, conditioned on the SDK.**
Alternates are an iOS concept; naming one unconditionally asks the macOS catalog
compiler to find mac idioms in a set that deliberately has none.
`ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS` is the other half — without it the
alternate is compiled but never reaches `CFBundleAlternateIcons`, and
`supportsAlternateIcons` stays false with no error anywhere.

**macOS gets no row at all.** `setAlternateIconName` is UIKit's. AppKit's nearest thing,
`NSApplication.applicationIconImage`, changes the Dock tile alone — Finder, Launchpad
and Spotlight keep the shipped icon, and the change reverts on the next launch. One icon
out of four is worse than not offering it, so `AppIconChanger.isSupported` is false there
and `appearanceSection` doesn't draw the picker. **The value is still stored and still
mirrored**, so a Mac in the iCloud set never drops a choice an iPhone made.

**Intent and effect are separate, on the retention slider's pattern.** `AppSettings.appIcon`
stores; `AppEnvironment.applyAppIcon()` applies. `AppSettings` importing UIKit would make
the setting unreadable on the Mac and untestable everywhere. `AppIcon.dark` maps to a
**nil** alternate name, because that is how UIKit spells "the primary icon" — handing it
the string `"dark"` fails the call at runtime, not at build time.

**Three callers, all needed.** The picker's `onChange`, so a tap lands; `RootView.task`,
so a choice iCloud carried from another device reaches this one's home screen at launch;
and the iCloud observer, for a change arriving while the app is open.
`AppIconChanger.apply` returns early when the icon is already right, which is what stops
the two launch-time callers stacking alerts.

**iOS shows "You have changed the icon for Pondscroll" on every successful swap** and
there is no supported way to suppress it. The Appearance footer says so rather than
letting it read as a bug. It is also why `applyAppIcon()` returns early under UI test —
an unasked-for system alert over the runner would fail whatever assertion came next in
an unrelated test — and why `SettingsRoundTripTests.testAppIconChoiceSurvivesRelaunch`
tests the setting's round trip rather than the icon itself.

`alternateIconReachedTheBundle` is iOS-only and asserts `supportsAlternateIcons`. Nothing
else in the suite notices the build setting being dropped: the enum, the storage and the
picker all keep working, and only the tap stops doing anything.

`CloudSettingsStoreTests` counted 8 mirrored scalars and now counts 9 — the count is
there so a new synced key has to be added deliberately.

Both platforms build clean. 407 unit tests, 30 macOS UI tests, iOS UI tests green on
iPhone 17 Pro.

#### Addendum — the two pickers needed naming

Shipped with the theme picker and the icon picker stacked under one "Appearance" header
and no labels between them, which read as `Automatic|Light|Dark` above `Dark|Light` with
nothing saying what either was. A segmented `Picker` in a `Form` hides its label on iOS,
so the labels were there in the code and invisible on the only platform that draws both.

Each picker now sits in a `VStack` under a `Text` — "App Theme" and "Icon Theme" — which
is the retention slider's arrangement rather than a new one. **The `Picker` keeps its
label and gains `.labelsHidden()`** instead of losing it: hiding is visual only, so
VoiceOver still announces which of the two it is, and macOS stops drawing the name twice.

`AppIcon`'s cases were reordered to Light before Dark so the shared words line up with
the theme picker above. The default is still `.dark`, which now means the default is the
*second* case — `appIconCasesRunLightToDark` pins both facts, because reordering an enum
looks free and this one is load-bearing twice over.

408 unit tests. Both platforms screenshotted: iOS shows both rows, macOS shows App Theme
alone with the short footer.

### #5 — Removing an account clears the cache ✅ 2026-08-07

This is the fix for the Chunk 10 addendum above — *the feed tree does not survive an
account switch*. That note documented starting from an empty cache as the way to change
instances, on the grounds that a store trying to detect a switch would be guessing. It
doesn't have to guess: the app knows which account it is signed into, so the switch is
observable at the one place it happens.

**Settings grew a destructive "Remove Account" row**, below Change Account and absent
while `needsAccount` — there would be nothing to remove, and the sign-in sheet is already
up. It goes through an alert that names what goes, because deleting the cache can't be
undone and a mistap is one row away.

`SwiftDataStore.deleteEverything()` empties all four models in one save. Articles before
feeds, so the pass over articles isn't walking rows a `Feed` cascade has already taken.
It is deliberately not `prune`: retention keeps unread articles at any age, and this is
the one case where that rule doesn't apply.

**`AppEnvironment.purgeCachedData()` is the whole operation**, and the store is only the
bulk of it. Extracted full text and AI summaries are columns on `Article`, and a
downloaded favicon is a column on `Feed`, so all three go with the rows. What is left is
the state held *outside* the store: `FaviconLoader`'s per-launch lists, the last-synced
stamp in `UserDefaults`, and Panes 1 and 2, which read the store on demand and observe
nothing — an empty cache is only on screen once they have been told to look again.

**Settings and the service API keys are kept.** The keys are a subscription to another
service entirely and have nothing to do with which FreshRSS account is signed in; wiping
settings would also push the defaults out over iCloud to every other device.

**A changed account purges; a changed password does not.** `isDifferentAccount` compares
the server and the username and ignores the password, so rotating an API password keeps
the cache — those are the same articles on the same server. It is read before the
Keychain write and acted on after the login succeeds, so a typo in the address can't cost
the cache the working account still needs. Static and `nonisolated` so the rule is
testable without a network stub: `signIn` builds its own `GReaderClient` and there is no
session to inject.

**`cacheGeneration` is what pops the reader.** Pane 3 holds an `ArticleSnapshot` rather
than reading the store, so nothing else would tell it the article is gone; `RootView`
watches the counter and clears `path` and `selection` back to the launch state. Sign-out
also assigns the one sheet slot to `.account` — Settings is swapped out for the sign-in
sheet, which refuses to dismiss while there is no account. The Settings button
deliberately does **not** `dismiss()` on its way out: that would clear the slot that was
just assigned.

`AccountRemovalTests` is 11 tests over the store wipe, the identity rule and a real
`AppEnvironment` built on an in-memory container with an `InMemoryCredentialStore` — the
first test in the suite to construct one. Two of them assert what *survives*, which is
the half a purge is most likely to get wrong.

420 unit tests, both platforms build clean, `SettingsRoundTripTests` green on iPhone 17
Pro. The Remove row is hidden under UI test, which has no account.

**The simulator wedged mid-run again** — every launch after the first returned
`FBSOpenApplicationServiceErrorDomain Code=1 … Busy ("Application failed preflight
checks")` with no failing assertion, through a `simctl shutdown all`. `simctl erase` on
the device cleared it. Same class of infrastructure flake as the #13 note; don't read it
as a red suite.

### #12 — Keep read items ✅ 2026-08-07

Reeder Classic's "Keep read items" picker, and the fix for why Chunk 7's slider read as
if it did nothing.

**The slider pruned on the wrong clock.** `prune(readBefore:)` filtered
`isRead && crawledAt < cutoff`, so "keep read articles for 3 days" meant *three days
after the server crawled it*. Feeds routinely hand over posts that are already a week
old, so reading one and watching it vanish at the next sync was the ordinary case, not a
corner. `Article.readAt` had been on the model since Chunk 2 and written on every real
read transition; nothing had ever consumed it. It does now.

The [`publishedAt` vs `crawledAt` note](02-implementationPlan.md#data-model-swiftdata) was
not wrong, only narrower than it read: its objection is that the *feed* controls
`published`. `readAt` is generated locally and no feed can reach it.

**`RetentionPolicy` is `Int`-backed and the raw value is the day count**, so the existing
`cache.retentionDays` key, its `Double` storage and its iCloud mirror needed no migration
at all. `always` is `-1` — chosen over `Int.max` because the key is a `Double` and always
has been. A stored number no case names snaps to the *nearest* case rather than the
default, and **ties go to the longer window**: 5 days sits exactly between 3 days and a
week, and rounding down deletes articles at the next sync while rounding up only keeps
them. The first version picked the shorter side by accident — `min(by:)` returns the
first minimal element — and a test caught it.

**The read backfill is back, and Chunk 5's decision is overturned.** That decision argued
no backfill could survive a 30-day cap; **Always** removes the premise. `ot` returns for
this one call. Every BazQux objection to `ot` is about the *unread* pull, where a missed
item is data loss — that pull still sends no `ot` at all, and there is now a test
asserting both halves in one place.

**The retention policy is the backfill depth, and there is deliberately no second
setting.** The GReader API carries no read timestamp, so an article that arrives already
read has to be stamped with something, and `DTOMapping` stamped `.now`. Left that way the
two halves would have fought forever: a backfilled article would get a full window from
the moment it was fetched, age out, be re-fetched by the next backfill, and be re-stamped
`.now` again. Stamping the crawl date puts both on one clock and the store settles.
`SyncEngine` reads the window off `CachePruner.currentPolicy` rather than holding a second
copy. The oscillation test — sync twice, assert the count is stable — is the one worth
keeping.

**Backfill runs between `reconcile` and `prune`.** After reconcile, because reconcile is
what marks read-by-absence and would otherwise stamp `readAt = .now` on the ids it saw;
`setRead`'s existing `isRead != isRead` guard is what preserves the crawl date, but only
for a row already in the store. Before prune, so a backfill that has drifted outside the
window is cleared in the same sync. Its failures are swallowed into
`SyncReport.backfillFailure` — it fills a convenience view, and everything correctness
depends on is committed before it runs.

**One SwiftData trap, and it cost a test.** `delete(model:where:)` is a bulk delete run
against the store, not a pass over the context's objects, so it cannot see an unsaved
change. The pass that repairs pre-#12 rows with no `readAt` has to `save()` before the
delete or every row it just stamped is still nil to the predicate. The `#Predicate` risk
flagged in the plan turned out not to be one: `if let` inside `#Predicate` compiles and
works, so no fallback to two deletes was needed.

**Settings lost the slider.** Eight options is past what a segmented control holds, so it
is a `Picker` labelled "Keep Read Items". The footer now names the deletion — the old one
listed two things that *don't* happen and left the reader to infer the one that does,
which was the other half of why the control read as inert. It also says plainly that the
window can't reach behind the install.

A bonus: [the Chunk 10 note about `adjust(toNormalizedSliderPosition:)` never reaching a
slider's ends](02-implementationPlan.md#chunk-10--ui-tests-and-polish) no longer applies
here. Picker taps hit the value they name, so `Always` and `Never` are directly testable.

441 tests green on macOS, both platforms build clean, and the Settings UI test passes on
iPhone 17 Pro — the picker resolves under the identifier the slider used, so that test
needed only its message reworded.

**The live suites ran against the dev account and the backfill holds up.** FreshRSS
returns read items on an unfiltered `stream/items/ids` and tolerates `ot`. Getting a real
answer took two goes, and both failures are worth recording because they're the shape of
mistake that reads as a pass:

- **`SyncLiveTests.Rig` built its engine with no pruner**, so no policy, so no backfill.
  The first live backfill test exercised nothing at all and passed. Its own printed output
  is what gave it away — `backfilled bodies: 0`. The rig now takes a `policy:` argument.
- **The dev account has an empty read set**, so even once the rig was fixed there was
  nothing for the backfill to find and the test still proved only that the server tolerates
  `ot` — not that it answers with read items.

The test that settles it marks one article read, confirms a fresh store *without* a policy
cannot see it, then confirms a fresh store *with* one recovers it: read on arrival, and
stamped `2026-08-07 15:23:22 +0000`, its crawl date rather than `.now`. That is the
oscillation guard verified against a real server rather than a fixture. The account was
restored and checked at 98 unread both before and after.

**A live test that mutates the account has to `await` its restore.** The first version put
it in a `defer` as a detached `Task`, which races the test process's own exit. It happened
to win — which is exactly the kind of pass that means nothing, and the cost of losing is an
article left read on the shared account. Restoring explicitly on both the success and
failure paths is the fix.

**Re-reading `01-SyncBestPractices.md` afterwards found a real bug, and it was the doc's
silences rather than its advice that pointed at it.**

Two things that document never actually establishes: every logged `ot` in it is on
`stream/contents`, the single logged `stream/items/ids` call carries none, and Alkarex's
suggestion to use `ot` there is explicitly hedged — "*I think* it should be". Chunk 3 had
already caught that document describing a server other than FreshRSS (the expiring edit
token), so the backfill's whole date bound rested on an untested assumption. Measured
directly: the same pull returns **98 / 98 / 25 / 0** ids at no bound / −30d / −1d / −1h.
FreshRSS honours it, and there is now a note in the plan saying so.

The bug was next to it. **The backfill pulled `s=reading-list` with no `xt`**, because
there is no `xt` for "exclude unread" — so it listed every unread id too, and `r=n` puts
those first. `maxReadBackfillIDs` is a shared budget in that form, so an account with more
unread articles than the budget backfills *nothing*, and the bigger the backlog the more
completely it fails. Exactly backwards. `s=user/-/state/com.google/read` turns out to work
on FreshRSS, return only read items, and honour `ot` — verified on the dev instance by
marking one article read and watching that stream go 0 → 1. `backfillBudgetIsNotSharedWithUnreadIDs`
pins it with three unread against a budget of two.

**One divergence from the guidance is deliberate.** Alkarex says read items should be
fetched "only when refreshing from the *all articles* view". Pondscroll's sync is global
and doesn't know Pane 2's filter; wiring that in would make a sync's request shape depend
on UI state. The cost is one `stream/items/ids` per sync — the endpoint the same document
calls cheap, as against `stream/contents`, which the backfill only reaches for genuinely
missing bodies. Steady state is one ids request and zero content requests, which the live
convergence test pins at `0 backfilled, 0 fetched` on a second pass.

The `ot` value also diverges: Alkarex suggests the oldest local entry's time, or the last
read-including sync's. Both are incremental and depend on remembered state. `now − policy`
is stateless, so every sync converges on the same set and a gap left by a failed sync heals
on the next one rather than persisting.

---

### #25 — Reading progress meter ✅ 2026-08-07

A 3pt accent line along the bottom inside edge of the reader's glass capsule, showing how far
through the article the reader has scrolled. The issue's screenshot marked three candidate
places and asked for the bar first, because it costs no vertical space; that is where it went.

**The measuring half is JavaScript, and it had to be.** Chunk 6's reader body is a `WKWebView`,
so there was no scroll offset in Swift at all — `ArticleReaderView`'s own header said as much.
The obvious route, KVO on `webView.scrollView.contentOffset`, is iOS-only: macOS exposes no
equivalent scroll view, so it would have meant one code path that works and one that cannot be
written. A `scroll` listener posting to a `WKScriptMessageHandler` is the same code on both.

It is a `WKUserScript` at `.atDocumentEnd` rather than a line in `ReaderDocument.html`, which
means the full-text toggle's reload re-runs it for free and the document's identity never has to
know the meter exists.

**The script does work on macOS, which was the open risk.** Every platform split this project has
hit showed up there and nowhere else, so it was not safe to assume. Proving it took a detour: the
fixture article does not scroll in a full-height Mac window, so the meter is correctly absent and
the check was inconclusive either way. Growing the text to its maximum through the reader's own
typography control forces the document past the viewport, and the meter appears — which also
exercises the `ResizeObserver` path, because a font change moves `scrollHeight` without producing
a single scroll event.

**`.accessibilityValue` on a plain element gives macOS nothing.** The first shape set a label and
a value on the drawing itself. On iOS that reads correctly; on macOS the accessibility tree
showed `Other … label: 'Reading progress'` and no value at all — AppKit has no `AXValue` on that
role to put it in, so VoiceOver would have announced the meter without ever saying where in the
article it was. `.accessibilityRepresentation { ProgressView(value:) }` fixes it on both, because
both platforms map a `ProgressView` to a progress indicator; the drawing stays exactly what it
was and none of the `ProgressView` is ever rendered.

The two platforms then *type* that value differently, and neither is wrong: macOS hands back the
fraction as a number, iOS formats it as a percentage string. The UI test accepts either, because
asserting one shape would have passed on this machine and failed on the other for no defect.

**`app.frame` is `(inf, inf, 0, 0)` on macOS.** A frame-containment assertion against it is
vacuously false, which is how the first version of the UI test failed — on `reader.bar.read`,
a button that was perfectly fine. `LayoutTests` already had this fenced inside `#if os(iOS)`;
`isHittable` is the portable spelling and is the better assertion anyway, since "the meter did
not cover a control" is what actually needed pinning.

**Clearing the meter on reload has to be deferred by a turn.** The reset lives in
`ArticleWebView.sync`, which is the one place that knows a reload is starting — resetting in
`ArticleReaderModel.open` instead would need the same line in `toggleFullText` and `extract`, and
would still leave the gap before `.atDocumentEnd` fires. But `sync` runs from `updateUIView`, and
the meter reads that value in the very body being updated, so writing it inline is SwiftUI's
"modifying state during view update". A `Task` hop is still far ahead of the document parsing.

**The horizontal inset is what keeps the glass intact.** The obvious spelling is a full-width
overlay with `.clipShape(.capsule)` on the bar so the line's ends follow the corners — but that
puts a clip on a glass effect, which renders from what is behind it. Insetting clear of the curve
means only the meter is ever clipped, by its own capsule, and the bar is untouched.

**What is deliberately not tested.** The UI test asserts the bar's controls stay hittable and that
the meter, when present, carries a fraction. It does not assert the line *moves*: driving a
`WKWebView`'s scroll from XCUITest and reading a value back is the flakiest thing available here.
The clamp and the `-1` sentinel are pinned in `ArticleReaderModelTests` instead, and the line
tracking the thumb was verified by hand on the simulator.

457 unit tests green on macOS, both UI targets green on iPhone and Mac, and both platforms build
clean.

**Follow-up, same day — the line overran the capsule.** At 100% its ends poked out past the
bubble's outline, which Eric caught with a screenshot. The cause is that the meter sits at the
*bottom* of the bar, where a capsule's outline has already started curving inwards: `Spacing.small`
clears the sides at the bar's mid-height and is too wide down there. No literal fixes it either,
because the inset that fits depends on the corner radius, which is half the bar's height, which
moves with Dynamic Type. It is now solved from the capsule's own circle at the line's bottom edge —
`radius - sqrt(radius² - (radius - gap)²)`, plus a point of daylight.

**Masking the overlay with the bar's `Capsule` was the first fix and it was worse.** It fits at
every size, but it makes the overlay cover the whole bar — and an accessibility element that size
shadows every button underneath. The UI test failed on `reader.bar.read` being unreachable, and
`.allowsHitTesting(false)` did not clear it: XCUITest's `isHittable` is an accessibility hit test,
not a touch one. That the test caught this at all is the argument for having written it, since the
bar still *looked* perfect in a screenshot.

---

### #26 — Article stats ✅ 2026-08-07

The article's word count and estimated read time in the reader's byline, and a Words Per Minute
setting under a new **Reading** heading that makes the estimate personal. `ReadingEstimate` and
`ReadingSpeed` are new in `Features/Articles`; the reader, `AppSettings` and the Settings screen
are the three places that changed.

The byline now reads `Ada Lovelace · 1,234 words · 5 min read`, and **the feed's title came off
it**. It is the reader's `navigationTitle`, pinned at the top of the screen while the byline
scrolls away with the header — so the line was spending width on the one fact that is never off
screen. `sourceName` is untouched where the toolbar uses it.

**The count costs no extra reload**, which was the thing worth getting right. The header is baked
into the document, so anything that changes the byline forces a reload — but the count is taken
from `model.bodyHTML` in the same expression that hands that string to `ReaderDocument.html`, so
it is known before the document is built. The full-text toggle already changes `documentID`, so
extracted text is recounted for free and correctly: it is a longer article than the feed's summary.

**The count goes through `ArticlePlainText`, which Chunk 9 wrote for the summarizer.** Counting
`bodyHTML` directly would count `<div`, `class="wp-block-group"` and every URL in every `href` as
words — on a modern feed body the markup can outnumber the prose several to one, and the test that
pins this counts three words in a fragment that has twelve whitespace-separated tokens.

**Minutes round up, with a floor of one.** A 40-word link post is not a "0 min read", and
truncation calls a 1,200-word article four minutes at 250 wpm when it is nearer five. Ceiling is
what the WordPress plugin Eric already reads his estimates from does, which is the calibration the
issue asked to match.

**`ReadingSpeed` is presets, not a free number**, for the reason `RetentionPolicy` gives: every
value is reachable by a tap that names it. It carries `nearest(toWordsPerMinute:)` even though
nothing has written the key yet — it is mirrored through iCloud, so another device's build can
send a rate no case names, and snapping beats resetting someone to the default.

**Reading speed is mirrored.** How fast someone reads is a property of the person, not of the
machine they picked the article up on. `CloudSettingsStoreTests` counts `Key.synced` deliberately
and failed until the count went from 9 to 10 — the test doing its job.

**Changing the rate with a reader open reloads the document** and drops the scroll position,
because the byline is part of the document. Accepted rather than solved: the alternative is
lifting the stats into native chrome, giving up the scroll-away header Chunk 6 deliberately built,
for something that happens when someone changes a setting they will change about once.

**The planned UI test was dropped, and the plan was wrong to ask for it.** It said "the same shape
as the retention picker's test"; the retention picker has no test, because `Menu` does not open
under XCUITest on macOS and a menu `Picker` is a `Menu`. An iOS-only round trip would pass on one
machine, which is the trap Issue 25's accessibility value had already sprung. The round trip is
asserted in `AppSettingsTests` instead.

467 unit tests green on macOS, both UI targets green on iPhone and Mac, and both platforms build
clean.

**Still owed: an eyeball on the byline itself.** It is drawn by WebKit and nothing in the suite
reads its text. Driving the Mac build by hand from a script is blocked at the OS — `osascript` is
refused permission to send keystrokes to the app — so opening an article is the check.

### #27 — Placeholder text in the Mac's form fields ✅ 2026-08-07

The hints in the account sheet and in Settings' service rows now draw as grey placeholder inside
the box on the Mac, the way they always have on iOS, and clear on the first keystroke.

**The platform was not the bug — the argument was.** `TextField("rss.example.com", text:)` passes
that string as the field's *label*. iOS has no room for a label beside a full-width grouped row so
it folds it into the placeholder; macOS has `Form`'s leading label column and drew it there, in
label colour. Both platforms were right about what they were given. The fix is `prompt:`, which is
the in-field grey text on both, plus `.labelsHidden()` so iOS looks exactly as it did and the Mac
loses the leading column rather than gaining a second piece of text.

**The labels were written properly rather than dropped.** `TextField("", text:, prompt:)` gives
the same pixels for less typing and leaves VoiceOver reading the hint, or nothing. The five fields
are now named "Server address", "Username", "API password", "<service> URL" and "API key", hidden
visually and spoken.

**A stored FiveFilters key shows `••••••••••`** where `"A key is stored"` used to be — state as
appearance rather than as prose in a placeholder's slot. It is still only a prompt: the view has
never read a key back out of the Keychain, `hasStoredKey` asks whether the item exists and not for
its data, and the field's own text stays empty until someone types. **The run is a fixed ten**, not
the key's length, which would put the secret's size on screen for a passer-by.

**`ArticleListView`'s search field was deliberately left alone.** It is `.plain` and outside a
`Form`, where macOS already renders the title as the placeholder — the one field in the app that
already looked the same on both platforms, and the one that would have regressed if the change had
been applied by search-and-replace.

**Nothing to test, and nothing broken.** No assertion anywhere reads these strings and every UI
test addresses these fields by identifier, so the suite is unchanged: 467 unit tests green on
macOS, project builds clean. The check that matters is opening Settings and the account sheet on
both platforms and looking at them, which is what the issue was.

### #32 — Reading position and open article lost when switching between apps ✅ 2026-08-08

Pondscroll now writes down what is on screen and puts it back: the selected feed or category,
Pane 2's unread/all filter, the article the reader had open, and how far through it the reader had
scrolled.

**The app was not "returning to the default screen" — it was being killed and relaunched.** iOS
suspends a backgrounded app and reclaims its memory whenever it wants; a reader holding a
`WKWebView` full of images is a large, obvious target. Nothing in `RootView` survived that,
because nothing was ever written down: `selection` and `path` were plain `@State`, the sticky
article was in memory, and the scroll fraction the progress meter had been measuring since Chunk 11
was drawn and thrown away. Marking the article read on open is by design and was never the bug — it
is what then hid the article from the unread list, which is why the loss felt total.

**Two stores, because the two halves have different lifetimes.** The navigation state is three
strings in `UserDefaults` behind `ReadingSessionStore`; the scroll fraction is
`Article.readingProgress`, an optional attribute on the cached article. An optional is what makes
that a lightweight migration — a new non-optional attribute would have needed a `VersionedSchema`
and a migration plan for one `Double`.

**Neither is mirrored through iCloud, and that was a deliberate answer to a real question.** Every
other setting is mirrored, because a preference belongs to the person. Where you stopped reading
belongs to the screen in front of you: two devices open on two articles are not in disagreement,
and mirroring would make them fight over one slot mid-scroll. `ReadingSessionStore` is handed the
plain local store rather than the iCloud-backed one, so the choice is structural rather than a
convention to remember.

**`Article.apply` leaves `readingProgress` alone**, alongside `extractedHTML` and `aiSummary`. A
sync that reset it would take the user's place away on a timer — the same defect, arriving by a
slower route.

**The fraction is written at the edges of a reading, never per frame.** The document reports once
per animation frame while a finger is moving; a SwiftData save at that rate would be the most
expensive thing in the app. `flushScrollProgress()` runs from `open(_:)`, the reader's
disappearance, and the app leaving the foreground — the last is the one that matters, since a
suspended app is what gets killed. A `nil` fraction writes nothing rather than clearing the stored
one: nil means "nothing measured", not "back at the top".

**Restoring the offset had to be a window, not a scroll.** `scrollHeight` is still growing when a
document finishes loading — images arrive afterwards — so a single `scrollTo` at `didFinish` lands
short of where the same fraction of the finished document is. The restore re-applies its target on
every `ResizeObserver` tick for three seconds, and stops early on a real gesture, because
correcting the landing by hand is exactly when a scroll the app performs next would be worst.
Progress reports are suppressed while it runs, so the meter can't report 0 and have that saved over
the position being restored — which also means the restore has to be guaranteed to end, hence the
timeout.

**Pane 2 pushes the restored article; `RootView` does not.** Assigning `path` from the launch task
worked on an idle machine and not on a busy one, which is the worst shape a bug can have:
`navigationDestination(for:)` is declared inside `ArticleListView`, a collapsed split view doesn't
build its detail column until the selection points at it, and a path element whose type has no
destination registered is dropped with a console line and no reader. `RootView` now hands the id
over and Pane 2 pushes it from its own `task` and `onChange` — the view is on screen, so its
destination is. **This was caught by the UI test failing in the full run and passing when run
alone**, which is the only reason it isn't a shipped intermittent bug.

**`RootView` also needed a token, not a flag.** Assigning `selection` fires the `onChange` that
empties `path` so a scope change can't strand the reader in the old scope — that would erase half
of a restore. `onChange` runs on the next view update rather than at the assignment, so a flag
cleared when the restore returns can be cleared before the handler ever reads it. The token is
consumed by the one change it was set for, whenever that arrives.

**`UITest.openArticleList` had to learn that a launch can land anywhere.** It waited on Pane 1,
which is now off screen on a phone whenever a scope was restored — the collapsed split shows
whichever column the selection points at. It waits on any of the three panes and closes a restored
reader, in one place rather than in each test that happens to have opened an article before
relaunching. Four existing tests failed on this and were right to.

**The scroll offset itself is not UI-tested, and cannot be.** A UI-test launch runs on an in-memory
container, so the cache the fraction lives in dies with the process — there is no way to write one
in the first launch and read it in the second. The write, the read and the script are unit-tested;
the round trip needs an eyeball on a real device.

496 unit tests green on macOS, 35 UI tests green on iPad, 33 green plus 2 skipped on iPhone, and
both platforms build clean. **The Mac UI target could not be run**: the runner fails at
`Timed out while enabling automation mode` before any test starts, which is the same OS-level
automation permission that blocked driving the Mac build by hand for #26.

### #31 — Where the progress indicator goes ✅ 2026-08-08

The reading progress meter now has a three-way setting under Reading — **Disabled**, **Top** (the
new default) and **Bottom** (where it has been since #25) — mirrored through iCloud like every
other preference about how someone reads.

**The issue's screenshot decided the shape, and the prose alone would have got it wrong.** "Between
the feed name and the article pane, could be a floating element" reads like an overlay on the
document; the marked-up region is a band across the full width of the window, under the pinned
toolbar and above the article's own date line. So Top is a `.safeAreaInset(edge: .top, spacing: 0)`
— it takes the meter's 3pt from the body instead of covering the first 3pt of it, and it is one
code path on all three platforms, the argument this file's header already makes for the bottom bar.
`spacing: 0` is load-bearing: the default is the system's, which would leave a gap under the
toolbar in the two placements that draw nothing there.

**None of the bottom meter's geometry carried over**, and trying to share it would have been worse
than writing it twice. That one is inset by a solved capsule curve so its ends don't overrun the
glass bubble; a full-width band has no outline to fit inside and is a plain leading-aligned fill.
The only thing they share is `progressMeterHeight`, so a reader who moves the setting sees the same
line.

**`disabled` hides the view and nothing below it.** The obvious economy — stop injecting the script
when nobody is looking — would have broken #32 silently: `scrollProgress` is also what
`flushScrollProgress` saves as the reading position, so turning the meter off would have quietly
turned off the place-keeping too. The placement is read in `ArticleReaderView` and nowhere lower.

**The default flipping to Top changed what an existing test was watching.**
`testReadingProgressMeterDoesNotDisplaceTheReadersBar` is a claim about the *bottom* placement, and
it had been relying on that being the default. It now selects Bottom through the picker, which is
also what proves the picker works.

Three things the UI tests taught:

- **Setting a placement has to end on Pane 2.** `openSettings` walks back to Pane 1 on a phone to
  reach the gear, so a helper that stops at `closeSettings` leaves the caller on the sidebar and its
  next `openFirstArticle` finds no rows. Both new tests failed that way first; `setProgressPlacement`
  now returns through `openArticleList`.
- **A negative assertion needs the document to scroll first.** "No `reader.progress` exists" is
  vacuously true in a window taller than the article, which is the common case on the Mac. The
  enlargement dance that `#25` wrote inline moved into `UITest.enlargeReaderTextToMaximum` so the
  Disabled test can borrow it, and the text size is a setting, so it survives the trip back through
  Settings and the Top half of the test inherits a document that still scrolls.
- **Top and Bottom draw the same element with the same identifier**, so only position tells them
  apart — the test compares the meter's `maxY` against the bar's read button rather than asserting
  it exists twice.

**One unrelated test was fragile and this is what exposed it.**
`LayoutTests.testVersionIsVisibleInTheSidebarAndInSettings` scrolled to `settings.about.version` and
then asked whether `settings.about.build` merely `exists`. A `Form` is lazy, so the row under the
one that stopped the scroll may not be built yet — adding a picker row above the About section
moved where the scroll came to rest on the iPad and the build number "vanished". It scrolls to that
row now. Nothing about the version feature was wrong.

**The Mac UI target ran, for the first time since #26.** It needs someone signed in at the machine
— the `Timed out while enabling automation mode` failure that has blocked it is the OS asking for
an automation permission nobody was there to grant. Worth remembering the next time it "can't be
run": the answer may be to ask Eric to be present rather than to skip the platform.

Running it found the one real defect in this issue. **`meter.frame` is `(inf, inf, 0, 0)` on
macOS** — the same nothing `app.frame` gives there — so the assertion that Top lands above the bar
was not merely unhelpful on the Mac, it failed. It is fenced to iOS now, the way `LayoutTests`
fences its own frame check, and macOS keeps the pair either side of it: no meter when disabled, one
when not.

**Top was then looked at on the Mac with a screenshot**, taken by scrolling the document in a
throwaway run of the same test and dumping `XCUIScreen`: the accent band spans the full window width
directly under the unified toolbar, above the article, with the body scrolling beneath it. That is
what the issue's iPhone screenshot asked for, on the platform whose toolbar is built differently.

500 unit tests green on macOS, 36 UI tests green on iPad, 34 green plus 2 skipped on iPhone, 31
green plus 4 skipped on the Mac, and both platforms build clean.

### #30 — Test suite audit ✅ 2026-08-08

The audit itself was written the night before as proposals only. This is the pass that decided each
one. Three tests were cut, five were kept on the record, and the one real coverage gap was closed in
the runner rather than in a test.

**Three cut, from `DesignTests`:** `spacingIsOnGrid`, `spacingIsOrdered` and `sidebarWidthsAreCoherent`.
Each compared constants against constants declared beside them in the same module, so the only
change any of them could catch was one made in the same edit that would have updated the assertion.
The suite docstring went with them — it still called the file "Chunk 0 smoke tests… to prove the
test harness is wired up", ~475 tests after that stopped being the question, and the file now holds
the article-list type scale, which is real coverage. `tapTargetIsAccessible` stays: it is weak in the
same way, but 44pt is an accessibility floor rather than an internal consistency check.

**The four "redundant" UI tests were kept, and the reason is now in the file.** The audit paired each
with a model test that proves the same rule. That pairing is exactly why they are worth their launch:
the model test proves the rule, the UI test proves the view is wired to it. A filter button bound to
the wrong property, a row that keeps rendering after the model dropped it, a category Pane 1 never
re-reads — every one of those leaves the model tests green. Each now carries a `Duplicated by:` line
naming its twin, so the next reader sees a decision instead of an oversight.

**`LaunchTests.testAppLaunchesIntoPane1` was read as a duplicate and is not one.** Every test in
`NavigationTests` launches `UITest.seeded`, so the shell they prove is one with rows already in it.
`LaunchTests` is the only file that launches an empty cache. A split view that resolved its columns
only once the fixture landed would pass all of `NavigationTests` and fail here.

**`testCloudToggleIsDisabledAndOff` needed nothing.** Its docstring already said what the audit
flagged — a UI-test launch is denied the ubiquitous store outright, which is why the assertion is on
the disabled state alone.

**The one real gap was the iPad, and it belonged to the runner.**
`LayoutTests.testIPadKeepsItsLayoutAcrossBackgroundAndRotation` is gated `XCTSkipUnless(UITest.isPad)`,
so on iPhone and on macOS it skips in 0.168s and reports green having never run — while guarding the
Reeder Classic layout regression this project exists for. Test plans carry no destinations, so the
device is whatever the command line says, and the fix is that `scripts/run-tests.sh` now takes
`both`: iPhone then iPad in one command, so a full check cannot omit the iPad by forgetting a second
invocation. Devices loop outermost, so a sweep boots each simulator once rather than once per
`REPEAT`, an unknown device name is rejected before anything runs instead of partway through, and a
failure on the first device does not stop the second — the point of `both` is to learn about the
iPad on the same run. macOS stays opt-in for the reason #31 recorded: it needs someone signed in at
the machine to grant automation permission.

497 unit tests green on macOS — three fewer, by exactly the three that were cut — and
`scripts/run-tests.sh ui both` green in one command: 34 passed plus 2 skipped on iPhone, 36 passed
and **nothing skipped** on iPad.

### #33 — Animate the refresh button ✅ 2026-08-11

Pane 1's refresh arrow now turns while a sync is running, through SF Symbols' own Rotate effect —
one modifier on the `Label`, no animation asset and no hand-rolled `rotationEffect`:

```swift
Label("Refresh", systemImage: "arrow.clockwise")
    .symbolEffect(.rotate.clockwise, options: .repeat(.continuous),
                  isActive: environment.syncState.isSyncing)
```

**Bound to the sync, not to the tap, which is a wider fix than the issue asked for.** A single turn
fired from the button's action would animate a control that `.disabled` greys out on the very next
frame — `syncState.isSyncing` gates both — and it would say nothing when the same refresh is started
by pull-to-refresh or by the automatic sync, neither of which goes through that closure. Reading the
state instead means the arrow turns for every refresh the app performs and stops when the work
stops, rather than after a duration guessing at it. `.repeat(.continuous)` asks for the intro/body/
outro form of the animation, so a sync that outlasts one turn does not visibly restart.

**Whether `arrow.clockwise` supports Rotate at all had to be established before trusting it.** The
effect "rotates parts of a symbol around a symbol-provided anchor point" — a symbol without such an
anchor takes the modifier, compiles, and does nothing, and no API reports which symbols have one. A
throwaway `NSImageView` with the effect applied, sampled through `layer.presentation()`, settles it:
`arrow.clockwise` leaves a rotation matrix on its `RBSurfaceContentsLayer`
(`-0.0000,-1.0000,1.0000,0.0000` — 90° through the turn), while the controls `square`,
`text.alignleft` and `envelope` sit at identity. The check lived in the scratchpad; what it bought
is the certainty that the shipped line is not a silent no-op.

**No test was added, deliberately.** Nothing in the suite can see a symbol effect: it is drawn by
the render server, has no accessibility surface, and leaves the button's identifier, label and
enablement exactly as they were. A test would assert on the modifier's presence, not its behaviour.
The evidence is the layer probe above and looking at it.

#### Addendum — the symbol effect never showed on the device, and was replaced

On the phone the button greyed out and pulsed on the press and the arrow did not turn. The layer
probe was not wrong about `arrow.clockwise` — it was answering the wrong question. Two things about
the *shipped* arrangement can suppress the effect, and neither shows up in a probe of the symbol:

- **A LAN sync can finish inside a frame.** `isActive:` was bound to `syncState.isSyncing`, so the
  effect was installed and removed between two displays, which draws nothing.
- **UIKit suppresses symbol effects under Reduce Motion**, silently and by design, where a plain
  `rotationEffect` keeps animating.

The arrow is now turned by hand — `rotationEffect(.degrees(arrowAngle))` on the `Label`'s icon,
advanced 360° at a time by `turnTheArrow()` under `withAnimation(.linear(duration: 0.6))`. **The tap
buys a whole revolution whether or not the work outlasts it**, which is what #33 asked for and what
binding to the sync could never guarantee; the loop keeps adding whole turns while `isSyncing` holds,
so a slow sync still reads as progress, and whole turns leave the arrow at rest where it started
rather than at whatever angle the last byte arrived at. `.onChange(of:)` calls the same function when
a sync starts from somewhere other than the button, and an `isArrowTurning` latch makes the second
caller a no-op rather than a second concurrent turn. The angle is wound back with
`truncatingRemainder` once nothing is animating, so a window left open for a week does not accumulate
an ever-growing `Double`.

**Only the icon rotates, not the `Label`.** The long-form `Label { Text } icon: { Image }` keeps the
title upright where it is drawn as text — the Mac's toolbar customisation sheet, the iPad's overflow
menu — and keeps the VoiceOver label `AccessibilityTests.testSidebarToolbarIsLabelled` asserts on.

**Reduce Motion is deliberately not honoured here.** The rotation is the feature the issue asked for
and it is a half-second turn of a small glyph, not parallax; the alternative was shipping a button
that does nothing again on exactly the setting that hid the first attempt.

#### Addendum — it was `Label`, on both attempts

The hand-rolled rotation turned on the Mac and stood still on iOS and iPadOS, with Reduce Motion off
on both devices. Neither of the two explanations above was the reason, and the sync's speed had
nothing to do with it: **UIKit bridges a toolbar `Button` whose label is a `Label` into a
`UIBarButtonItem`**, reading the title and the symbol's name out of it and discarding every modifier
attached to either. `rotationEffect` was one of those modifiers. So was the `symbolEffect` of the
first attempt, which is why both failed identically and why the symbol probe — correct about
`arrow.clockwise` — could never have caught it: nothing was wrong with the symbol or the effect, they
just never reached the screen. AppKit hosts the same declaration as a real view, which is why the Mac
looked right throughout and made the bug look like an iOS animation problem.

**The variants were measured rather than guessed at.** A throwaway single-file SwiftUI app, one
toolbar button per spelling, screenshotted three times a third of a turn apart on a booted simulator
and compared by checksum of the cropped toolbar:

| Toolbar button label | iOS |
| --- | --- |
| `Label { Text } icon: { Image.rotationEffect }` | static |
| `Label("Refresh", systemImage:).rotationEffect` | static |
| `Image.rotationEffect` | animates |
| `Image.rotationEffect` inside an `HStack` | animates |
| `Image.symbolEffect(.rotate)` | animates |
| bare `Image` in the `ToolbarItem`, no `Button` | animates |

Every spelling that keeps a `Label` is static and every one that drops it moves, which is the whole
finding. The button is now a plain `Image` carrying `.accessibilityLabel("Refresh")` — the one thing
the `Label` was still earning, and the thing `testSidebarToolbarIsLabelled` checks.

**The rule this leaves for the rest of the app: a toolbar button that animates its icon cannot use
`Label` on iOS.** Nothing else in Pondscroll animates a toolbar icon today. `ArticleSummarySheet`'s
`Label("Summarize Again", systemImage: "arrow.clockwise")` is inside a menu rather than a toolbar and
is static, so it is left alone.

**Confirmed on the device, which is the only place this was ever visible.** The arrow turns on the
iPhone, and the Mac is unchanged. `arrowTurn` was then tuned by eye across three builds — 0.6s read
as a flick, 1.0s as slightly slow — and settled at **0.8s**. The constant drives both the animation's
duration and the sleep between turns, so a change cannot put the two out of step.

Green on `cd70625`, the commit that carries the fix: 497 unit tests on macOS, and
`scripts/run-tests.sh ui both` at 34 passed plus 2 skipped on iPhone, 36 passed on iPad. The two
commits after it change one `TimeInterval` literal and were built but not re-tested, deliberately —
no assertion in the suite reads that constant.

497 unit tests green on macOS, and `scripts/run-tests.sh ui both` green: 34 passed plus 2 skipped on
iPhone, 36 passed on iPad.

### #34 — Pull to refresh in Pane 2 ✅ 2026-08-11

The article list now pulls to sync, through the same call Pane 1's sidebar makes:

```swift
.refreshable {
    await environment.refresh(userInitiated: true)
}
```

**No reload of its own afterwards, on purpose.** `refresh(userInitiated:)` ends by moving
`lastSyncedAt`, and `ArticleListView` already carries a `.task(id: environment.lastSyncedAt)` that
re-reads the cache whenever it changes — which is how the list has always caught up with a sync
started from Pane 1. Adding `await model.load()` inside the closure would run that same read twice
per pull.

**`userInitiated: true`, matching the sidebar's pull rather than the automatic sync.** The flag's
only effect is that favicons whose host was down get another attempt; a person pulling a list down is
asking for exactly that.

**The empty-state overlay had to stop eating touches.** `emptyState` is an `.overlay` across the
whole list, so it sits over the gesture precisely when the list is empty — which is when its own
advice, previously "Pull down in the sidebar to sync." and now "Pull down to sync.", is on screen
telling the reader to pull. `.allowsHitTesting(false)` passes the pull through to the `List`
underneath. Nothing inside `emptyState` is interactive, so nothing was lost; a future
`ContentUnavailableView` with a button in it would have to take the modifier off and put the pull
somewhere else.

**No test was added.** XCUITest has no pull-to-refresh gesture that is worth trusting here — the
sidebar's own `.refreshable`, in since Chunk 4, has never had one either — and the modifier's
effect is entirely a sync that `SyncEngine`'s unit tests already cover. What a UI test could assert
is that the modifier is attached, not that a pull reaches it.

497 unit tests green on macOS, and `scripts/run-tests.sh ui both` green: 34 passed plus 2 skipped on
iPhone, 36 passed on iPad.

### #35 — Feed JavaScript in the reader web view ✅ 2026-08-15

Found by a security audit run against 5d50900, and it was an inconsistency with this codebase's own
stated policy rather than a novel idea: `LocalReadability` has disabled content JavaScript since
Chunk 8, with a comment explaining why, and the reader web view — which renders the same untrusted
feed HTML — never had the same line. `ItemDTO.contentHTML` reaches `loadHTMLString` verbatim, so a
feed's `<img onload=…>` ran on opening the article.

**The origin was the feed's choice too, which is what made it worth HIGH.** The second argument to
`loadHTMLString` is the document's origin, and it was `article.url` — decoded by `decodeLenientURL`,
which is a bare `URL(string:)` with no scheme or host restriction. So the feed authored the script
*and* named the origin it ran in: a same-origin read of any host that authenticates by network
position, the user's own FreshRSS host included.

Both halves are closed in `ArticleWebView`:

```swift
configuration.defaultWebpagePreferences.allowsContentJavaScript = false
```

```swift
static func webBaseURL(_ url: URL?) -> URL? {
    guard let url, let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https" else { return nil }
    return url
}
```

**The filter lives at the load, not at the call site.** The audit proposed narrowing `baseURL` where
`ArticleReaderView` passes it in. Doing it inside `sync`, where `loadHTMLString` actually runs, means
no future caller of `ArticleWebView` can reintroduce it — and it leaves a helper `openExternally`
can share when #36 lands, which is the same predicate.

**Nothing the app itself does is affected, which is the whole reason this is safe to turn off.**
`allowsContentJavaScript` governs the *content's* scripting; the progress meter is a `WKUserScript`,
the restore and the typography restyle are `evaluateJavaScript`, and `ReaderDocument.html` has no
`<script>` of its own. Images, embeds, tables and relative-path resolution are untouched.

**The configuration moved out of `makeWebView` to be testable.** `makeConfiguration(_:)` is a static
that returns the `WKWebViewConfiguration`, so `ArticleWebViewTests` asserts the two flags without
standing up a `WKWebView` — and asserts the progress user script is still installed alongside them,
so widening the flag back fails a test rather than passing quietly. The scheme predicate is covered
against `file://`, `data:`, `javascript:`, `shortcuts://` and `mailto:`, plus a capitalised `HTTPS`
because RFC 3986 makes schemes case-insensitive and a feed may spell it either way.

**#36 is partially mitigated by this, not fixed.** The chained no-tap variant — feed script calling
`window.open` inside a real gesture, arriving with `targetFrame == nil` — needs content JavaScript
and is now gone. The headline tap and a plain `target="_blank"` still reach the unguarded
`openExternally`, so that issue keeps its full scope; the details are in a comment on it.

501 unit tests green on macOS — 497 plus the four new ones — 502 on the iPhone simulator, and
`scripts/run-tests.sh ui` green on iPhone: 34 passed plus the 2 iPad-gated skips.

### #36 — Feed-supplied URL handed to the system opener ✅ 2026-08-15

The other half of the same audit finding. `openExternally` passed whatever URL the tapped link
carried to `UIApplication.shared.open` / `NSWorkspace.shared.open` with no scheme check, and that URL
came from the feed: `decodeLenientURL` is a bare `URL(string:)`, `DTOMapping` stores it on
`Article.url`, and `ReaderDocument.headline` renders it as the `href` of the `<h1>` — the most
tappable thing on the screen. The value is HTML-escaped, which stops attribute breakout and places no
constraint at all on the scheme. So a feed chose which registered handler a tap invoked, with no
confirmation of the kind a browser interposes; on macOS the sink also acts on `file://`, opening local
documents in their default application and launching installed applications.

The predicate #35 left behind is now shared rather than duplicated:

```swift
nonisolated static func isWebURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    return scheme == "http" || scheme == "https"
}
```

`webBaseURL` calls it, and `openExternally` guards on it before either platform's opener. One guard
at the opener covers both routes the same input takes out of the document — the headline link and
every link in the article body — rather than one check per call site.

**`nonisolated`, or it doesn't compile.** `ArticleWebView`'s `UIViewRepresentable` conformance makes
the type main-actor isolated, and `ReaderDocument` builds its markup off the main actor:
`call to main actor-isolated static method 'isWebURL' in a synchronous nonisolated context`. The
predicate reads nothing but its argument, so nonisolated is honest as well as necessary.

**The headline falls back to bare words for a non-web link**, the same as an item with no link at
all. With the guard in and without this, a `file://` headline would still draw as a link and do
nothing when tapped — a promise the app can no longer keep. The audit raised it as a question; the
existing `headlineWithoutURLIsPlain` case already established what "no usable link" looks like, so
this is that path, not a new one.

**Tests are on the predicate, not the opener.** `UIApplication.shared.open` has no seam worth
building one for, and the guard is the whole mechanism: nine rejected candidates including both
`file://` forms, `shortcuts://`, `tel:`, `facetime://` and a scheme-less string, plus the three
accepted spellings. `ReaderDocumentTests` covers the headline fallback for two of them.

505 unit tests green on the iPhone simulator — 502 plus the three new ones — and 504 on macOS.

### #69 — Sync on exit ✅ 2026-09-03

Read state is local-first: `PendingOperationQueue.setRead` writes the store and enqueues
a row, and the UI reflects the tap without waiting on the network. Every drain there was,
though, lived inside `SyncEngine.sync()`, and the only things that called it were launch,
pull-to-refresh, the sidebar button, sign-in and clear-cache. So a session that ended
without one of those left the read state on the device — nothing lost, it pushes on the
next launch, but "the next launch" can be days, and in the meantime the iPhone goes on
showing articles the iPad has already read. That is the report exactly.

**There is no reliable "on exit" to hang it on.** iOS does not deliver
`applicationWillTerminate` for a suspended app the user swipes out of the switcher, which
is precisely the case the issue describes. Backgrounding *is* delivered, and it arrives
while the process can still make a request, so `BackgroundPush` hangs on that instead and
holds the process awake with `UIApplication.beginBackgroundTask` — without an assertion
iOS suspends the app on the way out and the request freezes mid-flight. The plain
finite-length assertion needs no entitlement and no `UIBackgroundModes`, so the free
personal team is not in the way here the way it is for iCloud.

**`.background` on iOS, `.inactive` on macOS**, and the split is the whole of
`endsTheSession(_:)`. iOS passes through `.inactive` for a pulled-down notification
banner, an app-switcher peek and Control Centre, none of which end a reading session;
`ArticleReaderView` flushes scroll progress there because a local write is free, and this
deliberately does not follow it. A Mac window that is open never reaches `.background` at
all, so switching to another app is the only signal available. Quitting sounds like the
better macOS moment and is not usable: AppKit's termination callbacks are synchronous, and
an async push started from one races the process exit it was meant to beat.

**A push, not a sync.** `AppEnvironment.pushPendingChanges()` drains the queue and stops.
The pull is the expensive half and it rewrites the cache for a screen nobody is looking
at; `lastSyncedAt` stays where it is, which is honest — nothing was pulled — and keeps
`ArticleListView` from re-grouping a list that has gone off screen. An empty queue makes
no request at all, which matters because on macOS this fires on every switch away from the
app.

**One writer, through the existing slot.** The push takes `syncTask` the same way
`refresh(userInitiated:)` does, with no await between the check and the claim — that is
what makes taking the slot atomic on the main actor, and it is why a refresh landing on
the way back in joins the push rather than starting a second drain against the same rows.
The cost is stated in the code rather than hidden: that one pull-to-refresh gets a push
and no pull and the user pulls again. A second slot, or a slot that knows what kind of
work it holds, buys a re-check-after-await race in the one class that cannot afford one.

Only a failed push reports itself, as the `warning` the sidebar already draws. A push that
worked has nothing to say and would only overwrite whatever the last sync left there; one
that failed is the reason the other device is still out of date, and the user finds out
when they come back. The sentence itself moved to `SyncState.unsentChanges(_:_:)` so the
sync path and the background path cannot drift into two wordings for one fact.

Six tests in `BackgroundPushTests`, driven through the real environment, store and queue
with only HTTP gated. The two that carry the design: `pushDoesNotPull` asserts on the wire
that no `stream/items/ids`, `contents` or `subscription/list` request is made, because "it
only pushes" is a claim about requests rather than about intent; and
`pushAndRefreshDoNotInterleave` runs both concurrently and expects exactly one `edit-tag`.
716 unit tests green on the iPhone simulator, 715 on macOS.

### #70 — One image, once ✅ 2026-09-06

The report was three observations: Fix The News shows its lead image at the top *and*
the bottom, Ars Technica shows its picture twice at the bottom, BleepingComputer is fine.
The obvious reading — "that's just how RSS feeds are" — is wrong, and checking is what
this chunk mostly was. Ars's `content:encoded` has **no images at all**; it sends one
`<media:content>`. Fix The News opens its body with the image and also declares it as the
`<enclosure>`. Neither publisher sends a duplicate.

**FreshRSS makes it.** Serving an item over the Google Reader API, it renders every
out-of-band image back into the body as a `<figure class="enclosure">` appended after the
article's own markup. For Ars that figure holds *two* pictures, because the
`<media:thumbnail>` nested inside `<media:content>` is rendered alongside its parent — a
500x500 square crop and the 1152x648 original, stacked. Read straight off the dev
instance: 15 of 15 Ars items carry exactly two `<img>` and an enclosure figure, 5 of 5
BleepingComputer items carry none of either. That is the whole of the issue, and it is why
nothing in the app looked wrong — by the time `GReaderDTOs` sees the item, the extra
`<img>` is indistinguishable from one the publisher wrote.

**Two shapes, two rules, and they cannot be one rule.** The Ars pair is settled
structurally: FreshRSS labels the crop `class="enclosure-thumbnail"`, so the filter reads
the label rather than guessing from URLs. Guessing gets it backwards — the crop comes
*first*, so "keep the first" keeps the square thumbnail and drops the photo. The Fix The
News pair has nothing structural to go on, both being ordinary `<img>`, so it is settled
on identity. Comparing the URLs does not work: an image CDN puts its transform in the URL,
and the body's copy and the enclosure's copy differ by a `w_2400,c_limit` and nothing
else. What they share is the origin URL the CDN fetches, carried percent-encoded in the
path and byte-identical in both. That inner URL is the key.

**Nothing else is normalised, deliberately.** Stripping a `-500x500` before the extension,
or dropping query strings, would collapse more variants together and would also collapse
`photo.php?id=1` with `photo.php?id=2`. The cost of a collision here is an image the
reader never sees, so a missed duplicate is the failure worth having.

**Only enclosure figures lose an image; the body never does.** A publisher repeating an
image is making a layout decision — a divider, a recurring logo — and a general "drop
every repeat" pass would silently undo it. The server's copy is always the one in the
figure, so that is the only place an image is taken from. A figure left holding no images
goes with them, since a credit line under a picture that is no longer there reads as a
stray sentence — unless it holds an `<audio>`, `<video>` or `<a>`, which is what keeps Fix
The News's podcast episodes, whose enclosure is an mp3 and never had an image, from being
removed as empty frames.

**It runs before `HTMLSanitizer`, and the order is a requirement.** Both rules read
`class`, and `class` is not on the sanitizer's attribute allow-list — afterwards there is
nothing left to read. Both passes only remove, so the content cap still bounds the result.
A body with no enclosure returns as the identical string after one substring search, which
is the common case and the reason that check is first: this runs per item per sync.

Existing rows keep their duplicate. `SyncEngine.fetchMissingBodies` never re-fetches a
body it already holds, so nothing rewrites them, and no remediation pass ships — the same
call #55 made for the sanitizer, for the same reason.

26 new tests, 25 in `DuplicateImagePrunerTests` and one in `GReaderDTOTests` that asserts
the ordering end to end on the markup `rss.fizi.ca` actually returns. The fixtures are the
real feeds' markup, because the whole difficulty of this issue was that the duplicate is
invisible in the publisher's XML. 750 unit tests green on the iPhone simulator, 749 on
macOS.

### #83 — Xcode 27 housekeeping (in progress) 2026-09-23

**Recommended settings accepted.** Xcode 27's "Update to recommended settings" changed
less than feared: `LastUpgradeCheck` / the scheme's `LastUpgradeVersion` 2660 → 2700,
`DEAD_CODE_STRIPPING = YES` on the project and every target, and
`STRING_CATALOG_GENERATE_SYMBOLS = YES` at project level. None of the deliberate settings
moved — `SWIFT_VERSION = 6.0`, MainActor default isolation, approachable concurrency,
`ENABLE_OUTGOING_NETWORK_CONNECTIONS`, and the platform list without visionOS all survive.

**macOS builds clean** before and after the settings change: zero compiler warnings. The
only flagged line is `appintentsmetadataprocessor`'s "no AppIntents.framework dependency",
which is tooling noise.

**Test results, all on the new settings:**

- iPhone 17, iOS 27.0: 770 unit tests green; UI 34 passed, 2 skipped (the iPad-only and
  largest-text gates).
- iPad Pro 11-inch (M5), iOS 27.0: UI 35 passed, 1 failed —
  `LayoutTests.testBarsSurviveTheLargestTextSize` ("`articles.bar.markAllRead` is present
  but unreachable … at AX5"). It passed 2 of 2 run in isolation, so it joins
  `testSummarySheetIsUsableAtTheLargestTextSize` as a largest-text test that flakes under
  parallel load rather than a regression.
- macOS 27.0: 769 unit tests green. **UI: 11 passed, 20 failed, 4 skipped.** Every failure
  is a mouse click with no effect — "The reader did not open", "Pane 2's typography popover
  did not open", "Tapping the all-articles filter didn't select it". Keyboard input
  (`⌘,` opens Settings) and scrolling work in the same run, and the same row taps pass on
  iOS 27.

**The macOS click failures are unresolved.** What is known: the synthesized tap targets
the right point (995, 364 — the centre of the first row's AX frame), the app renders
normally throughout the screen recording, and the pointer never moves to the tap. It
reproduced with `testNavigatesAllThreePanesAndBack` run on its own with no other test
process running. Eric suspects the MacBook Air stalling under test load; the isolated
failure argues against that, but the suite was not re-run on an idle machine.

**The app is fine; the runner's clicks are being dropped.** On 2026-09-24 Eric clicked a
row by hand in a ⌘R build on macOS 27 and the reader opened. That also explains the one
passing test that clicks, `PerformanceTests.testSwitchingScopesStaysResponsive`: it
counts nine scope switches without checking any of them took effect, so it passes with
every click lost. Treat it as no evidence that synthesized clicks work. The unified log
was not readable from the agent's shell, so the cause — most likely a macOS 27 privacy
permission for the test runner — is still to be found in System Settings.

**Visual pass on 27 (Eric, on device, 2026-09-24).** Fine: Pane 2's bottom bar, the
sidebar's version stamp and sync banner, the split-view column hiding on open and
returning after the pop on close, rotation, and swipe-back. The reader's "above the bar"
message was not tested.

**One change: article text no longer scrolls under the reader's bottom bar.** The bar
now sits in a frame of its own and the text is cut off at its top edge. Pane 2's bar,
built the same way (`.safeAreaInset(edge: .bottom)`), still has rows scrolling under it,
so the difference is in how the reader's `WKWebView` representable meets the inset on
27, not in the bar. Nothing in `ArticleWebView` sets `contentInsetAdjustmentBehavior`,
`ignoresSafeArea` or scroll insets, so it was relying on system behaviour that moved.
Not reproduced in the simulator: the seeded fixture article is too short to scroll under
the bar.

The checklist also asked about a next-article button. There isn't one — it was removed in
`434672b` — but comments in `RootView`, `ArticleReaderView`, `ArticleReaderModel`,
`ArticleSummaryModel` and two test files still describe it.

#83 closed 2026-09-24. The reader bar became #84 and the comments #85, both fixed. The
macOS click failures are deferred to the next app update by Eric's call — start there
with the Accessibility permission check above before trusting any Mac UI run.

### #84 — Reader text under the bottom bar again ✅ 2026-09-24

Found in #83's visual pass: on 27 the reader's text stopped at the top edge of the glass
bottom bar instead of scrolling behind it. Reproduced on the iPhone 17 simulator on main
with the fixture articles lengthened to 40 paragraphs — the stock six are too short to
reach the bar, which is why no existing UI test could have noticed.

No layout code changed in any of the 27 commits, and none of #79's minimisation prototype
was ever committed, so it is the system's behaviour that moved: SwiftUI now sizes the
`WKWebView` representable to stop at a `.safeAreaInset(edge: .bottom)` instead of running
it underneath. Pane 2's `List` still runs under its identical bar.

The fix is `.ignoresSafeArea(.container, edges: .bottom)` on the web view, **iOS only**.
Checked by screenshot at the top, mid-article and at the end: text runs behind the glass,
the last paragraph still scrolls clear of the bar (the web view's scroll view insets its
content by it), and the progress meter reaches 100%. macOS is left alone — the problem was
never seen there, and AppKit's web view may not apply that inset, which would put the end
of every article under the bar. It is unchecked on the Mac for the same reason as #83's
click failures.

770 unit tests green on the iPhone simulator, 769 on macOS; UI 34 passed + 2 skipped on
iPhone, 35 passed + 1 skipped on iPad (`testSummarySheetIsUsableAtTheLargestTextSize`,
Apple Intelligence unavailable on the host at the time). macOS builds clean. Eric
confirmed the fix on device the same day.

### #85 — Next-article comments ✅ 2026-09-24

The button went in #14 but eight comments across `RootView`, `ArticleReaderView`,
`ArticleReaderModel`, `ArticleSummaryModel` and two test files still justified code by it,
enough to put it into #83's device checklist. Rewritten to the routes that exist — the X,
swipe-back, a scope change, a relaunch's restore, and closing one article to open another.
The guards themselves stay: that last route races the store exactly as the button did.
Comment-only.

### #86 — Copy the article title ✅ 2026-09-25

A copy glyph now sits after the headline's ↗, at the same size and muted colour. A tap
puts the title on the pasteboard and swaps the glyph for an accent checkmark for 1.5s;
VoiceOver gets a "Title copied" announcement. Untitled articles get no glyph.

It is a link rather than a button because content JavaScript is off in the reader, and a
link is also what VoiceOver and the keyboard already activate. It is its own `<a>` next
to the headline's, not inside it, so the tap doesn't also leave for the browser. It points
at `ReaderDocument.copyTitleURL` (`pondscroll-reader:copy-title`), and
`ArticleWebView.policy` turns what would have been `.openExternally` to that URL into a
new `.copyTitle` route. Deriving it from `.openExternally` means only a real tap
qualifies: a meta refresh to the same URL is still blocked. A feed can put that URL in its
own markup, but the coordinator copies the title Swift holds (`copyableTitle`) and never
reads text from the document, so all the feed gets is a second copy button.

The policy table gains `copy-title` as a tenth destination (1,080 rows) and a sentence
saying only a tap on that URL copies. Checked the rendering in light and dark through
WebKit (`qlmanage` on the generated header). That caught the glyph drawing in the
headline's colour, because `.reader-title a { color: inherit }` outranked `.reader-copy`.
The 53 tests in the three affected suites pass on macOS, and iOS builds. Eric confirmed
it on device the same day.

Title only, by Eric's call. Copying title and URL together was considered and turned
down: the icon sits beside the headline, so it should copy the headline, and the URL is
already one tap away through the share sheet's Copy. If that changes, the gentlest
version is two representations on one pasteboard item (plain title plus the title as a
rich-text link) rather than one "Title — URL" string.

### #87 — Article title as the Mail subject ✅ 2026-09-25

The reader's share button now hands `ShareLink` the article's title twice: as its
`subject`, which Mail uses for the subject line, and as its `message`, which lands in the
body above the link. The title is the one Swift holds (`article.title`), as with #86's
copy glyph, and an untitled article passes neither rather than "Untitled".

The message is there for Proton Mail, Eric's default, which ignores the subject. Checked
under the debugger on device: SwiftUI hands the sheet one `ActivitySubjectProvider`
whose `activityViewController(_:subjectForActivityType:)` returns the title for any
activity type, but a breakpoint on that method showed 0 hits across presenting the sheet
and picking Proton Mail. Proton's share extension only takes the URL, so nothing the app
passes through the standard sheet can fill its subject. Apple Mail wasn't tried (not
installed); by Eric's call we assume the subject works there. Adding the message means
other targets get the title too, like Messages and Notes, which was accepted. iOS and
macOS build.

Eric confirmed it on device the same day. With the message added, Proton Mail put the
title in the subject line after all, so it seems to take its subject from the shared
text rather than from the subject the sheet offers. Whether it also left the title in
the body wasn't checked. Shipped as is.

### #88 — Room under the article's last line ✅ 2026-10-08

The reader document's `body` bottom padding went from `32px` to `5em`, about three lines
at the 1.55 line height, and in `em` so it grows with the text size. The web view's
scroll view already stops content above the glass bar (#84); this padding sits on top
of that, so the last line scrolls well up past the bar instead of only just clearing it,
as it did on a Bleeping Computer article. Side effects accepted: an article short enough
to fit one screen may now scroll a little, and the progress meter only reaches the end
once you're past the padding. iOS builds.

Eric confirmed it on device the same day.

### #89 — Count unread with `fetchCount` ✅ 2026-10-08

Pane 2's header count now comes from a new `ArticleStore.unreadCount(inScope:)`, a
`fetchCount` with `unreadIDs(inScope:)`'s predicate and scope resolution, so the list no
longer builds a set of every unread id on each load. `unreadIDs` stays for sync
reconciliation and mark-all-read. `unreadCounts()` now runs one `fetchCount` per feed,
fetches feeds with only `id` and `categoryID` (no icons), and takes the total from its own
`fetchCount(!isRead)`. Its semantics haven't changed: feeds with nothing unread are left
out of `byFeed`, and an unread article whose feed has no row still counts in the total
*and* in `byFeed` under its feed id (`PruningTests` relies on the second part). When the
per-feed sum falls short of the total, a fallback fetch tallies those orphan rows.
`replaceFeeds` deletes them, so in practice the fallback never runs.

Re-measured with the issue's probe (on-disk store, 2,000 unread, 50 feeds, `-O`, iPhone 18
Pro simulator, fresh store per run): header count 30–44 ms → 0.2–0.8 ms, and
`unreadCounts()` 48 ms → ~5 ms warm (15 ms on the first run). Skipped the optional
`[feedID, isRead]` compound index because it's a schema change and the counts are already
cheap. New tests cover `unreadCount(inScope:)` across all/category/feed (an empty
category counts 0) and an article with no feed row. The unit suite passes serially:
776 tests, 0 failures.

There was no on-device check, on purpose. Over a Wi-Fi debugger the change is too
small to notice, and measuring it would have meant shipping a build with timing logs in
it. The simulator ratios are what the issue asked for, and a slower phone slows the
old and new paths alike. If the app still feels slow on device once the rest of the
perf series has landed, record an Instruments trace of a full open-and-back cycle.

### #90 — Summary plain-text scan off the main actor ✅ 2026-10-08

`ArticleSummaryModel.prepare` no longer runs `ArticlePlainText.forSummary` on the main
actor. The new `plainText(title:html:)` wraps it in `Task.detached(priority:
.userInitiated)`, for the same reason `ArticleReaderModel.countWords` does. The
"skip when unavailable" guard still runs before the scan. A `prepareToken` check now runs
after the scan's await, so an article opened mid-scan wins. `text` is cleared before
anything suspends, so a tap during the scan can't summarize the previous article's text.
The scan is an `init` parameter that defaults to `plainText(title:html:)`, and it exists
only so the new test can hold the first article's scan open while a second is prepared.
That test fails if the post-scan token check is removed: the old article's text gets
measured.

Skipped the optional single-scan dedupe with `ReadingEstimate.wordCount`. The two models
are prepared independently, and sharing the plain text would couple them for a scan that
is now off the main actor anyway.

Re-measured with a throwaway probe (200 KB body, `-O`, iPhone 18 Pro simulator, 5 runs).
The old inline scan took 48–49 ms. The longest main-actor gap during the new `prepare`
was 0.05–0.63 ms. The unit suite passes serially: 777 tests, 0 failures.

There was no on-device check, on purpose (Eric's call, same reasoning as #89). The
simulator ratio is what the issue asked for, and a slower phone slows the old and new
paths alike.

### #91 — Debounce Pane 2 search ✅ 2026-10-08

Pane 2 no longer loads on every keystroke. The new `ArticleListModel.searchTextChanged()`
cancels whatever load the previous edit scheduled and starts a new one after
`searchDebounce` (250 ms), so a burst of typing reaches the store once. Typing "zebra"
used to queue five ~180 ms full scans; now it queues one. An edit that leaves the search
empty loads straight away, so the clear button, closing search and backspacing to nothing
all snap the list back.

The view calls it from `onChange(of: model.searchText)` on the list itself. It replaces the
`onChange` on the field, which closing search removed in the same update that cleared the
text. The clear button and `toggleSearch()` now just set the text to empty and let the
`onChange` load. Before, they loaded as well as the `onChange`, so each clear ran two loads.
It isn't a `task(id:)` because that reruns on every reader pop, the same reason the sync
reload is an `onChange`. Didn't add a `Task.isCancelled` check inside `load()`, because the
store call can't be cancelled and the debounce is what fixes the problem.

New tests: an edit waits out the debounce, each edit cancels the one before, and clearing
loads straight away (it has a 1-hour debounce and a 1-minute time limit, so if the clear
were debounced the test would fail). No UI test types into the search field. `LaunchTests`
only checks that the field is reachable. The unit suite passes serially: 780 tests,
0 failures. macOS builds.

Measured afterwards with a throwaway probe (on-disk store, 2,000 articles × ~10 KB, 50
feeds, scope and filter All, `-O`, iPhone 18 Pro simulator, median of 5). It simulated
typing "zebra" against both the old per-keystroke load and `searchTextChanged()`. One
search load costs ~110 ms. With 120 ms between keys, the old path ran 5 scans (~550 ms of
store work) and the new one runs 1 (~110 ms). With 60 ms between keys the old path also
delayed the keystrokes themselves: the fifth landed at 434 ms instead of 240 ms. Results
now arrive ~380 ms after the last key instead of ~110 ms, which is the cost of the debounce.
With 300 ms between keys there's no gain, because every pause is longer than the debounce.

The probe also found that **`SwiftDataStore` runs on the main thread.** `Thread.isMainThread`
is true inside it even when it's built in a `Task.detached`. A main-actor heartbeat stalls
for the whole of a store call (~110 ms per search fetch). That's why the keystrokes were
delayed, and it means every store call blocks the UI, not just search. Not fixed here.

There was no on-device check, on purpose (Eric's call). The simulator probe above is the
measurement. The main-thread store finding is filed as #94, to look at after the perf
series, and noted in the plan beside the `SwiftDataStore` design.

### #92 — Sanitize article bodies before the store, in parallel ✅ 2026-10-08

Bodies are no longer pruned and sanitized inside `SwiftDataStore`. The new `PreparedItem`
holds an `ItemDTO` and its finished `contentHTML`. Its only initializer reads
`ItemDTO.contentHTML`, so the pruner-then-sanitizer order and the re-cap are unchanged.
`ArticleStore.upsert` now takes `[PreparedItem]`, and `Article.init`/`apply` in
`DTOMapping` copy the prepared string rather than calling the sanitizer again. A body
can't reach the store without passing the sanitizer, because the store accepts nothing
else. An `upsert(_: [ItemDTO])` convenience in a protocol extension prepares and then
forwards. The UI-test fixture and the existing tests use it, so none of their call sites
changed.

`SyncEngine.fetchMissingBodies` calls `PreparedItem.prepare` on each content batch.
It's `@concurrent`, because under approachable concurrency a plain nonisolated async
function would run on the sync engine's actor. It's a task group that keeps at most
`activeProcessorCount` tasks in flight, so a batch of 4 MB bodies doesn't hold 100 of
them at once, and it returns results in input order.

New tests: a `<script>` in a body fetched by sync doesn't survive into the store
(`SyncEngineTests`), and `PreparedItemTests` covers order with more items than cores, a
sanitized body and an empty batch. The unit suite passes serially: 784 tests, 0 failures.

Re-measured with a throwaway probe (100 items × ~10 KB HTML, on-disk store, `-O`, iPhone
18 Pro simulator, 5 runs). Serial preparation took 150–163 ms, and the store held on
top of that for 10–18 ms. Now preparation takes 35–45 ms of wall-clock time outside the
store, and the store holds for ~10 ms. That's ~16× less store time per batch. A main-actor
heartbeat during `prepare` never stalled for more than 4.4 ms, so the work is off the main
actor, which matters while #94 (the store on the main thread) is open.


### #93 — Pane 2 minors: favicon cache, feedsByID, reload on push ✅ 2026-10-08

**(a)** `FeedIconView` no longer decodes the favicon in `body`. The new
`FeedIconCache` (main actor, one `shared` instance) decodes each icon once and stores
an ImageIO thumbnail at `Metrics.faviconSize` × display scale, so a 512 KB source isn't
what gets kept. It takes the primary image, because an ICO lists its sizes smallest
first. It's keyed on the bytes plus pixel size rather than the feed id, so a backfill
that writes new bytes is a new key and nothing has to invalidate anything. The fallback
outcome is cached too. `FeedIcon.resolve` is still the rule for what falls back. If
ImageIO can't thumbnail bytes the platform decoder accepted, the full-size platform
image is drawn. The cache starts over at 1,000 entries, and `purgeCachedData` empties it
so a cache clear or account change doesn't leave the old icons in memory. It works
on macOS as well, through the same ImageIO path.

**(b)** `SidebarModel.load()` builds `feedsByID` once, next to `feedSnapshots`. Pane 2's
rows and the reader's byline read it instead of building a dictionary (three per row)
or scanning the array.

**(c) Closed as not needed.** Re-measured after #89 (on-disk store, 2,000 unread × ~10 KB,
50 feeds, `-O`, iPhone 18 Pro simulator, 5 runs). The reload on push is `list.load`
8.5–9.3 ms plus `sidebar.load` 5.2–5.6 ms, ~14 ms in all, queued ahead of the reader's
0.13–0.17 ms `article(id:)`. Skipping it would have needed the app's first
`horizontalSizeClass` branch, and `RootView` documents that there isn't one. That isn't
worth ~14 ms. Most of that cost is the store blocking the main thread, which is #94's to
fix for every store call, not only this one.

Measured with a throwaway probe (500 row builds, `-O`). The old path, `resolve` plus a
second `UIImage(data:)`, cost 60–76 µs a row for 32 px and 180 px PNGs. A cache hit costs
0.15–0.6 µs. The first miss costs 0.4–2 ms once per icon. The probe can't see the lazy
pixel decode at render time, which is why the issue's in-app figure was higher (0.3–0.4
ms). New tests cover the cache: fallbacks, decoding once, new bytes as a new key, scale in
the key, the bound, and the downsampled size. The sidebar load test checks `feedsByID`.
The unit suite passes serially: 790 tests, 0 failures. macOS builds.


### #94 — Move the store off the main thread ✅ 2026-10-08

**Cause:** `@ModelActor` itself, not the project's build settings. The macro's
`DefaultSerialModelExecutor` runs every job on the main thread. A standalone macOS
binary built with `swiftc`, with no default `MainActor` isolation, does the same thing,
so `SWIFT_DEFAULT_ACTOR_ISOLATION` isn't involved. Building the actor in
`Task.detached` doesn't help either, because the executor goes to main anyway. A
hand-written actor that owns a `ModelContext` runs on the cooperative pool.

**Fix:** `SwiftDataStore` is now a plain actor with `nonisolated let modelContainer`,
a `let modelContext` and an `init(modelContainer:)` that builds the context. Callers
didn't change, and the test helper that reaches into `modelContext` still compiles.

**Measured** (iPhone 18 Pro simulator, `-O`, on-disk store, 2,000 articles × ~10 KB,
`rows(matching:)` with a search, 5 runs). The fetch itself still takes 106–116 ms.
The longest main-actor gap during it was 115–138 ms before the fix, the whole fetch,
and 2.0–2.6 ms after it, which is the heartbeat's own tick.

New `StoreThreadingTests` check that store code runs off the main thread whether the
store is built on main or detached, and that a 200 ms block inside the store leaves
the main actor's longest gap under 100 ms. All three fail against the old
`@ModelActor`. The plan's open-problem note now describes the plain-actor design.
#92's "outside the store actor" premise holds again, and so does #93(c)'s point
that the reload's cost mostly came from the store blocking main. No device or macOS
runtime check. macOS builds, and the macOS binary probe showed the same macro
behavior. The unit suite passes serially: 793 tests, 0 failures.

### #95 — Perf series re-measured on an iPhone 13 Pro ✅ 2026-10-09

**Verdict: nothing is over a frame budget on old hardware.** Measured on Goose-iPhone, an
iPhone 13 Pro (iPhone14,2, iOS 27.0.1, 120 Hz ProMotion), over USB, with `-O` builds. On
most store numbers the A15 matched or beat the iPhone 18 Pro simulator. No new issues filed.

**1. Store probe** (throwaway Swift Testing file, deleted; on-disk store, 2,000 articles ×
~10 KB, 50 feeds, fresh `SwiftDataStore` per run, median of 5):

| Measurement | 13 Pro | Simulator (from #89–#94) |
|---|---|---|
| `rows(matching:)` unsearched, limit 500 | 9.8 ms | — |
| `rows(matching:)` searched ("zebra") | 43 ms | ~110 ms |
| Longest main-actor gap during that search | 2.2 ms | 2.0–2.6 ms |
| `unreadCount(inScope: .all)` | 0.19 ms | 0.2–0.8 ms |
| `unreadCounts()` | 5.2 ms | ~5 ms warm |
| `article(id:)` | 0.19 ms | 0.13–0.17 ms |
| `PreparedItem.prepare`, 100 items | 51 ms (off main) | 35–45 ms |
| `upsert` of 100 prepared | 12 ms | ~10 ms |
| `setRead` 50 ids: fetch / mutate / save / full call | 1.3 / 0.15 / 5.9 / 7.1 ms | — |
| `setRead` 200 ids | 4.1 / 0.6 / 23 / 36 ms | — |
| `setRead` 2,000 ids | 42 / 6.8 / 304 / 345 ms | 300–520 ms total |
| `ArticlePlainText.forSummary`, 200 KB | 70 ms (off main since #90) | 48 ms |
| `FeedIconCache` miss / hit, 32 px | 0.2 ms (34 ms once, ImageIO cold) / 0.2 µs | 0.4–2 ms / 0.15–0.6 µs |
| `FeedIconCache` miss / hit, 180 px | 0.4 ms / 0.85 µs | — |
| Footprint after the store probe | 88 MB | — |

The bulk save is still the only large cost, and it scales linearly (~0.15 ms an id).

**2. UI tripwires** (`PerformanceTests`, one device, `-parallel-testing-enabled NO`): all three
pass, in line with the iPhone 17 Pro simulator figures in the file's header. Swipe 2.76 s
(sim 2.67), scope switch 5.37 s (5.27), reader round trip 6.29 s (6.67).

**3. Instruments.** A throwaway UI test drove 4 reader round trips, 24 swipes through the
120-article fixture, 3 scope switches and Mark All Read. It ran under Time Profiler and
then under Animation Hitches, with `xctrace record --all-processes` (traces kept in the
session scratchpad, not the repo).
- *Hitches:* 16 in ~150 s, all ≤ 2 frames at 120 Hz (8.3 / 16.7 ms), except a 167 ms one at
  launch and a 33 ms one on the first reader open. Scrolling had 5 hitches across 24 swipes.
  Mark All Read had none.
- *Main thread:* no store or sync code on main anywhere (one sample per trace, the
  `rows(matching:)` call-site hop and the store `init` at launch), so #94 holds. About 70% of
  the main-thread stretches over 33 ms were XCUITest's own accessibility snapshots
  (`XCTElementSnapshotRequest`) running inside the app. That includes nearly all the 80–90 ms
  "Potential Interaction Delay" hangs Instruments flagged. With those set aside, scrolling
  showed ~20 ms stretches of UIKit idle-time cell prefetch and self-sizing (no app frames),
  and scope switches showed 75–120 ms SwiftUI and Core Animation layout passes for the
  navigation push. Those cost at most 2 frames each (16.7 ms at 120 Hz) in the hitch trace.
  The "Brief Unresponsiveness" (115 ms) at Mark All Read is ~58 ms of CPU spread over 250 ms:
  the dialog dismissing and the list emptying, all in SwiftUI.
- *Symbolication gotcha:* `xctrace` didn't symbolicate system frames from the 13 Pro
  ("Timeline modification failed -- dylibs overlap" against the iOS DeviceSupport
  symbols). The workaround: the shared-cache slide is per boot, so attach LLDB to any app
  on the same boot (`device select <name>`, `device process attach --pid`, then sleep ~20 s
  in batch mode before using the target) and resolve the addresses with
  `SBTarget.ResolveLoadAddress`.

**4. Real account on LAN Wi-Fi** (dev account `claude`, timed by a throwaway UI test and
read off a Time Profiler trace, since polling the status label through XCUITest is too
coarse for syncs this short):
- First full sync from empty (490 unread): "Updated" appeared 1.25 s after Sign In, with
  ~1 s of sync and store CPU. Favicon backfill was on the CPU in the next 250 ms.
- Steady-state sync: ~0.25–0.5 s of activity each (3 runs).
- Mark All Read, 490 unread: list empty within 0.22 s (the poll's resolution), ~110 ms of
  queue and store CPU. The push-and-pull sync afterwards took ~0.3 s.
- Longest non-XCTest main-thread stretch in any of these: 51 ms, all SwiftUI rendering, no
  store code.
- Sign-in needs the `API Key` line from `docs/DEV_INSTANCE.md` (as Chunk 8 found), not
  `Password`.

**Decision: no optimistic Mark All Read clear.** A realistic backlog empties the list in
under a quarter second on the oldest supported-class phone. Folded into the plan beside
the store design.

**Side effects:** the dev account's 490 unread articles are now all marked read on the
server. Goose-iPhone is left signed in to the dev account with this build installed.
The probe and the three throwaway UI tests are deleted.

### JSON project format (Xcode 27.2) ✅ 2026-10-31

`project.pbxproj` (634 lines) became `project.xcproj` (222 lines) through Xcode 27.2's
File inspector → Project Format → JSON (`c9e51a8`). Resolved build settings came out
identical for all three targets in Debug and Release on iphonesimulator and macosx, which
was checked by diffing `-showBuildSettings` against a `main` worktree. The project now
needs Xcode 27 or later. Don't set a 27.1 deployment target: 27.2's macOS SDK wrongly
accepts it (187160501).

### #83 reopened — macOS UI clicks were `tap()`, not a permission ✅ 2026-10-31

**The cause of the 20 Mac UI failures deferred above:** every one pressed a control with
`XCUIElement.tap()`, which on macOS 27 is a touch event the app ignores. `click()` works.
The Xcode 27 SDK declares `tap()` under `XCUIElementTouchEvents` and `click()` under
`XCUIElementMouseEvents`. Xcode 27.2's notes mention touch input on a "MacBook with
Touch", which is probably why the two stopped being interchangeable. The same `tap()`
calls passed on the Mac in August.

**It was isolated with one test changed a step at a time**
(`testNavigatesAllThreePanesAndBack`): Xcode granted, then the runner granted, both still
failed with "Pane 3 did not appear". Switching the row press to `click()` moved the
failure to the next `tap()`, and switching that one too made the test pass.

**Fix:** `XCUIElement.tapOrClick()` in `UITestSupport.swift` (`click()` on macOS, `tap()`
elsewhere) replaces 54 of the 55 `.tap()` calls in `PondscrollUITests`. The one
left is an `XCUICoordinate` tap in `dismissPopover`'s iOS-only branch. **Use it, not `tap()`,
in new UI tests.**

**Permissions, for the record:** macOS 27 renamed Privacy & Security → Accessibility to
**Device Control and Data Access**, so the "Accessibility permission check" above points
at a pane that no longer exists. Eric granted Xcode and PondscrollUITests-Runner there
while this was being found, then removed both before the full run below. **The suite needs
neither grant.**

macOS UI: 31 passed, 0 failed, 4 skipped (all platform gates), up from 11 / 20 / 4.

---

## Release identity and metadata (2026-11-05)

Bundle IDs are now `ca.pickysysadmin.Pondscroll` (plus `PondscrollTests` and
`PondscrollUITests`), and the internal Keychain and settings keys moved from
`ca.fizi.Pondscroll.*` to match. Older entries above and the plan keep the old
names as history. Dev installs read as a new app: sign in again, and delete the
old `Honk-Tech` copies.

Also added: version 1.0 build 1, copyright, the encryption flag, a privacy
manifest, and About rows for feedback (#97), the website, the privacy policy and
acknowledgements. The category is News, which Apple's category page says covers
RSS readers.

Publishing as an Individual, so the store's seller name is Eric Schewe.

iPhone simulator: unit 797 passed, plus the two About UI tests. macOS: unit 796
passed. The full UI suites were not re-run after the rename.

**Still owed before the first App Store submission:**
- iCloud (#63), planned for a separate session. The toggle says "Coming soon...".
- App Review needs a FreshRSS demo account, kept working for every submission.
  `rss.fizi.ca` is public through Cloudflare (LAN address only on Eric's own
  DNS), so check the login from outside the LAN, such as on cellular. (Since
  2026-11-21 the server is `rss.pickysysadmin.ca`; the same check applies.)

**Readability updater removed.** The app no longer downloads Readability.js from
jsDelivr, because guideline 2.5.2 bars downloading code that changes what an app
does. `BundledReadability` loads the copy in `Resources/`, and Settings only shows
its version. New versions of Readability ship in app updates: replace
`Resources/Readability.js` and bump `BundledReadability.version` together.

App Store Connect URLs: support is
`https://www.pickysysadmin.ca/pondscroll-a-rss-reader-for-the-apple-ecosystem/#support`,
privacy is `https://www.pickysysadmin.ca/privacy-policy/#pondscroll`. The privacy
section is now on the blog, and its jsDelivr mention needs to come out.

### #64 — Tip jar ✅ code, products still to create (2026-11-05)

*Closed 2026-11-20. The products are live, and a real purchase on 1.0 (1) went through.
The "Not verified" list below is out of date. The one path still untested, an
interrupted purchase arriving through `Transaction.updates`, was dropped as optional on
2026-11-21 by Eric's call. Nothing is owed on #64.*

A Support Pondscroll button in Settings, after Send Feedback, opens a screen of five
consumable tips: prices from `displayPrice`, no restore, nothing locked. The button
doesn't exist until `Product.products(for:)` returns something, so it's merged and
invisible. Code is in
`Features/Support/`. `docs/notes/04-tipJar.md` was corrected where building it proved
it wrong, and §9 there is the App Store Connect checklist.

`TipStore.init` takes the update sequence and the finish call as parameters, because
`SKTestSession` can't exercise those paths. §8 of the note lists what it can't do. The
one that costs the most time: `Product.purchase()` in a unit test puts up a real Apple
Account alert on the simulator and hangs until killed.

iPhone simulator: unit 795 passed, twice. macOS: unit 794 passed. `TipJarTests` passed
on iPhone, iPad and macOS. Running from Xcode on the simulator, StoreKit returned all five
products from `Pondscroll.storekit`. The full UI suites were not run. A Release build's app bundle has
no `.storekit` file.

**Not verified:**
- The real purchase sheet and `Transaction.updates`: Transaction Manager, then sandbox.
  On the iPhone 17 simulator a local purchase reached the thank-you with no sheet at
  all, and why is unexplained. Installed from Xcode on Eric's iPhone and iPad, the
  sheet does appear and the local purchase completes (2026-11-05). The sandbox run
  still has to show it, because a local run doesn't touch Apple's real purchase system.
- A real local purchase on the Mac. The Mac run used the fake store. Its rows draw as
  full-width bordered buttons, which reads fine.

### #63 — iCloud sync ✅ code, two-device checks still owed (2026-11-05)

Switched on for the app target. The account and FiveFilters key sync through iCloud
Keychain. Service addresses and on/off, the default source, the summary prompt and
words per minute sync through the key-value store. Everything else is per device.
`docs/notes/03-iCloudImplementation.md` is rewritten and has the behaviour.

iPhone simulator: unit 830 passed. macOS: unit 829 passed, ad hoc signed, so that
run proves the logic and not iCloud. A signed iOS device build provisions correctly.
`SettingsRoundTripTests` passed on iPhone. The full UI suites were not run.

**Blocks the Mac** *(resolved: the Mac was registered before the 2026-11-19
submission)*: "Device MUSTARDSEED isn't registered", so the Mac can't sign with
the iCloud capability until it is registered on the paid team. Until then, Mac builds
need ad hoc overrides, which is also what stands between us and the Mac UI suite.

**Not verified:** anything between two real devices. No test can do it, by design.
The checklist is §6 of the note, including the sign-in sheet's toggle and the conflict
alert, which no UI test can show because a UI-test launch has no iCloud.

**Before release:** update the website's iCloud list and the privacy policy's iCloud,
"Your account" and "Deleting your data" text. "Credentials are never synced" is now false.
**Done, checked 2026-11-19**: see the submission entry below.

**#63 live check, 2026-11-05:** Eric set up an iPhone from scratch, signed in and turned
on iCloud, then installed on an iPad and turned on iCloud, and everything synced. That
covers step 1 of §6 in the iCloud note. Steps 2 to 9 are still open, as far as reported.
#63 stays open in Forgejo, and its checklist there is the current one.

*Finished 2026-12-03, and #63 closed.* Eric ran every §6 check on his iPhone, iPad and
the Mac, and all of them passed. The Mac's signed Debug build has the sandbox,
KVS and keychain-access-group entitlements, it signs in from iCloud by itself, and
Remove Account on it signs the iPhone out. Step 5 was reworded: the app can't edit a
saved password, so a new one arrives by remove and re-add while the other device is
quit, which reaches the same-account, new-password row. The launch logs on the
iPhone and Mac have no KVS or keychain errors. Two unrelated console warnings were
split out for 1.0.2: #122 (`SwiftDataStore`'s context is created on the main queue)
and #123 (SwiftUI "tried to update multiple times per frame"). UI suites: iPhone 17
41 passed, 3 skipped; iPad Pro 11-inch (M5) 43 passed, 1 skipped; macOS 36 passed,
8 skipped (all iOS-only, Dynamic Type, or known XCUITest limits on the Mac); none failed.

### App Store listing, screenshots and the review account (2026-11-07)

`docs/appstore/listing.md` has every App Store Connect text field (all within Apple's
limits), the App Review notes, and suggested answers for the privacy label and age
rating. Screenshots are in `docs/appstore/screenshots/`. There are 5 iPhone shots at
6.9" (1320×2868) and 4 iPad shots at 13" landscape (2752×2064).

**Review account.** `appleReviewer` (the second account in `.env.local`) now has
7 feeds in 4 folders: NASA Image of the Day, Wikipedia Featured Articles, Wikimedia
Picture of the Day, WebKit, Swift.org, FreshRSS releases, The Picky SysAdmin. They're
chosen so the screenshots don't show anyone else's copyrighted writing. NASA News was
added and then dropped: it duplicates Image of the Day and carries APOD photos, which
are often the photographers' own copyright. NASA Science's feed was rejected by
FreshRSS. The sign-in works from outside the LAN, checked by pinning Cloudflare's
address.

**`scripts/store-screenshots.sh`** marks everything unread, erases the app and its
Keychain on the iPhone 18 Pro Max and iPad Pro 13" (M5) simulators, sets the status bar
to 9:41, and runs `StoreScreenshotTests` with the reviewer account passed as
`TEST_RUNNER_` variables. Then it exports the attachments and marks everything unread
again. `scripts/store-screenshots.sh reset` only does the unread reset. **Run it
before each submission**: opening an article marks it read, and Pane 1 hides anything
with nothing unread. That test is the only one in the UI target that touches the
network, and it skips unless the script launched it.

Learned while building it:
- xcodebuild runs the UI target on a *clone* of the simulator. `simctl status_bar` on
  the original still reaches the clone, but `XCUIDevice.shared.appearance` didn't reach
  the app.
- A landscape iPad screenshot from `XCUIScreen` is portrait pixels plus an orientation
  flag. The test redraws it upright, because App Store Connect checks pixel sizes.
- **#99: with App Theme = Dark the reader is blank** on the iOS simulator. *(Closed
  2026-11: it was a screenshot timing problem, not a theme bug. See #99 in Forgejo.)* It's
  reproducible, and Light renders the same article fine. Eric says dark mode has
  worked on his real iPhone and iPad since the first build, and the Mac run below
  renders dark correctly, so it looks simulator-only. The `LayoutTests` theme checks
  measure mean brightness, so they pass a blank dark page either way.

**Mac** (`scripts/store-screenshots.sh mac`, Eric at the machine): 4 shots, each the
app window padded onto a 2880×1800 canvas. Things to know about it:
- It builds ad hoc with `CODE_SIGN_ENTITLEMENTS=` and
  `SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG` on the command line, which drops the
  iCloud entitlement and flag together as the iCloud note requires. Normal signing
  fails with "No profiles", and `-allowProvisioningUpdates` was deliberately not used.
- It signs in to the real Mac app's Keychain item and cache. The script refuses if
  `cacheOwner` names any other account, and it signs out afterwards (Keychain item,
  `default.store*`, the preferences plist).
- Eric's firewall app asks about the unsigned build on first connect. The test's
  sign-in wait is 180 s to leave time to answer. Pick "Any connection": images and
  favicons come from other hosts.
- `StoreScreenshotTests` didn't compile for macOS at first (`XCUIDevice.orientation`).
  It does now, so the Mac UI suite builds again.

## First App Store submission (2026-11-19)

**Submitted:** Pondscroll 1.0 build 1, iOS and macOS, built from `91944f6`, together
with the five `pondscroll.tip.*` consumables (Small, Medium, Large, Generous,
Humongous, at the price points in `04-tipJar.md` §3). Build 1 is now used up on both
platforms, so **any resubmission must bump `CURRENT_PROJECT_VERSION` to 2**.

**How the builds went up.** From the terminal, not Xcode's Organizer:
`xcodebuild archive -scheme Pondscroll -configuration Release -destination
'generic/platform=iOS'` (then `macOS`) with `-allowProvisioningUpdates`, then
`xcodebuild -exportArchive` with an ExportOptions plist of `method`
`app-store-connect`, `destination` `upload`, team `8WB2PKB5YF`, automatic signing
and `uploadSymbols`. The archives are in `~/Library/Developer/Xcode/Archives/2026-11-19/`.
`ITSAppUsesNonExemptEncryption = NO` is already set, so there is no export compliance
question. **The Mac is now registered on the paid team**, so a Release Mac build signs
with the iCloud entitlement. The Mac screenshot run still builds ad hoc, as described
in the listing entry above.

**App Store Connect choices:**
- **China mainland is excluded.** It asked for a CAC security assessment and an
  AI-content filing, and an RSS reader would also need a news licence and an ICP
  filing. Neither is available to an individual developer.
- No App Store Server Notifications URL. The tips are consumables handled on the
  device and there's no server to notify.
- The accessibility labels are left for later (checklist in #111). Dark Interface and Larger Text are safe
  to claim. Claim VoiceOver and Voice Control only after a pass on a device.
- Third-party content: "Yes, with the necessary rights". Pondscroll ships no content
  and shows only the user's own subscriptions.

**Product page Header and Search Results assets** are in `docs/appstore/headersearch/`,
made by `make-assets.sh` there from the goose logos. The header is 3840×1646 and the
search results asset 3840×2560, each in light and dark. The art is widened with a
gradient sampled from its left edge, and the goose sits inside Apple's safe areas. The
logos are AI art that can't be reproduced. If the gradient sides ever need real
scenery, expand the existing image (Photoshop Generative Expand or similar) rather
than regenerating it.

**Mac screenshots retaken in light mode, and cleaned up** (`91944f6`):
- `StoreScreenshotTests` no longer uses `XCUIElement.screenshot()` on the Mac. That
  copies a rectangle, so the pixels behind the window's rounded corners came with it,
  and the Text Size popover, which is its own window hanging past the main window's
  edge, was cut off. `windowShot` crops a full-screen capture to the window (plus the
  popover for `04-typography`) and paints everything outside their rounded outlines
  in the padding colour, E9EEF3.
- Its constants are measured, not documented: window corner 24 pt, popover corner
  16 pt, and a 14 pt shadow margin round the popover's bubble. Recheck them if a
  macOS update changes the window chrome.
- Pixels per point come from `NSScreen.screens[0]`. XCTest's screen image reports its
  size in pixels, so `image.size` gives a ratio of 1, and the first attempt cropped
  the wrong half of the desktop.
- **App change:** Settings on the Mac opened with Words Per Minute focused and its
  text selected, because AppKit focuses a new window's first text field. `SettingsView`
  now clears that focus on appear (macOS only). This isn't in build 1.
- `EXTRA_WAIT=<seconds> scripts/store-screenshots.sh …` adds to every pause before a
  shot, for slow connections. The article list and reader waits are doubled.

Tested: the Mac screenshot test, four runs, the last one clean, with all four shots
checked by eye. An iOS `build-for-testing` succeeded. The unit and UI suites were not run.

**Website** (`pondscroll.pickysysadmin.ca`, checked 2026-11-19): the home page and
support page list what iCloud syncs. The privacy policy (effective 2026-11-08) says the
account and API keys sync through iCloud Keychain and that Apple handles tips. Two
small things are left:
- ~~The privacy policy's Remove Account line doesn't say that, with iCloud sync on, it
  signs out every device. The support page and the app's own alert do say so.~~ Done
  2026-11-21. The policy (effective 2026-11-21) now covers that, and also how to delete
  synced data from iCloud.
- ~~The home page says "Coming soon to the App Store". Change it on approval.~~ Done
  2026-11-20: the home page now links to the App Store listing.

**Still open** *(as of 2026-11-19; see Forgejo for the current state)*:
- ~~#64: a sandbox purchase on a real device.~~ Closed 2026-11-20 after a real purchase
  in production. See #64.
- ~~#108: the iPhone screenshot size error.~~ Closed as a false alarm (wrong slot). See
  #108.
- #63: the two-device iCloud checks, steps 2 to 9 of §6 in the iCloud note.
- Keep the reviewer account and server up until review finishes. Run
  `scripts/store-screenshots.sh reset` before every submission.

## 1.0 approved, and 1.0.1 for the Mac (2026-11-21)

**Approved:** Pondscroll 1.0 build 1 on both iOS and macOS. The Mac approval came on
the morning of 2026-11-21. The website's home page has linked to the App Store
listing since 2026-11-20.

**#110, the first update.** On the Mac, the launch sign-in sheet can't be dismissed
without an account, and it disables the window's close button. Someone who
installed Pondscroll before having their FreshRSS details to hand had to Force Quit.
`AccountView` now shows **Quit Pondscroll** in the sheet's toolbar
(`.cancellationAction`) while `needsAccount` is true (`7b225cf`). iOS is unchanged:
apps there don't quit themselves.

- **Keep it a toolbar item.** An attempt to put Sign In bottom-left and Quit
  bottom-right in a hand-built row drew both buttons and never delivered the click,
  first in a `safeAreaInset` over the form and then in a `VStack` below it. The cause
  wasn't found and the change was reverted.
- **Covered by `LaunchTests.testQuitButtonLeavesTheSignInSheet`** (macOS only,
  `a56431c`). It clicks Quit and waits for `.notRunning`. UI-test launches never show
  the sign-in sheet, so the new `-PondscrollUITestNeedsAccount` flag
  (`AppEnvironment.uiTestingNeedsAccountArgument`) lets it come up. Credentials are
  ephemeral under UI testing, so it's the fresh-install screen.

**1.0.1 is Mac-only.** Since build 1, the changes are #110, the Mac Settings focus
fix, and #109, which is a build setting plus an App Store Connect choice. None of them
changes what an iPhone or iPad runs, so iOS stays on 1.0. An approved 1.0 can't take
another build, so `MARKETING_VERSION` goes to `1.0.1`. `CURRENT_PROJECT_VERSION` is
already 2 and unused.

**Tested before 1.0.1 (2026-11-21), on the Mac:**
- The full `PondscrollUITests` suite except `StoreScreenshotTests`, with 2 workers:
  41 tests, 0 failures. The 5 skips are the iPhone and iPad only ones (rotation, the
  iPad layout, the largest text size, VoiceOver on article rows).
- `PondscrollTests` run serially: 830 tests pass. The first run failed once in
  `TipStoreTests.approvalArrivesThroughTheListener`. The test waited for the finish
  count and then read the status, but `settle` sets `.thanked` only after `finish`
  returns, so the test could catch the gap between them. It now waits on the
  status, as `listenerDiscardsUnverified` already did. No app change.
- iOS: `build-for-testing` only. iOS stays on 1.0.

**Uploaded:** 1.0.1 build 2 for macOS, from `a04eb23`, on 2026-11-21. Same steps as for
1.0: Release `xcodebuild archive` to
`~/Library/Developer/Xcode/Archives/2026-11-21/Pondscroll-macOS-1.0.1-2.xcarchive`,
then `-exportArchive` with the same ExportOptions (app-store-connect, upload). arm64
only, like 1.0. The reviewer account was reset first (180 items, all unread). Build 2
is now used up, so `CURRENT_PROJECT_VERSION` is 3. Eric created the 1.0.1 version
in App Store Connect and submitted it to App Review on 2026-11-21.

## Dev server moves to rss.pickysysadmin.ca (2026-11-21)

Pondscroll is being prepared for open source under GPL-3.0-or-later (`LICENSE`,
`SECURITY.md`, `CONTRIBUTING.md`, `README.md`, `.gitleaksignore`). As part of that, the
FreshRSS server used for development and App Review moves off Eric's personal domain:

| Was | Now |
|---|---|
| `rss.fizi.ca` (public through Cloudflare) | `rss.pickysysadmin.ca` (public) |
| `rss-ft.fizi.ca` (FiveFilters, LAN only) | `rss-ft.pickysysadmin.ca` (LAN only) |
| `mercury.fizi.ca` (Mercury, LAN only) | `mercury.pickysysadmin.ca` (LAN only) |

- **One account.** The `claude` dev account is retired. `appleReviewer` is now the only
  account, used by `GReaderLiveTests`, `scripts/store-screenshots.sh` and App Review.
  `.env.local` holds it as `PONDSCROLL_TEST_USER` / `PONDSCROLL_TEST_PASSWORD`, and the
  `…USER2` / `…PASSWORD2` pair is gone. The username and API password carry over.
- **Both live suites run against this account.** `GReaderLiveTests` only reads; its
  punctuated-folder test is covered by `Space & Science` and `Web & Open Source`, as the
  `claude` account's `Category&3` used to. `SyncLiveTests` marks one article read and
  puts it straight back, so the account ends where it started unless a run is
  interrupted mid-test. Manual testing in the app while signed in to this account does
  change what the reviewer sees, so run `scripts/store-screenshots.sh reset` before
  every App Store submission, as before.
- **Lost with `claude`:** the comma in `Category,2`, and the partial-text feeds (Ars
  Technica, Bleeping Computer) used to compare extraction. Unit-test fixtures still
  cover the comma. Add a partial-text feed to `appleReviewer` if extraction needs
  checking live again.
- **Code and tests:** every `fizi.ca` host in `Pondscroll/`, `PondscrollTests/` and
  `PondscrollUITests/` now says `pickysysadmin.ca`. The only network access is through
  `.env.local`; the rest are example hosts in unit tests and comments.
- **Dated entries above keep `rss.fizi.ca`**, since that's the server those runs used.
- **App Review notes** in `docs/appstore/listing.md` give `rss.pickysysadmin.ca`. App
  Store Connect's App Review Information has to be changed to match by hand.
- **Rebuilt on the new server (2026-11-21).** `appleReviewer` signs in on the LAN and
  through Cloudflare's public address. Six of the seven feeds are back in their
  folders. FreshRSS refused The Picky SysAdmin (`https://www.pickysysadmin.ca/feed/`)
  with a 400, though the feed loads from the Mac over both the LAN and Cloudflare, even
  with FreshRSS's user agent. So the server itself can't fetch it, which points at DNS
  or routing from the FreshRSS host. After a reset: 110 items, all unread. macOS unit
  tests 830/830, including `GReaderLiveTests` and `SyncLiveTests`.
- **All seven feeds now.** The 400 was FreshRSS's newer rule refusing to fetch feeds
  from internal addresses (`www.pickysysadmin.ca` resolves to the LAN from the server).
  Eric allowed the internal hosts in FreshRSS's configuration, and The Picky SysAdmin
  was added to `Self-Hosting`. After a reset: 130 items, all unread.

## Gentle test runs and lessons back from Pondping (2026-11-26)

Pondping started from this repo's test script and learned a few things on the same
machine. They're brought back here:

- **One simulator up at a time.** `scripts/run-tests.sh` now shuts down every other
  simulator before a device and shuts the device down afterwards. That's the fix for the
  2026-11-08 overheating, which Pondping adopted but this script never got. A serial run
  (the unit target, or `WORKERS=1`) passes `-parallel-testing-enabled NO`, so it runs in
  the booted simulator with no clone. Runs one after another are fine; two at once are not.
- **`GENTLE=1`** keeps a run under about 80% CPU. macOS has no hard cap (`nice` only
  reorders work), so it lowers priority, which mostly moves work onto the efficiency cores:
  - `xcodebuild` runs under `taskpolicy -c utility -jobs 3`.
  - Tests run on one worker.
  - A watcher marks the simulator's processes as background, except accessibility,
    `testmanagerd`, the runner, the app, SpringBoard and backboardd. Marking those
    starved the accessibility server. It also skips PIDs still named `xpcproxy`, because
    the mark survives the exec into the real program.
  - It skips `PerformanceTests`, whose ceilings assume full speed. The script header has
    the details.
- **`scripts/bench-tests.sh`** measures wall time and CPU per mode. It runs from a clean
  build with nothing booted, with `top` sampling every 2 s and a cool-down between modes.

The iPhone UI suite (43 tests, 3 skipped, and `GENTLE=1` also skips the 3 performance
tests), with CPU as total user + sys across all 10 cores:

| Mode | Wall time | Average | Median | p90 | Over 80% for |
|---|---|---|---|---|---|
| `WORKERS=2` (the default) | 666 s | 58% | 45% | 100% | 35% of the run |
| `WORKERS=1` | 1052 s | 22% | 14% | 40% | 6% |
| `GENTLE=1` | 1107 s | 32% | 22% | 66% | 1% |

Unlike Pondping's 4-test suite, where two workers were slower *and* hotter, here two
workers are about 37% faster than one, but run much hotter. **The default stays at two.**
Use `WORKERS=1` or `GENTLE=1` when heat matters more than time. `GENTLE=1` costs about
the same time as one worker and is the only mode that stays under 80% almost throughout.

**`LayoutTests.testRotatingKeepsTheReadingPosition` is flaky**, independent of all this.
It failed in all three benchmark runs, and run alone with the *unchanged* settings it
passed 2 of 5. Every failure has the same shape: the top of the reader sits at 94–100% of
paragraph 2, right on a boundary, and after the rotation it reports the start of
paragraph 3 (once, paragraph 2 at 57%). So either the position held across the rotation
(#104) rounds onto the next paragraph at a boundary, or the test picks a starting point
too close to one. Filed as #112.

*Resolved 2026-12-02 (#112): both, and mostly the app.* Logging the script showed that the
rotation reflows the document to an in-between width a frame before `innerWidth` changes,
and WebKit scrolls in that frame. Keyed on `innerWidth`, the script captured that frame as
the reader's place and restored the turn to it, landing at paragraph 2 at 44% every time.
It now keys on `documentElement.clientWidth`. The test also measures across a paragraph
boundary, so 2 at 100% and 3 at 0% count as the same place. On iPhone 17 / iOS 27.0, run
alone: old script 8 failures in 17 runs, new script 10 of 10 passing.

On a real iPhone, the turn back to portrait then flickered between two places for most of a
second, and stopped a paragraph off. `realign()` corrected with `scrollBy(delta)`, and
mid-rotation a scroll reaches the next frame's measurements a frame late, so each delta was
added on top of one still landing. The offset cycled around the target every six frames
(three of six logged simulator runs). Sampled every third frame at 60 fps, that looks like
the A/B flicker in Eric's screen recording. It now scrolls to an absolute target computed
from `offsetTop`, and every hold settles in two or three frames.

*Follow-up 2026-12-03 (#121): the iPad simulator failure was the fixture, not the reader.*
On the iPad Pro 11-inch (M5), the test stopped before rotating with "Expected to be
mid-article, was at the top". The swipes did scroll: the first one took the progress meter
to 100%. At the largest text, the iPad's 800-point column fits a fixture paragraph in three
lines, so the whole article scrolls only 316 points, and paragraph 1 never leaves the top.
The test came in with #104 and was only ever run on iPhones. Two changes:

- `-PondscrollUITestLongParagraphs` makes each fixture paragraph eight sentences instead of
  one, about 685 points each on that iPad. The test passes it on iPad only. The iPhone, and
  every other test that opens an article, keeps the usual body.
- Two slow swipes on the long fixture stop within about 15 points of the end of paragraph 1,
  and they fell either side of it from run to run (one failure in a full LayoutTests run).
  The test now swipes again, up to three more times, while paragraph 1 is still at the top.
  The iPhone is already past it after two, so its path is unchanged.

iPad, iOS 27.0: the rotation test passed 7 of 7 run alone, and LayoutTests twice in a row
passed 18 of 18. iPhone 17: LayoutTests green.

## 1.0.2 uploaded for iOS and Mac (2026-12-10)

1.0.2 build 3 brings iOS and Mac back into step (iOS skips 1.0.1). It holds every
issue on the `1.0.2` milestone; #116 tracks the release and its draft release notes.
The last two in were #125 (iPad: Pane 1 comes straight back after a swipe out of the
reader) and #126 (the mark-all confirmation hangs off its bottom-bar button).

**Tests at `6417a5d`:** `scripts/run-tests.sh all both`, then `scripts/run-tests.sh all
mac`, one device at a time, with no failures. iPhone 17: 872 unit, 42 UI passed, 4
skipped. iPad Pro 11-inch (M5): 872 unit, 45 UI passed, 1 skipped. Mac: 871 unit, 37 UI
passed, 9 skipped (the iPhone and iPad only tests). The new
`NavigationTests.testMarkAllConfirmationSitsByTheBarButton` ran on all three; the Mac
shows the confirmation as its centred alert, as Pondping's does.

**Uploaded:** iOS and macOS build 3 from `6417a5d`, the same way as 1.0 and 1.0.1:
Release `xcodebuild archive` to
`~/Library/Developer/Xcode/Archives/2026-12-10/Pondscroll-{iOS,macOS}-1.0.2-3.xcarchive`,
then `-exportArchive` (app-store-connect, upload, team `8WB2PKB5YF`, automatic signing,
symbols). The reviewer account was reset first (193 items, all unread). Build 3 is now
used up, so `CURRENT_PROJECT_VERSION` is 4. Eric fills in App Store Connect and submits
both for review.

## FreshRSS 1.31.1 assessed, no changes needed (#127, 2026-12-25)

Compared `greader.php`, `Entry.php`, `Feed.php` and `f.php` between 1.31.0 and 1.31.1, and
`greader.php` between 1.30.0 and 1.31.0, against what the app calls. No code changed.

- **Paging fix (FreshRSS #9727) helps us.** Older servers could skip an unread article at a
  page boundary. The details are in `02-PondscrollSyncBehaviour.md` §2.
- **`stream/items/ids` is now streamed**, with a JSON content type. Paging the dev account by
  10 returned the same 241 ids, in the same order, as one request.
- **`it`/`xt` fixes** only change starred queries, which we don't send.
- **`srcset`** is already on the sanitizer's allow-list. **Enclosure thumbnails** lost their
  `title`, but `DuplicateImagePruner` goes by class names, which are the same.
- **1.31.0's breaking login change** is the web login only. `ClientLogin` still works.
- **The new plain-text feed kind** sends its diff as a `<pre>` block with ➕ and ➖ sections.
  The sanitizer keeps `<pre>` and the reader scrolls it sideways. Checked by reading the code,
  not with a real feed of that kind.

**Tests:** the dev server already runs 1.31.1 (its streamed ids layout is new in that release).
`SIM_OS=27.3 scripts/run-tests.sh unit` on iPhone 17: 872 passed, including the 9 live tests.
The account was unchanged afterwards. UI, iPad and Mac tests were not run, as no code changed.

*Follow-up, same day: the scripts no longer pin a simulator version.* The iOS 27.0 simulators
were removed on purpose, and the pinned default of 27.0 then failed before any test ran.
`run-tests.sh` and `store-screenshots.sh` now default to the newest iOS that has simulator
devices (27.3 here). They go by devices because the 27.0 runtime is still installed without
any. `SIM_OS` still overrides it. The deployment target stays at 27.0, so the sweep no longer
runs on the minimum version.

`scripts/run-tests.sh all both` on iOS 27.3: iPhone 17, 872 unit and 42 UI passed, 4 skipped.
iPad Pro 11-inch (M5), 872 unit and 45 UI passed, 1 skipped. No failures. The screenshot script
was only checked for syntax and the version it picks, not run.

## Unit tests by default, UI tests only when needed (#128, 2026-12-25)

The old rule in `CLAUDE.md` was "unit tests, plus UI tests where relevant", which left
"relevant" undefined. The command beside it, a bare `scripts/run-tests.sh`, ran the whole UI
suite and no unit tests.

- **`run-tests.sh` defaults to `unit`.** UI tests need `ui` or `all`. `bench-tests.sh` passes
  its target explicitly, so it still measures the UI suite.
- **`ONLY=` runs chosen classes** (`ONLY=LayoutTests scripts/run-tests.sh ui ipad`), so checking
  one screen no longer costs a full suite. An unknown class is refused before anything boots.
- **A run where nothing passed or failed now fails.** An iPad-only test picked on the iPhone
  skips, and used to report green without running.
- **`CLAUDE.md` says which tests to run**, under "Which tests to run". The full sweep is for
  releases, or when Eric asks. The cost: a UI regression from a change that looks unrelated may
  not show until that sweep.

**Tests:** the bare command on iPhone 17, iOS 27.3: 872 unit passed. To check `ONLY`, one
LaunchTests case passed, two unit suites passed (16 tests), and the iPad rotation test on iPhone
failed as "NOTHING RAN", as intended. No other UI tests ran, as no app code changed.

## The sidebar's focused selection is readable (#129, 2026-12-25)

On the iPad and the Mac, the unread count and a category's chevron stayed grey on the focused
row's blue. The fix is Pondping's (eric/Pondping#143), whose `docs/notes/89-sidebar-selection.md`
has the measurements.

- **The fill changed as well as the text.** White on the system's blue is only 2.6:1 to 4.0:1 in
  three of the four cases. `Palette.focusedSelection` is a darker blue on the iPad, set with the
  list's `.tint`. The Mac ignores a tint there, so `focusedSelectionBackground()` draws
  `selectedContentBackgroundColor` behind each row.
- **`SidebarRowStyle` wraps the title, count and chevron.** It changes them only on the focused
  selection, so the grey selection keeps its colours. New text or icons in a row need it too.
- **No `.tint(.blue)` was needed.** Nothing else in the list uses the default blue: the header,
  banner and empty row set their own colours. The feed's fallback icon has its own tile, so it
  keeps its grey.
- **Two test classes, both named `SidebarSelectionTests`.** The unit one draws the real sidebar on
  the Mac with nobody at the machine. The UI one measures pixels on the iPad and skips on iPhone.
  Both cover Unread, a category and a feed, in light and dark, and both failed with the sidebar's
  changes undone.

**Tests:** unit tests, 874 passed on the Mac and on iPhone 17. UI: `SidebarSelectionTests` on the
iPad and, with Eric at the machine, the Mac: 2 passed on each. No other UI tests ran, as only
colours changed.

**Screenshots:** after 1.0.2 was approved, the iPad's `01-feeds-and-articles` and `05-settings` were
retaken, and `search-app-light.png` rebuilt from the first. The other iPad shots don't show the
sidebar and were left as they were: the retake opened on a Christmas photo.

The Mac's `01-feeds-and-articles` was retaken too, and its other shots left alone for the same reason.

**`store-screenshots.sh mac` can't always protect or clear the Mac app's data.** Without access to
other apps' data, macOS blocks the terminal from reading the app's container. The script takes that
as "nobody is signed in", and its cleanup can't delete the cache. Check whose account the Mac app
holds before running it. This time Eric had deleted the app and doesn't use it on the Mac.
