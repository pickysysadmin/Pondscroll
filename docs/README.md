# Pondscroll — Design & Planning Docs

Project artifacts that ship with the source but never with the app.

Nothing here is referenced by `Pondscroll.xcodeproj`. The Xcode project uses
file-system synchronized groups, which auto-add anything inside `Pondscroll/`
to the app target — so design artifacts live here at the repo root instead.

The threat model is at the repo root, in [`THREAT-MODEL.md`](../THREAT-MODEL.md), next to the
public security policy.

## Layout

| Path | Contents |
|------|----------|
| `docs/notes/` | Requirements, idea dumps, feature specs, decisions, the implementation plan |
| `docs/references/` | Reference material for behaviour the code has to get right |
| `docs/screenshots/` | Reference screenshots, mockups, inspiration |
| `docs/appstore/` | App Store listing copy, review notes, and the store screenshots |

### `docs/notes/`

| File | Contents |
|------|----------|
| `01-startingPlace.md` | Eric's original brief: why Pondscroll exists and what it should do |
| `02-implementationPlan.md` | The plan for 1.0: the architecture and the eleven chunks it was built in. History now, but the reasons still hold |
| `03-iCloudImplementation.md` | iCloud sync of settings, the account and API keys (#63): what syncs, the decisions, and the two-device checks |
| `04-tipJar.md` | The tip jar (#64): design, StoreKit constraints and the switch-on checklist |
| `05-working-rules.md` | The practices brought back from Pondping and Pondcast (#130): settled decisions, standing approval to commit and push, what the GitHub mirror makes public, and one note per topic (#132) |
| `06-tests-before-a-commit.md` | `scripts/run-tests.sh changed` and `scripts/ui-tests-for.sh` (#131): what they pick and why, and when the full sweep runs |
| `07-releasing.md` | The release steps, from version bump to tag, and the tags of past releases (#133) |
| `08-hostile-servers.md` | The hostile-server rule (#135): limits on everything a server sends, one session that keeps nothing, redirects, one origin comparison, and the three checks that enforce it |
| `09-threat-model-and-decision-checks.md` | The two checks that keep THREAT-MODEL.md and the settled decisions true (#137), and how to tag a test |
| `10-private-cloud-compute.md` | Private Cloud Compute summaries (#76): the setting, which articles are sent, the entitlement and build flag, the store migration, and what changes in the privacy policy, website and listing |
| `progress.md` | **Closed.** What was built, fixed, decided and ruled out up to 2026-12-31, newest last. Still worth searching before changing anything it covers |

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
- Notes go in `notes/`, one file per topic, numbered in order. Add a row to the table above
  in the same commit. A later change to the same topic updates its note rather than adding
  another.
