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
