# Pondscroll — Sync Behaviour

**The authoritative reference for how Pondscroll synchronises, and why.**

[`01-SyncBestPractices.md`](01-SyncBestPractices.md) is third-party material, quoted verbatim:
Alkarex (the FreshRSS maintainer) and BazQux. It is advice, some of it about servers that are
not FreshRSS. **This document is Pondscroll's own position** — what the app actually does, which
parts of that advice it follows, where it deliberately diverges, and which claims in it have been
measured against a real FreshRSS instance rather than taken on trust.

Read this first when touching anything under `Pondscroll/Sync/` or `Pondscroll/Networking/`.

Verified against FreshRSS at `rss.fizi.ca`, the dev instance at the time (now `rss.pickysysadmin.ca` — see `docs/DEV_INSTANCE.md`).
Where a fact was measured, the measurement is given.

---

## 1. What one sync does

`SyncEngine.sync()`, in order. The order is load-bearing at every step and the reasons are in
§3.

| # | Call | Parameters | Purpose |
|---|---|---|---|
| 1 | `edit-tag` | batched, ≤100 `i=` per POST | Push queued local read-state changes |
| 2 | `tag/list` | — | Categories and folders |
| 3 | `subscription/list` | — | Feeds, and their category |
| 4 | `stream/items/ids` | `s=reading-list`, `xt=read`, `n=25000`, `r=n`, **no `ot`** | The authoritative unread set |
| 5 | `stream/items/contents` | batched, 100 ids per POST | Bodies — **only for ids the store lacks** |
| 6 | *(local only)* | — | Reconcile read state in both directions |
| 7 | `stream/items/ids` | `s=…/state/com.google/read`, `n=2000`, `r=n`, `ot=now−policy` | Read backfill |
| 8 | `stream/items/contents` | batched | Backfilled bodies — again, only what's missing |
| 9 | *(local only)* | — | Prune read articles past the retention policy |

Steps 7–8 are skipped entirely when the retention policy is `never`, or when the engine has no
pruner. Step 8 does nothing in steady state — everything inside the window is already cached.

**`unread-count` is never called.** It is implemented in the client and deliberately has no
consumer: one article read and one arriving leaves the total unchanged, so using it to decide
whether to pull would lose both changes.

**Starred items are not synchronised at all.** Pondscroll has no starred feature. Alkarex's
requests 5–7 and BazQux's starred advice are therefore not applicable, not overlooked.

---

## 2. Measured facts about FreshRSS

Things the reference document gets wrong, hedges, or never establishes. Each was measured.

### `ot` **is** honoured on `stream/items/ids`

The reference never shows this. Every logged `ot` in it is on `stream/contents`; the single
logged `stream/items/ids` call carries none; and Alkarex's suggestion to use it there is hedged
— *"If you use `ot` on `reader/api/0/stream/items/ids`, **I think** it should be…"*. The read
backfill's entire date bound rests on it, so it was measured rather than assumed.

Same reading-list pull, varying only `ot` (2026-08-07, account holding 98 items crawled between
2026-08-04 and 2026-08-07):

| `ot` | ids returned |
|---|---|
| *(absent)* | 98 |
| `now − 30d` | 98 |
| `now − 1d` | 25 |
| `now − 1h` | 0 |
| `now + 1d` | 0 |

### The read stream is directly queryable

`s=user/-/state/com.google/read` returns exactly the read items and honours `ot`. Measured by
marking one article read: that stream went 0 → 1, and back to 0 with a future `ot`, while
`s=reading-list` with no `xt` stayed at 98 throughout.

This matters because **there is no `xt` for "exclude unread"** — see §4.

### The edit token does not expire

BazQux's 30-minute expiring token with an `x-reader-google-bad-token` header describes Google
Reader and BazQux, **not FreshRSS**. Measured on the dev instance:

- FreshRSS's edit token is derived from the account, not a session. Byte-identical on re-fetch
  and after a fresh `ClientLogin`. (It arrives padded with a run of `Z`s — cosmetic, but
  startling.)
- A wrong token is a **401** carrying `google-bad-token: true`. Not `x-reader-google-bad-token`,
  and not 400 or 403.
- **That header means nothing on its own.** FreshRSS attaches it to every 401, including a plain
  `GET` with no `Authorization` header. Do not build a check that keys off it alone.
- FreshRSS does not enforce the token — `edit-tag` with `T` missing or empty returns 200 and
  applies the mutation. Pondscroll still sends it, because other GReader servers do enforce it.

**This is the precedent that justifies measuring anything else the document asserts.** It was
found in Chunk 3; the `ot` measurement above exists because of it.

### `edit-tag` can apply partially and still answer `200 OK`

Observed once, restoring the dev account: one POST carrying ten `i=` parameters came back `OK`
having applied nine. The tenth took effect when retried alone.

Not pinned by a test (it was observed outside the app), but it is why **the push half must never
be trusted on the strength of its status alone**. The id-diff absorbs this by design: the next
pull's reconciliation sees the server's actual state and re-applies the difference. That is a
standing argument against ever "optimising" reconciliation into trusting the push.

