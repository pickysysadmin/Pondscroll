# Working rules shared with Pondping and Pondcast

Written 2026-12-31 (#130). Pondscroll is the oldest of the three apps, and Pondping and
Pondcast had picked up better habits since. Eric compared them and approved bringing them
back here. The rules themselves are in `CLAUDE.md`; this is why they're there.

## Settled decisions

Reading old notes was already the custom, but nothing said what to do when a change would
undo one. Now a session searches first, and stops to ask before reversing a decision.

- **The Forgejo issue counts as a note.** Many issues from #59 on were written up only in
  their own comments, so a search of `docs/notes/` alone misses them.
- **A fix comes with a test that fails without it.** A note only helps a session that reads
  it. A test doesn't need reading.

## Commit, push and close without asking

Approved by Eric on 2026-12-31, on the same terms as Pondping. The cost is that nobody looks
at a change before it's pushed, so the tests have to be green first and each issue is one
commit, which can be reverted on its own. Force pushes, history rewrites, deleting branches
and anything on GitHub still need asking.

## The GitHub mirror

Checked on 2026-12-31 with `gt api repos/eric/Pondscroll/push_mirrors`: one push mirror, to
`github.com/pickysysadmin/Pondscroll`, on every commit and every 8 hours, with
`branch_filter` set to `main`.

- So **`main` is public within moments of a push**, and a commit that fixes a hole describes
  it to everyone while the App Store still serves the old version. Security fixes wait on a
  `security/<issue>` branch until the release is out.
- The filter is what keeps those branches private. SECURITY.md promises fixes are worked on
  in private, so changing the filter would break that promise.
- `CONTRIBUTING.md` was right about outside pull requests: they're merged here, and GitHub
  marks them as merged once the mirror pushes the same commits. That only works if the
  commits keep their hashes, so merge them unchanged, not squashed or rebased.

## One note per topic

Since #132, on 2026-12-31. `progress.md` had grown past 3,600 lines, and finding what applied
to a change meant searching all of it. New notes go in a file per topic, listed in
`docs/README.md`, as in Pondping. `progress.md` stays whole: code comments, tests and issues
point at it, and splitting it would break those for no gain.
