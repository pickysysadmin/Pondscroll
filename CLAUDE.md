# Pondscroll

An RSS reader for iPhone, iPad and Mac that syncs with your own
[FreshRSS](https://freshrss.org) server, through its Google Reader (GReader) API. It's on
the App Store. The website is a separate repo, `Pondscroll-Website`.

## Where things are

- **Progress and decisions:** `docs/notes/progress.md`, one section per chunk or issue,
  newest last. It records dead ends so they don't get retried. Search it before trying
  something that sounds like it might already have been tried.
- **Design docs:** `docs/README.md` indexes `docs/`. **Read
  `docs/references/02-PondscrollSyncBehaviour.md` before touching `Pondscroll/Sync/` or
  `Pondscroll/Networking/`.** Breaking its rules loses data silently.
- **Issues** are on Forgejo at `git.pickysysadmin.ca`, which is also the git remote. It
  isn't GitHub, so `gh` doesn't work here. Use the `gt` CLI (see the global `gt` skill).
  For example, `gt issue view <n> --comments` and `gt issue list --state all`. Run `gt`
  writes in a call of their own, not chained with `git`. Each release has a milestone
  named for its version, for example `1.0.3`, which holds its issues. From 1.0.3 on there
  is no separate tracking issue (1.0.2 used #116).
- **GitHub** (`github.com/pickysysadmin/Pondscroll`) is a public mirror. Public bug reports
  and pull requests arrive there. Accepted changes are merged here and pushed back.
- **Pondping** (`~/Documents/Gitrepos/Pondping`) started from this repo's layout, design
  tokens and test scripts. Lessons learned in one are often brought back to the other.
- **License:** GPL-3.0-or-later. `CONTRIBUTING.md` carries the App Store distribution grant.
  Readability.js is bundled under Apache 2.0.

## Stack

- Swift 6 with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` and approachable concurrency.
  SwiftUI and SwiftData.
- iOS, iPadOS and native macOS, all with a minimum of 27.0. One multiplatform app target.
  Don't set a 27.1 deployment target: 27.2's macOS SDK wrongly accepts it (187160501).
- **No SPM dependencies.**
- `Pondscroll.xcodeproj/project.xcproj` is Xcode 27's JSON project format, and it's safe
  to edit by hand. `Pondscroll/` and the test folders are file-system synchronized
  groups, so new files join their target automatically. Every non-source file in
  `Pondscroll/` is copied into the app bundle, so documents go in `docs/`.
- Bundle ID `ca.pickysysadmin.Pondscroll`, team `8WB2PKB5YF`. iCloud sync is compiled in
  with `PONDSCROLL_ICLOUD`.

## Secrets

- `.env.local` holds the FreshRSS test account (`PONDSCROLL_TEST_URL`, `_USER`,
  `_PASSWORD`). It's also the **App Review account**, so anything done while signed in to
  it changes what the reviewer sees. `docs/DEV_INSTANCE.md` holds the dev server's
  details. Both are gitignored: never commit them, and never print their values.

## Building and testing

```sh
scripts/run-tests.sh             # unit tests, iPhone simulator (the default)
scripts/run-tests.sh unit mac    # unit tests, macOS
ONLY=LayoutTests scripts/run-tests.sh ui        # chosen UI test classes, iPhone
ONLY=LayoutTests scripts/run-tests.sh ui ipad   # the same, iPad
scripts/run-tests.sh ui both     # every UI test, iPhone then iPad
scripts/run-tests.sh all both    # the full pre-release sweep (then `all mac`)
GENTLE=1 scripts/run-tests.sh    # slower and cooler: stays under ~80% CPU
scripts/bench-tests.sh           # measure CPU and wall time per mode
```

The script header lists the other options (`fast`, `REPEAT`, `WORKERS`).

**Which tests to run (#128).** These are rules, not suggestions:

- **Every code change:** run the unit tests. A change to documents only needs no tests.
- **UI tests only when the change can affect what they check:** views, navigation, layout,
  gestures, accessibility labels or identifiers, app launch, or the UI tests and their
  support code. Run just the classes that cover the change, with `ONLY=`. Add iPad only if
  the change touches iPad layout or behaviour.
- **The full sweep** (`all both`, then `all mac`) only before a release, or when Eric asks.
- **Anything else:** if UI tests seem worth running outside these cases, ask Eric first.
- **Record it:** say in `progress.md` which UI tests ran, or that none did and why.

**Be gentle with the machine.** It's a fanless MacBook Air with four performance cores.
Two simulators up at once have overheated it and crashed unrelated system processes.

- Run tests through `scripts/run-tests.sh`. It keeps one simulator up at a time, shuts it
  down afterwards, and keeps every run's `.xcresult` bundle in `TestResults/`. Read
  results from the summary it prints, not from scrolling `xcodebuild` output.
- **Never run two test runs at the same time.** Runs one after another are fine.
- **Never pass `-parallel-testing-enabled YES`.** It overrides the test plan, and
  `PondscrollTests` must run serially because it shares URLProtocol stubs and a global
  URLSession. About eighteen good tests fail if it doesn't.
- The full sweep covers iPhone **and** iPad. iPad-only layout tests skip on iPhone and
  report green without running.
- The live tests (`GReaderLiveTests`) read `.env.local` through `#filePath`. Unit tests
  run inside the app host, which doesn't inherit the shell environment, so
  `PONDSCROLL_TEST_URL=… xcodebuild test` silently skips them.
- Run macOS UI tests (`scripts/run-tests.sh ui mac`) only with Eric at the machine.
  "Timed out while enabling automation mode" means nobody answered the OS prompt. Ask
  whether he's there before writing the Mac off.
- Builds must have **zero warnings**.
- Unit tests use Swift Testing (`@Suite`, `@Test`, `#expect`). UI tests are XCUITest
  classes marked `nonisolated`. In UI tests, press controls with
  `XCUIElement.tapOrClick()` from `UITestSupport.swift`, not `tap()`: on macOS 27,
  `tap()` is a touch event the app ignores.
- App Store screenshots and the review-account reset go through
  `scripts/store-screenshots.sh`. Run `reset` before every submission. Releases are
  archived and uploaded from the terminal with `xcodebuild archive` and
  `-exportArchive`. The last release's section in `progress.md` has the exact steps.

### Xcode-provided skills and MCP tools

Xcode's agent skills, MCP tools and `xcodebuild` hook come from Apple's Claude Code plugin
`xcode@claude-plugins-official`, which loads as `xcode-integration`. It is installed at user
level, not in this repo. It links to the plugin Xcode generates for the installed build, so
it stays current across Xcode updates. Don't export or copy skills by hand, and don't add
`xcrun mcpbridge` as a separate MCP server: either would duplicate what the plugin provides.

- Xcode must be running, with "Allow External Agents to Use Xcode Tools" turned on in
  Settings > Intelligence. Open the project with `XcodeOpenWorkspace` before using the
  tools.
- Prefer `XcodeRefreshCodeIssuesInFile` for diagnostics while editing, and `BuildProject`
  to check a build. Answer Apple API questions with `DocumentationSearch` and
  `RunCodeSnippet` before asking Eric to try something on a device.
- The plugin's hook denies the first command in each session that runs `xcodebuild`
  directly, as a reminder to prefer the tools above. `scripts/run-tests.sh` isn't
  affected, because the hook only looks at the command as typed. When `xcodebuild` is
  the right call, for example for archives, re-issue the command.
- Skills are named `xcode-integration:<name>`, for example `swiftui-specialist`, `xctrace`
  (profiling), `modernize-tests`, `localization`, `foundation-models-specialist` (the
  article summary uses FoundationModels) and the three `accessibility-*-specialist`
  audits (see #111).
- **`xcode-integration:device-interaction`**: use it to check a UI change on a simulator
  by hand: tap, type and take screenshots, with no XCUITest file. The flow is
  `DeviceInteractionStartWorkspaceSession`, then `DeviceInteractionInstallAndRun`, then
  `DeviceInteractionSynthesize`, then `DeviceInteractionEndSession`. The skill expects a
  subagent to do the tapping and typing. The one-simulator rule above still applies:
  shut the simulator down and end the session when you're done.

## Code style

- Write `///` doc comments that explain **why**, not what: the constraint, the bug it
  prevents, the alternative that didn't work. Reference the issue number, for example
  `(#104)`.
- Views read from protocols and stores, not straight from a `ModelContext`. Use
  `#if os(macOS)` only where the platforms really differ.

## Session workflow

1. Read this file, the issue (`gt issue view <n> --comments`), and the relevant parts of
   `docs/`.
2. At the end of a code change, run `scripts/run-tests.sh` (unit tests) and make sure it's
   green. Run UI tests only when "Which tests to run" above calls for them.
3. Record what was done, decided and ruled out in `docs/notes/progress.md`.
4. Commit with a message that references the issue, for example `Debounce Pane 2 search
   (#91)`, then push to `origin main`.
