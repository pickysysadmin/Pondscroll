# Which tests run before a commit

Written 2026-12-31 (#131). A commit runs the tests that fit the change, and the full suite runs
about weekly and before a release. The idea is Pondping's (`docs/notes/87-tests-before-a-commit.md`
there). This replaces the rules #128 set in `CLAUDE.md` on 2026-12-25 where the two disagree.

## What was wrong with #128's rules

They were right that most changes don't need UI tests. But each session had to work out by itself
which classes covered its change and type them into `ONLY=`, and the full sweep only ran before a
release, so a regression could sit unnoticed for weeks among many commits.

## The rule

| When | What |
|---|---|
| Before a commit | `scripts/run-tests.sh changed` |
| The same, when the layout differs on the iPad | `scripts/run-tests.sh changed both` |
| Before a release, and about once a week or after a batch of issues | `scripts/run-tests.sh all both`, then `unit mac`, and `ui mac` with Eric at the machine |

`changed` runs, for everything that isn't on `origin/main` yet:

- **every unit test on the iPhone**, not only related ones;
- **every unit test on the Mac** as well, if a changed file has code of its own per platform
  (`os(macOS)`, `os(iOS)`, AppKit or UIKit), or the project file changed;
- **only the UI tests that cover the changed files**, picked by the table in
  `scripts/ui-tests-for.sh`.

Documents and scripts alone run nothing. Mac UI tests are never picked, because they need Eric at
the machine.

## The table

- **Sync, storage, networking, extraction and summaries pick no UI tests**, apart from
  `ImageNotes.swift`. Their behaviour is covered by unit tests.
- **A file under `Features/`, `App/` or `Design/` without a line of its own gets a basic set:**
  launch, the way through the three panes, and a read row staying put. A new screen should get its
  own line.
- **A name that no longer exists stops the script.** `xcodebuild` would run no test for it.
- **`StoreScreenshotTests` picks nothing**, since only `scripts/store-screenshots.sh` can run it.
- `DRY=1 scripts/run-tests.sh changed` shows the choice without running anything.

## Kept from this repo's script

Pondping's script is the source for `changed`, but not for the rest. This one still defaults to
the unit tests, refuses an unknown `ONLY` name, takes the newest iOS that has simulator *devices*
rather than the newest runtime, and fails a run where every test skipped. That last one means
changing only an iPad-only class, such as `SidebarSelectionTests`, fails on the iPhone as "NOTHING
RAN". Use `changed ipad` for it.

## What it costs

A change can break a screen that isn't in its line of the table, and nobody notices until the next
full run. **A UI test that fails there and should have been picked gets added to the table.**
