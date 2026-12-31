# Checks on the threat model and settled decisions

Written 2026-12-31 (#137). Adapted from Pondping's `check-threat-model.sh` and
`check-decisions.sh`. Both are greps that take a few seconds at most, and
`scripts/run-tests.sh` runs them with the hostile-server checks before every run except `ui`.

## `scripts/check-threat-model.sh`

THREAT-MODEL.md says which code keeps each rule. If that code is renamed or moved, the file
sends the next audit to the wrong place. So this fails when:

- an "Enforced:" pointer names a file or symbol that isn't there;
- a rule has no test or check that fails when it's broken;
- a tag names a rule that doesn't exist.

**A tag is a comment on a line of its own:** `// THREAT-MODEL I15, I24` above a test, or
`# THREAT-MODEL I12` above a check in a script. **Tag a test only after breaking the rule and
seeing that test fail.** That was done for every tag here on 2026-12-31, in a copy of the repo. It
moved or removed six tags whose tests still passed, because another layer caught the case or the
test only covered addresses that are allowed.

Some rules are private code or WebKit's behaviour, which a unit test can't reach: the opener and
share button (I6), the main-frame check (I10), which code may use each model (I12), plain-text summaries
(I13), parts of the extraction web view (I17), where Readability.js comes from (I18), the stores a
test launch gets (I34), and how the page session is used (I36). The script checks that those lines
are still there. That's weaker than a test: it notices a line that's removed, not one that stops
working. No rule is left without either.

## `scripts/check-decisions.sh`

Decisions no unit test can see. Each names its source.

| Decision | Source |
|---|---|
| No package dependencies | CLAUDE.md, Stack |
| Minimum of 27.0, not 27.1 | CLAUDE.md, Stack |
| Mac app sandboxed, with the hardened runtime | THREAT-MODEL.md, System |
| iCloud entitlements and `PONDSCROLL_ICLOUD` set together, and no CloudKit container | note 03, #63 |
| The Private Cloud Compute entitlement and `PONDSCROLL_PCC` set together | note 10, #76 |
| No `AsyncImage`, which skips the favicon rules | THREAT-MODEL.md, I27 |
| Referrers left alone | SECURITY.md |
| No `@AppStorage` | progress.md |
| No documents or scripts in `Pondscroll/`, since they'd ship | CLAUDE.md, Stack |
| The privacy manifest matches the code and the "Data Not Collected" label | `docs/appstore/` |

**A failure is a finding.** Read the source before changing the check. If the decision changed,
Eric agreed to that first.

A decision a unit test can cover gets a test, not a line here.
