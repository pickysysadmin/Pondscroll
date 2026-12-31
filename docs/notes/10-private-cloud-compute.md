# Private Cloud Compute summaries

Written 2026-12-31 (#76), for 1.0.3.

Summaries come from the on-device model, which fits about 28,000 characters. Private Cloud
Compute (PCC) is Apple's larger model on Apple's own servers, with four times the window. It
sends the article off the device, so **it's off until the reader turns it on** (Eric,
2026-12-31).

## What the reader chooses

Settings > Summaries > Summarize With (`SummaryPreference`):

| Choice | What's sent to Apple |
|---|---|
| This Device Only (the default) | Nothing. PCC isn't even asked whether it's available |
| Private Cloud for Long Articles | Only an article the on-device model can't fit |
| Private Cloud First | Every article summarized. The device takes over when PCC can't be reached or the daily limit is used up |

- **Per device, never synced.** It's consent to send something off this device.
- **Read at each use.** `ArticleSummaryModel.permittedCloud` is the only way to the PCC
  summarizer, and checks the setting every time, so turning it off counts for the article
  already open and for a hand-over about to happen.
- **Refusals and unsupported languages never move an article from one model to the other.**
- If the on-device model is missing, "for Long Articles" hides the button. Sending every
  article instead isn't what that choice says.
- The sheet says which model wrote a summary, from `Article.aiSummaryEngine`.
- There's no "use PCC" button on the too-long message, to keep the iPhone's bar uncluttered
  (Eric, 2026-09-23).

## What Apple's API does

- **Creating `PrivateCloudComputeLanguageModel` contacts Apple** to check that the app may use
  it. So it's a lazy property that nothing touches while the setting is off, and Settings asks
  the *on-device* model whether the hardware is eligible.
- **`availability` says `.available` without the entitlement**, and the first request then
  crashes the app. Nothing at runtime can tell, hence the build flag.
- It has no tokenizer. The on-device model's count is used, or the estimate from the length.
- The daily limit is Apple's, per person, and higher with iCloud+. **`quotaUsage` isn't checked
  first.** On macOS 27.3 (2026-12-31) it changed to `limitReached` within 5 seconds of creating
  the model, and the request sent straight after was answered normally. Apple refuses a request
  that's really over, and that error is handled. Apple's upgrade sheet
  (`limitIncreaseSuggestion`) isn't offered.
- Access ends 6 months after the app passes 2 million first downloads, or after leaving the
  Small Business Program.

## Switching it on

Set both on the app target, or neither (`scripts/check-decisions.sh` checks):

- `com.apple.developer.private-cloud-compute` in `Pondscroll.entitlements`
- `PONDSCROLL_PCC` in `SWIFT_ACTIVE_COMPILATION_CONDITIONS`

The capability has to be enabled on the App ID in the developer account first. Without that,
signing failed with "Entitlement com.apple.developer.private-cloud-compute not found and could
not be included in profile" (2026-12-31, after Apple had granted it to the account).

## The cache

`aiSummaryEngine` is a new attribute, so the store went to `PondscrollSchemaV2`, with
`PondscrollSchemaV1` frozen as 1.0 to 1.0.2 wrote it. `SchemaMigrationTests` opens a file that
1.0.2's own models wrote.

## Policy, website and App Store

| What | Change | When |
|---|---|---|
| Privacy policy | Yes. It says articles are never sent anywhere, and promises an update before a version with PCC ships | Just before 1.0.3 is released |
| Website home and support pages | Yes. Both say summaries only run on the device | With 1.0.3 |
| App Store description, promotional text and review notes | Yes. `docs/appstore/listing.md` has the 1.0.3 text | With the 1.0.3 submission |
| App Store privacy label | **No. It stays Data Not Collected** | |
| Privacy manifest | No, for the same reason | |

Why the label stays: Apple counts data as collected when it's sent off the device in a way that
lets *the developer or their partners* access it for longer than it takes to answer the request
([App privacy details](https://developer.apple.com/app-store/app-privacy-details/), read
2026-12-31). Eric never receives any of this, and Apple says PCC keeps nothing. The same page says
developers don't disclose data collected by Apple. It doesn't mention PCC by name, so this is a
reading of the definition, not a ruling.

## State on 2026-12-31

Switched on. Eric enabled the capability on the App ID, and the Mac and iOS builds both sign
with it.

- **Real summaries worked on the Mac** (macOS 27.3, a development build), through
  `PrivateCloudSummarizer` with made-up text: 181 characters in under a second, and 79,625
  characters (22,935 tokens, three times what fits on the device) in 11 seconds. So the Mac
  is covered, and a build run from Xcode can use it. Apple's page says neither.
- **Tests:** `scripts/run-tests.sh changed` with it switched on: unit 913 passed on iPhone and
  913 on the Mac; UI on iPhone, 41 passed and 3 skipped.
- **Still to do before release:** the same on an iPhone or iPad, and from TestFlight. Choose each
  setting in turn, summarize a short and a long article, and try Private Cloud First in
  Airplane Mode, which should fall back to the device.
- **Website text** is on the branch `app-76-private-cloud-compute` of Pondscroll-Website. Merge it
  just before 1.0.3 is released, and set the policy's Effective date to that day.
