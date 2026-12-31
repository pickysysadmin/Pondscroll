# The hostile-server rule

Written 2026-12-31 (#135). Adapted from Pondping, whose own rule is in its
`docs/notes/33-hostile-servers.md`, with the paging from note 75 and the origin type from 78.

## The rule

Everything a server, feed or web page sends is input someone else chose: its size, its numbers,
its addresses, and how many of a thing there are. Code that takes any of it:

- **reads with a limit.** `BoundedResponse.data` counts as the body arrives and stops;
- **converts numbers with a check.** `Int(_: Double)` and `Duration.seconds(_: Double)` crash on
  NaN and on anything out of range. That goes for numbers from iCloud too;
- **loads rows with a limit**, or in pages with `ModelContext.forEachPage`;
- **asks `WebOrigin` whether two addresses are the same place**, and never compares a host or
  reads a port itself;
- **uses `URLSession.keepingNothing`**, never `.shared`.

Three greps check it before anything boots, on every `unit`, `fast`, `all` and `changed` run:
`scripts/check-network-rules.sh`, `check-fetch-rules.sh` and `check-origin-rules.sh`. A line with
a reason to break the rule says so on the line above, with `// network-rule:`, `// fetch-rule:` or
`// origin-rule:`. The reason has to be true every time. If you can't write one, fix the line.

## Limits on sync answers

| Answer | Limit | Largest real one |
|---|---|---|
| Lists: ids, feeds, folders | 32 MB | 1,000 ids are about 60 KB |
| A batch of 100 articles | 256 MB | a few MB each, if their images are inside the text |
| Sign-in and edit token | 1 MB | a line or two |

**Going over one throws `GReaderError.responseTooLarge`, and nothing of the answer is used.** Sync
reads meaning into what's *missing* from a list (read-by-absence, removed feeds), so a cut-off list
that looked complete would lose data. The limits are far above real answers for the same reason: an
article batch over the limit stops sync until the server's answer changes.

## Redirects

`SECURITY.md` promises HTTPS with no opt-out, but only the first address was checked, and the
system allows plain http to a host on the local network. Now:

- a sync request, or one to a full-text service, isn't followed to anything but `https`;
- **a sign-in is followed only within the server's own origin**, because a 307 or 308 sends the
  password again. This changes what #47 left alone on purpose. A server that has moved fails at
  sign-in with "the server tried to send Pondscroll to …", where before it failed on the next
  request, since the system drops the `Authorization` header on every redirect. Eric confirmed
  this on 2026-12-31.

## Sessions

Every request used `URLSession.shared`, which keeps cookies between articles and has a cache on
disk. `keepingNothing` has no cookies, cache or credential store. Each launch also clears what
older builds left in the shared ones.

**An article page still gets cookies, for that one fetch.** Some publishers set a cookie and
redirect until it comes back. `withOwnCookies` makes a store in memory that goes when the fetch
ends.

**The session also sends `Sec-GPC: 1`** (#136). Only the reader's web view did, though
`SECURITY.md` promises it on every request. It's on the session and not on each request, so a new
one can't miss it. FreshRSS and a full-text service get it too, which does no harm.

## Decided along the way

- `BoundedResponse` reads in chunks through a delegate. It read byte by byte, which is fine for one
  page but slow for sync's larger answers in a debug build.
- A search goes through articles 500 at a time and stops when it has enough. It used to load every
  article in the selection, bodies included. The grep didn't find that one: a limit was set, but
  only when there was no search.
- A service key's saved host keeps its old spelling (`ServiceKeyHost`), or saved keys would stop
  matching. `WebOrigin` only decides whether the address is readable at all.
- A stored number no version could have written is ignored, not clamped. For the retention
  setting, clamping could have meant deleting articles.

## Different from Pondping's checks

- The network check also looks for `Int(….rounded(…))`.
- The check on its notification extension is gone, because Pondscroll has none.
- The origin check ignores `"sidebar.host"`, an accessibility identifier.
- Feed and folder fetches have a reason, not a limit: the store holds no more of them than one
  bounded list did.

## What the greps can't see

A call split over several lines, a conversion that doesn't round first, a host kept under another
name, whether a limit is sensible, or a limit set on only some paths. `HostileServerTests` covers
the limits, redirects, sessions and numbers there are now. New code needs its own test.
