# Pondscroll — Design & Planning Docs

Project artifacts that ship with the source but never with the app.

Nothing here is referenced by `Pondscroll.xcodeproj`. The Xcode project uses
file-system synchronized groups, which auto-add anything inside `Pondscroll/`
to the app target — so design artifacts live here at the repo root instead.

## Layout

| Path | Contents |
|------|----------|
| `docs/notes/` | Requirements, idea dumps, feature specs, decisions, the implementation plan |
| `docs/screenshots/` | Reference screenshots, mockups, inspiration |

## Conventions

- Markdown for everything textual. Reference images relatively: `![](../screenshots/foo.png)`
- Prefix screenshots with a topic and date: `feed-layout-2026-08-04.png`
- Requirements go in `notes/`; keep one file per topic rather than one growing file.