### Before 1.31.1, paging ids could skip an article

A continuation is the last id of the previous page, and FreshRSS fetches from that id
inclusive, then drops the first row as already sent. Up to 1.31.0 it dropped that row without
checking it. If the boundary article had been read in the meantime, on another device say, it
was no longer in the `xt=read` stream, so the row dropped was the next unread article instead.
1.31.1 only drops the row when its id matches the continuation (FreshRSS #9727). This comes from
reading `greader.php` in both versions; it was not reproduced.

Only an account with more than one page of unread (1000) can hit it. The skipped id looks read
by absence, so the article is marked read locally, and the next complete pull puts it back
through unread-by-presence. That is one more reason rule 5 in §3 reconciles both ways. There is
no client workaround, and none is needed.

### Units and shapes that bite

- **`mark-all-as-read` takes `ts` in nanoseconds**, while `newestItemTimestampUsec` elsewhere in
  the API is microseconds. Getting it wrong is a silent no-op.
- **`n` caps at 1000.** Asking for more silently returns 1000. Hence paging.
- **Ids come back in two forms.** `stream/items/ids` returns decimal, `stream/items/contents`
  returns long (`tag:google.com,2005:reader/item/…`). Everything is normalised to long form at
  the client boundary; a store keyed on the decimal form would see every article as new on every
  sync.
- **Bodies are in `summary`, never `content`,** on FreshRSS. `ItemDTO` prefers `content` and
  falls back, so both work — do not "simplify" it to read one.
- **Read state travels in `categories`,** not as a boolean.
- **Category names are never pre-escaped.** `URLComponents.queryItems` cannot be used: `&` is
  legal in a query so it passes through unescaped and splits `Category&3` in half.

---

## 3. Rules that must not be broken

Each of these has a test. Breaking one causes silent data loss, which is why they are listed
together.

1. **Never send `ot` on the unread pull.** BazQux's objections are all correct and all apply: an
   `ot`-bounded unread pull misses a newly subscribed feed's back catalogue, an article
   re-marked unread at any age, and anything a server-side filter moved back into the unread
   set. The unread pull is the app's correctness guarantee. It is bounded by `n` alone.
2. **Push before pull.** The pull overwrites local read state, so an unpushed local change would
   be silently discarded in the other order.
3. **Categories before feeds.** Both are replace-not-merge; the other order leaves every feed
   pointing at a category that was just deleted.
4. **A truncated unread pull marks nothing read by absence.** With `r=n` the ids past the ceiling
   are the *oldest* unread, so reading their absence as "read on the server" would mark read
   everything the user has not got to yet. The presence half still runs.
5. **Reconcile in both directions.** Read-by-absence *and* unread-by-presence. Without the
   second, an article marked unread on another device never comes back: it is already cached, so
   no body fetch touches it, and `upsert` would not change read state if one did.
6. **`upsert` never touches read state on a cached article.** A content fetch can carry a server
   view that predates a local tap. Read state moves through `setRead` only.
7. **Only the sync engine calls `ArticleStore.setRead`.** UI changes go through
   `PendingOperationQueue`, which writes locally *and* queues the push. This is the first thing
   to check if read state ever starts reverting.
8. **Retention measures `readAt`; everything else measures `crawledAt`.** `publishedAt` is
   display-only, always — feeds date posts months into the past or the future.
9. **The drain stops at the first failure rather than skipping past it.** Mark-all-as-read
   followed by un-reading one article means something different from the reverse, and the server
   cannot reconstruct the intent.
10. **Read-by-absence reports, it does not ask.** A user marking a scope read gets a
   destructive-role confirmation naming the count; `reconcile` performs the same bulk transition
   with no prompt and no cap, because a sync is reporting a read that already happened on another
   device rather than issuing one. The count is surfaced instead: `report.markedRead` becomes a
   `SyncState.notice` past `SyncState.markedReadNoticeThreshold`, so a sync that marks 400 read
   does not look like a sync that marks none (#54).

---

## 4. The read backfill

Added in issue #12, and the newest part of the sync. It overturns Chunk 5's "no backfill, ever",
which was argued on a 30-day retention cap that the `Always` option removed.

### It queries the read stream, not `reading-list` unfiltered

**There is no `xt` for "exclude unread".** The unfiltered form lists every unread id as well, and
`r=n` puts the newest first — so unread ids consume `maxReadBackfillIDs` before a single read id
is reached. An account with a backlog larger than the budget would backfill **nothing**, and the
larger the backlog the more completely it would fail.

`s=user/-/state/com.google/read` spends the whole budget on read items. This was a real bug,
shipped and then fixed; the dev account's 98 unread against a 2000 budget was too small to
expose it. Pinned by `backfillBudgetIsNotSharedWithUnreadIDs`.

### The retention policy is the backfill depth — one value, not two

The GReader API carries **no read timestamp**. An article arriving already read has to be stamped
with something, and only `crawlTimeMsec` is available.

Stamping `.now` — which `DTOMapping` originally did — makes the backfill and the prune fight
forever:

1. Retention is a week. A backfilled article is stamped "read: today".
2. A week later it ages out and is deleted.
3. The next sync sees it missing, re-fetches it, and stamps it "today" again.

Stamping the **crawl date** puts both halves on one clock, so they agree about which articles
belong and the store settles. That is also why the depth cannot be a separate setting: whichever
of the two windows were smaller would saw the other off at every sync. `SyncEngine` reads the
window from `CachePruner.currentPolicy` rather than holding a second copy.

Consequence worth knowing: for an article that sat in a feed for two months before being read,
Pondscroll thinks it was read two months ago and may drop it sooner than expected. That is an API
limitation, not a design choice.

### Placement: after `reconcile`, before `prune`

- **After reconcile**, because reconcile marks read-by-absence and would stamp `readAt = .now` on
  the ids it saw. `setRead`'s `isRead != isRead` guard preserves the crawl date — but only for a
  row already in the store.
- **Before prune**, so a backfill that has drifted outside the window is cleared in the same sync
  rather than lingering a cycle.

### Failures are swallowed

Into `SyncReport.backfillFailure`. It fills a convenience view, and everything correctness
depends on is committed before it runs. A server that rejects `ot` must not cost the user their
sync.

---

## 5. Deliberate divergences from the guidance

Both were reviewed and kept. Do not "fix" either without reading the reasoning.

### The backfill runs on every sync

> Alkarex: read articles "should be fetched only when refreshing from the *all articles* view and
> not when in the *unread articles* view".

Pondscroll's sync is global and does not know Pane 2's filter. Wiring that in would make a sync's
request shape depend on which screen the user is looking at, which is worse than the cost.

The cost is **one `stream/items/ids` call per sync** — the endpoint the same document calls cheap
("Longer list of ... IDs"), as against `stream/contents`, which it calls expensive and which the
backfill only reaches for genuinely missing bodies. Steady state is one ids request and zero
content requests, pinned by the live convergence test at `0 backfilled, 0 fetched` on a second
pass.

### The `ot` value is `now − policy`

> Alkarex, two different suggestions: the time of the oldest entry in the local database; or the
> time of the last sync that included read articles.

Both are incremental and depend on remembered state. `now − policy` is **stateless**: every sync
converges on the same target set — "server read items crawled inside the policy" — so a gap left
by a failed or skipped sync heals on the next one instead of persisting. It also matches what the
setting means, which is a window, not a bookmark.

---

## 6. Ceilings

| Constant | Value | Why |
|---|---|---|
| `GReaderClient.defaultPageSize` | 1000 | FreshRSS's own `n` cap |
| `GReaderClient.maxUnreadIDs` | 25 000 | BazQux's recommendation. An account can hold a million unread; paging all of them spends battery to no purpose. `r=n` keeps the newest, which is what makes truncation tolerable |
| `GReaderClient.maxReadBackfillIDs` | 2 000 | Far below the unread ceiling on purpose: this is a convenience fetch, so it gets a budget rather than a best effort. It is also the *only* bound when the policy is `always` |
| `SyncEngine.contentBatchSize` | 100 | Keeps the POST body inside any proxy's limits; also bounds memory on a first sync and means a failure halfway through keeps the batches before it |
| `GReaderClient.maxResponseBytes` | 32 MB | The most a list may send (#135). Over it the call throws and sync stops, because a cut-off list would look like articles read or feeds removed |
| `GReaderClient.maxContentsResponseBytes` | 256 MB | The same for one batch of article bodies |

---

## 7. Testing the sync

- **`PondscrollTests` is not parallelizable in the shared scheme.** Xcode's workers run the same
  test in more than one host process and the live suites mutate one shared account — two workers
  toggling the same article race each other.
- **The live suites gate on `.env.local`** at the repo root, found via `#filePath`. A clone
  without it skips rather than fails. Real environment variables win over the file.
- **A live test that mutates the account must `await` its restore.** `defer` cannot await, and a
  detached `Task` spawned from one races the test process's exit. The run that happens to win
  says nothing about the next, and the cost of losing is an article left read on the shared
  account.
- **A live test can pass while exercising nothing.** `SyncLiveTests.Rig` built its engine with no
  pruner, so no policy, so the backfill never ran — and the test passed. Its printed
  `backfilled bodies: 0` is the only thing that gave it away. Assert on counts, and print them.
- **The dev account has an empty read set**, so a backfill test has to *create* the state it
  looks for. `backfillRecoversAReadArticle` marks one article read, confirms a store without a
  policy cannot see it, then confirms a store with one recovers it.
- **Always re-check the account afterwards.** `unread-count` on `reading-list`; the baseline is
  98 as of 2026-08-07.

---

## 8. Where else to look

| Question | File |
|---|---|
| The third-party advice, verbatim | [`01-SyncBestPractices.md`](01-SyncBestPractices.md) |
| Why a decision was made, and what is still owed | [`../notes/02-implementationPlan.md`](../notes/02-implementationPlan.md) — Chunk 3, Chunk 5, Issue 12 |
| What happened when it was built | [`../notes/progress.md`](../notes/progress.md) — same sections |
| Dev instance and credentials | `../DEV_INSTANCE.md` (untracked) |
