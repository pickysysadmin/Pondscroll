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
