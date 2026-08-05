# Pondscroll — Chunk Progress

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
PONDSCROLL_TEST_URL=https://rss.fizi.ca
PONDSCROLL_TEST_USER=claude
PONDSCROLL_TEST_PASSWORD=<API password from docs/DEV_INSTANCE.md>
```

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
