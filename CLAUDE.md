# Pondscroll

An RSS reader for iPhone, iPad and Mac that syncs with your own
[FreshRSS](https://freshrss.org) server, through its Google Reader (GReader) API. It's on
the App Store. The website is a separate repo, `Pondscroll-Website`.

## Where things are

- **Notes and decisions:** `docs/notes/`, one file per topic, indexed in `docs/README.md`.
  They record dead ends so they don't get retried. Search them before trying something
  that sounds like it might already have been tried. `docs/notes/progress.md` holds
  everything up to 2026-12-31 and is closed (#132): search it, but don't add to it.
- **Design docs:** `docs/README.md` indexes these too. **Read
  `docs/references/02-PondscrollSyncBehaviour.md` before touching `Pondscroll/Sync/` or
  `Pondscroll/Networking/`.** Breaking its rules loses data silently.
- **Threat model:** `THREAT-MODEL.md` says who might attack the app, which rules keep them
  out, and which risks are accepted. Each rule ends with "Enforced:" and the code that does
  it. A change that moves or replaces that code updates the file in the same commit, and a new
  rule needs a tagged test (`docs/notes/09-threat-model-and-decision-checks.md`). **Start
  a security audit only when Eric personally asks for one.** An audit uses a very large number
  of tokens. That covers anything like one too, such as a sweep for vulnerabilities or a set
  of reviewer subagents. A finished fix or a release isn't a reason to start one.
- **Issues** are on Forgejo at `git.pickysysadmin.ca`, which is also the git remote. It
  isn't GitHub, so `gh` doesn't work here. Use the `gt` CLI (see the global `gt` skill).
  For example, `gt issue view <n> --comments` and `gt issue list --state all`. Run `gt`
  writes in a call of their own, not chained with `git`. Each release has a milestone
  named for its version, for example `1.0.3`, which holds its issues. From 1.0.3 on there
  is no separate tracking issue (1.0.2 used #116).
- **Pondping** (`~/Documents/Gitrepos/Pondping`) started from this repo's layout, design
  tokens and test scripts, and **Pondcast** (`~/Documents/Gitrepos/Pondcast`) followed.
  Lessons learned in one are often brought back to the others.
- **License:** GPL-3.0-or-later. `CONTRIBUTING.md` carries the App Store distribution grant.
  Readability.js is bundled under Apache 2.0.

## GitHub mirror

`github.com/pickysysadmin/Pondscroll` is the public, read-only mirror of this repo. Forgejo
is the main repository, and it's private.

- **Treat every push to `main` as public right away.** The mirror pushes on every commit.
  Never put secrets, or details of a security problem that isn't fixed and released yet, in
  a commit, its message or a doc.
- **A security fix waits off `main`.** Commit it, with its test and notes, to a
  `security/<issue>` branch on Forgejo, and leave the issue open. It's merged when Eric says
  the release with the fix is available. Until then `main` would tell everyone about a hole
  that readers can't update away from.
- Only `main` is mirrored (the push mirror's `branch_filter`), so other branches stay
  private. Keep the filter: SECURITY.md promises that fixes are worked on in private.
- **Never merge or push on GitHub.** The mirror overwrites it. Public bug reports and pull
  requests arrive there. Read an outside pull request before building or testing it, and
  merge it here with its commits unchanged. The mirror then pushes them to GitHub, which
  marks the pull request as merged.
- Issue numbers in commits and docs (`#17`) mean Forgejo issues, not GitHub ones.
- If GitHub falls behind, look at `last_error` in
  `gt api repos/eric/Pondscroll/push_mirrors`. An expired GitHub token is the likely cause.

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
scripts/run-tests.sh changed     # before a commit: unit tests, plus the UI tests for what changed
scripts/run-tests.sh             # unit tests, iPhone simulator (the default)
scripts/run-tests.sh unit mac    # unit tests, macOS
ONLY=LayoutTests scripts/run-tests.sh ui        # chosen UI test classes, iPhone
ONLY=LayoutTests scripts/run-tests.sh ui ipad   # the same, iPad
scripts/run-tests.sh ui both     # every UI test, iPhone then iPad
scripts/run-tests.sh all both    # the full sweep: weekly, and before a release
GENTLE=1 scripts/run-tests.sh    # slower and cooler: stays under ~80% CPU
scripts/bench-tests.sh           # measure CPU and wall time per mode
```

The script header lists the other options (`fast`, `REPEAT`, `WORKERS`).

**Before a commit, run `scripts/run-tests.sh changed` and nothing wider** (#131,
`docs/notes/06-tests-before-a-commit.md`, which replaces #128's rules).

- It runs every unit test, on the Mac too when a changed file has code of its own per
  platform, and only the UI tests that cover the changed files. Documents and scripts alone
  run nothing. `DRY=1` shows the choice without running it.
- Use `changed both` only when the change lays out differently on the iPad.
- `changed` picks UI tests from the table in `scripts/ui-tests-for.sh`. A new screen or UI
  test class gets a line there in the same commit. If a change clearly affects a screen the
  table misses, add that too, rather than running the full suite.
- While working, run only the tests you need with `ONLY=`.
- **The full sweep** (`all both`, then `unit mac`, and `ui mac` with Eric at the machine) is
  for a release, and about once a week or after a batch of issues. Run it, or `ui` without
  `ONLY`, only then or when Eric asks.
- **Record it:** say in the issue's note, or its closing comment, which tests ran.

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
  `-exportArchive`, then the archived commit is tagged. `docs/notes/07-releasing.md` has
  the exact steps.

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

## Hostile servers

Treat everything a server, feed or web page sends as chosen by an attacker (#135,
`docs/notes/08-hostile-servers.md`):

- Read responses with `BoundedResponse.data`, on `URLSession.keepingNothing`. A sync answer over
  its limit throws. Never use part of one.
- Check a number before converting it. `Int(_:)` and `.seconds(_:)` crash on NaN and on anything
  out of range.
- Give every `FetchDescriptor` a limit, or page with `ModelContext.forEachPage`.
- Compare addresses with `WebOrigin`, never by host or port.

`scripts/run-tests.sh` checks this first. A line that has to differ says why on the line above:
`// network-rule:`, `// fetch-rule:` or `// origin-rule:`. The reason must be true every time.
Never add one only to make the check pass.

## Settled decisions

`docs/notes/` records what was decided and fixed, and why. Reading it when you touch the code
it covers is what stops a session from undoing an old fix or changing something already
settled.

- **Before changing existing behaviour**, search `docs/notes/` (`progress.md` included) for
  the file name, the symbol and any issue number cited in the code, for example
  `grep -rnw '#50' docs/notes`, and read the parts that match. **Read the Forgejo issue too**
  (`gt issue view <n> --comments`): many issues from #59 on are only written up there.
- **If the change would reverse a recorded decision or undo a fix, stop and ask Eric.** Name
  the note or issue and say what has changed since. When Eric agrees, update the note in the
  same commit.
- **Every bug or vulnerability fix gets a test that fails if the fix is undone**, with the
  issue number in its comment. The test catches a regression when a session misses the note.
- A decision no test can reach, such as an entitlement, goes in `scripts/check-decisions.sh`.

## Session workflow

Work one issue per session.

1. Read this file, the issue (`gt issue view <n> --comments`), and the relevant parts of
   `docs/`.
2. Check that the issues it **depends on** are closed. If one isn't, stop and say so.
3. At the end, run `scripts/run-tests.sh changed` and make sure it's green. Don't run the
   full suite for a commit.
4. Record what was done, decided and ruled out in a note in `docs/notes/`: the topic's own
   file if it has one, otherwise a new numbered one with a row in `docs/README.md`. A small
   change with nothing to decide needs only the issue's closing comment. A finding that
   changes future work also goes into the issue it affects, because the next session reads
   its own issue first.
5. Commit with a message that references the issue, for example `Debounce Pane 2 search
   (#91)`, then push to `origin main`. Keep one commit per issue, so a bad one can be
   reverted on its own.
6. Close the issue with `gt issue close <n>`.

Eric has approved steps 5 and 6 in advance (2026-12-31): once the fitting tests are green,
commit, push to `origin main` and close the issue without asking. For those actions this
overrides the `gt` skill's rule to ask first. It doesn't cover force pushes, history
rewrites, deleting branches or anything on GitHub, or pushing a security fix to `main` before
its release ("GitHub mirror", above).
