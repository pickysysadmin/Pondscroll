# Pondscroll — Design & Planning Docs

Project artifacts that ship with the source but never with the app.

Nothing here is referenced by `Pondscroll.xcodeproj`. The Xcode project uses
file-system synchronized groups, which auto-add anything inside `Pondscroll/`
to the app target — so design artifacts live here at the repo root instead.

## Layout

| Path | Contents |
|------|----------|
| `docs/notes/` | Requirements, idea dumps, feature specs, decisions, the implementation plan |
| `docs/references/` | Reference material for behaviour the code has to get right |
| `docs/screenshots/` | Reference screenshots, mockups, inspiration |
| `docs/appstore/` | App Store listing copy, review notes, and the store screenshots |

### `docs/references/`

| File | Contents |
|------|----------|
| `01-SyncBestPractices.md` | Third-party advice, quoted verbatim — Alkarex (FreshRSS) and BazQux. Some of it describes servers that are not FreshRSS |
| `02-PondscrollSyncBehaviour.md` | **Pondscroll's own position, and the authoritative one.** Every request the app makes and why, the rules that cause silent data loss if broken, measured FreshRSS behaviour where the third-party advice is wrong or silent, and the two places we deliberately diverge from it |

**Read `02` before touching `Pondscroll/Sync/` or `Pondscroll/Networking/`.** Read `01` only for
the raw source material behind it.

## Conventions

- Markdown for everything textual. Reference images relatively: `![](../screenshots/foo.png)`
- Prefix screenshots with a topic and date: `feed-layout-2026-08-04.png`
- Requirements go in `notes/`; keep one file per topic rather than one growing file.
