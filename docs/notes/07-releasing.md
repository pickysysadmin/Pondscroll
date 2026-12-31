# Releasing Pondscroll

Written 2026-12-31 (#133), gathered from the 1.0, 1.0.1 and 1.0.2 sections of
[progress.md](progress.md), which have the detail of each release. Each release's milestone
on Forgejo has the checklist for that version.

## Steps

1. Set `MARKETING_VERSION`. `CURRENT_PROJECT_VERSION` was bumped after the last upload, so it
   should already be a build number nobody has used.
2. Run the full sweep: `scripts/run-tests.sh all both`, then `unit mac`, and `ui mac` with
   Eric at the Mac.
3. Retake the store screenshots if the UI changed, then run
   `scripts/store-screenshots.sh reset` so App Review gets a clean account.
4. Archive each platform with `xcodebuild archive -scheme Pondscroll -configuration Release
   -destination 'generic/platform=iOS'` (then `macOS`) and `-allowProvisioningUpdates`.
   Upload with `xcodebuild -exportArchive` and an ExportOptions plist of `method`
   `app-store-connect`, `destination` `upload`, team `8WB2PKB5YF`, automatic signing and
   `uploadSymbols`. Archive from a clean checkout of a commit that's on `main`.
5. **Tag the commit that was archived**, straight after the upload:

   ```
   git tag -a v1.0.3 <commit> -m "Pondscroll 1.0.3 (build 4)"
   git push origin v1.0.3
   ```

   Push the tag by name, not with `--tags`, which would publish every other local tag too.
6. Bump `CURRENT_PROJECT_VERSION`, because the uploaded build number is used up.
7. Eric submits in App Store Connect. Close the milestone once it's approved.

## Tags

Tags are annotated, named `v` and the version, with the same message form as Pondping's. They
mark the exact source of an App Store build, so a crash report or a bug in a shipped version
can be read against the right code.

| Tag | Commit | Build | Platforms |
|-----|--------|-------|-----------|
| `v1.0` | `91944f6` | 1 | iOS and macOS |
| `v1.0.1` | `a04eb23` | 2 | macOS only |
| `v1.0.2` | `6417a5d` | 3 | iOS and macOS |

These three were added on 2026-12-31, long after the uploads. Each commit was checked against
its section in `progress.md` and the version settings in the project file at that commit.
