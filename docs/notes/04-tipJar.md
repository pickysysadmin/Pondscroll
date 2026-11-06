# Tip Jar — Design, Constraints, and the Switch-On Checklist

**Status as of 2026-11-05:** written and merged, invisible until the products are
live. The paid membership exists. What's left is §9, starting with the Paid
Applications Agreement. Where building it proved this note wrong, the note has
been corrected.

Issue #64. This note is the answer to "give me your thoughts before
implementing", written down so it does not have to be re-derived.

Unlike iCloud, **this one could be written, tested and merged before the
membership existed**, and it switches itself on with no code change and no app
update on the day the products go live. §7 is how; §6 is why that works.

---

## 1. What it is

A **Support Pondscroll** screen, reached from Settings, holding a short ladder of
one-tap tips. Apple takes its cut, the rest covers the yearly developer fee. Nothing in
the app is locked behind it, ever — no feature gating, no ads removed, no
"pro" tier. If tipping ever unlocks something, this note is wrong and the
feature has become something else.

The framing from #64 stands and belongs in the UI, not just in the head of the
person who wrote it: this is help with a hosting bill, not payment for
development.

---

## 2. What Apple's rules allow, and the two that shape the design

**Tips to the developer must go through In-App Purchase, as consumables.**
That is the supported, uncontroversial path. Apple's cut applies (§11).

**"Donate" is the wrong word.** Charitable donations to nonprofits are barred
from IAP and must go through an approved platform or Apple Pay — a different
rule with a different outcome. An app that says *Donate* invites a reviewer to
reach for it. **Say Tip, or Support.** This is a labelling decision with review
consequences, not a style preference.

**A custom amount is impossible.** Every IAP is a product registered in advance
at a fixed price point. There is no free-entry field, and no mechanism that
would produce one. The custom-amount item in #64 cannot be built; the fixed
ladder replaces it.

**Consumables carry three consequences**, and they drive most of §5:

- They **repeat**. The same person can tip five times. This is wanted.
- They have **no restore**, and Apple requires that none be offered. There is
  no "Restore Purchases" button in this feature. Do not add one.
- Every transaction **must be finished** or StoreKit re-delivers it on every
  launch, forever. See §5.2 — this is the piece that generates support mail
  when it is missed.

---

## 3. The ladder

Five products, mapping onto #64's amounts minus the custom one:

| Product ID | Rough US price point | Row label |
|---|---|---|
| `pondscroll.tip.small` | $0.99 | Small Tip |
| `pondscroll.tip.medium` | $4.99 | Medium Tip |
| `pondscroll.tip.large` | $9.99 | Large Tip |
| `pondscroll.tip.huge` | $19.99 | Generous Tip |
| `pondscroll.tip.yearly` | $99.99 | Cover a Year |

**Product IDs may not contain hyphens.** Apple allows alphanumerics,
underscores and periods only. Product IDs do not have to match the bundle ID
(`ca.pickysysadmin.Pondscroll`); they only have to be unique across the account.
Hence the bare `pondscroll.` prefix above, chosen when the bundle ID still had a
hyphen in it and just as valid now. Getting this wrong is discovered in App
Store Connect, months from now, after the IDs are already compiled in.

**The prices in that table are indicative and must never appear in the code.**
Prices come from Apple's price points, are set per storefront, and are
displayed with `product.displayPrice` — already localised, already in the
viewer's currency. A hardcoded "$5.00" is wrong for every user outside the
storefront it was written for, which is most of them. The developer is in
Canada; the readers are not all here.

The order of the rows is the order in `TipProduct.allCases`, not whatever order
`Product.products(for:)` returns — StoreKit does not promise to preserve it.

---

## 4. What it looks like

A **Support Pondscroll** button in Settings' About section, directly after Send
Feedback, opening its own screen as a sheet, the way Acknowledgements does. The
rows were first built as a section of Settings, and Eric moved them to their own
screen on first seeing the design.

The screen opens with text close to #64's own words:

> Pondscroll is free and always will be. If it's useful to you, a tip helps
> cover the yearly fee Apple charges to keep it on the store. Nothing in the
> app is locked behind it.

That last sentence does three jobs: it is true, it tells a reviewer this is not
disguised feature gating, and it removes the "am I buying something" question
before it is asked.

**Rows** are the localized display name and `displayPrice`, one tap each. The row
in flight shows progress, and every row is disabled until it's done.

**Other outcomes get one quiet line too:** "Waiting for approval." for Ask to Buy,
"The tip didn't go through." if the purchase throws or fails verification.
Cancelling says nothing.

**After a successful tip:** a quiet inline thank-you on the screen, and that is
all. No confetti, no alert to dismiss, no receipt.

**No nagging, anywhere.** No prompt after N articles read, no badge on the gear,
no launch-count trigger, no reminder if a previous tip was declined. The button
exists for someone who went looking for it. Given how the app is positioned, a
tip jar that chases people would cost more goodwill than the fee is worth.

**Tipped state is held in memory and nowhere else.** It does not go through
`CloudSettingsStore` and must not be added to `AppSettings.Key.synced`. It is
not a setting, and a thank-you that follows someone onto a second device reads
as tracking rather than thanks.

---

## 5. How it is built

A new `Pondscroll/Features/Support/`, alongside `Articles`, `Feeds` and
`Settings`.

### 5.1 `TipProduct.swift`

The five identifiers and their display order, one place, no other file naming a
raw product ID string.

### 5.2 `TipStore.swift`

`@Observable`, behind a `protocol TipStoring` so tests inject a fake — the same
idiom `AppEnvironment` already uses for `any CredentialStoring`,
`any ServiceKeyStoring` and `any KeyValueStoring`. It owns four things:

1. **Loading.** `Product.products(for:)` when Settings appears, not at launch —
   nothing should hit StoreKit on a cold start that is already doing a sync. The
   `.task` is on the Settings `Form`, because the screen's button only exists once
   this has found something to sell.
2. **Purchasing.** The view passes SwiftUI's `PurchaseAction` in as a closure,
   which is Apple's recommendation for SwiftUI and places the sheet by the right
   scene. A `VerificationResult` that fails verification is discarded, not
   finished and not thanked for.
3. **The updates listener.** A `Task` iterating `Transaction.updates`, started
   when the store is created and **not** when Settings appears. This is what
   catches a purchase that completed while the app was backgrounded, or one
   interrupted by an Ask-to-Buy approval that arrives days later.
4. **Finishing.** Every verified transaction gets `finish()` called on it, from
   both the purchase path and the listener path. A consumable that is never
   finished is re-delivered on every launch until it is. A refund arriving
   through the listener is finished too, with no thank-you.

StoreKit 2 verifies transactions locally. There is no server, no receipt
validation endpoint, and nothing to add to `Networking/`.

### 5.3 The screen

`SupportView.swift` reads the store and renders §4. `SettingsView` adds the button
and the sheet.

### 5.4 Where the store hangs

`AppEnvironment`, as `let tips: any TipStoring`, constructed unconditionally.
UI tests **and the unit-test host** get `FakeTipStore`, the same test the
credential store uses. Unit tests host the app, so a real store here would start
a live listener in every `AppEnvironment` the suite creates. The fake sells
nothing unless a UI test passes `-PondscrollUITestTipOffers`, so every other UI
test sees the screen a user sees before the products go live.

---

## 6. How "off" is implemented — and why there is no `PONDSCROLL_TIPS` flag

`03-iCloudImplementation.md` needed a compile-time flag because an entitlement
the app does not hold is a build-and-sign failure, not a runtime nil. StoreKit
is different, and the difference is the whole reason this feature can ship
early:

**`Product.products(for:)` returns an empty array when the identifiers do not
exist on the store.** Not an error, not a crash — an empty array. Being offline
can throw instead; `TipStore` treats that as no products too, and doesn't
remember it, so the next time Settings appears tries again.

So the contract is: **there is no way in when the product array is empty.** Not a
placeholder, not an error message, not a greyed-out row. The Support Pondscroll
button itself is absent from the `Form`.

Which means the feature can be merged and shipped now, invisible in production,
and appears on its own the day the products are approved in App Store Connect —
with no code change and no app update. A user on an old build gets the tip jar
the moment the products go live.

A compile-time flag would actively cost that property. Do not add one.

The same contract covers the failure cases that will happen in production
anyway: offline at the moment Settings opens, a storefront where the products
are not available, a StoreKit outage. All of them render as "no button", which
is the right answer for all of them.

---

## 7. Working without App Store Connect

Everything in §5 can be run and tested locally. The tool is Xcode's
**StoreKit configuration file**.

A `.storekit` file defines products, price points, localized names and
descriptions **entirely locally**. Point the scheme at it (Run → Options →
StoreKit Configuration) and StoreKit 2 resolves against that file instead of
the App Store. No App Store Connect entry, no registered product IDs, no paid
account. What works: real purchase sheets, real `Product` and `Transaction`
objects, `displayPrice` in a chosen storefront's currency, and the failure paths
— cancel, decline, Ask-to-Buy, refund — driven deliberately from the
Transaction Manager. On both iOS and macOS.

`StoreKitTest`'s `SKTestSession` does the same for the unit test target (§8), so
the tip flow gets the same coverage as everything else in the repo.

### 7.1 Where the file goes — project-specific, gets this wrong once

**`PondscrollTests/Pondscroll.storekit`, and not inside `Pondscroll/`.** As
`docs/README.md` records, the project uses file-system synchronized groups:
anything under `Pondscroll/` is added to the app target automatically, and a
`.storekit` file has no business in a shipping bundle. Under `PondscrollTests/`
it lands in the test bundle, where `SKTestSession(contentsOf:)` can read it. The
repo root wouldn't work, because the sandboxed Mac test host can't read repo
files. The scheme references the same file as
`../../PondscrollTests/Pondscroll.storekit`. That prefix was found by testing:
`../` and `container:` both load silently and leave StoreKit with no products.

### 7.2 The IDs written now are the IDs typed in later

The five identifiers in §3 are the contract between the local file and App Store
Connect. They must match exactly, and after the first product is approved they
can never be changed — a product ID is permanent, and a typo means a dead
product ID burned for the life of the account. Check them against §3 twice
before the first one is created.

### 7.3 What needs App Store Connect

- Creating the products in App Store Connect
- Sandbox tester accounts, and TestFlight against real StoreKit
- Small Business Program enrolment
- Real localized prices per storefront
- Any actual money moving

None of it changes a line of app code.

---

## 8. Tests

Three layers, matching how the rest of the repo is tested:

**Unit, `TipStore` against `SKTestSession` (`TipStoreTests`).** Ladder order, IDs
matching the `.storekit` file, unknown IDs returning empty, retry after a thrown
load, success, repeat tips, failure, cancel, failed verification, and approvals
arriving through the listener.

`SKTestSession` has limits here, all measured on the iOS 27 simulator:

- `Product.purchase()` puts up a real "Sign in to Apple Account" alert even with
  `disableDialogs` set, and the test hangs. Use `session.buyProduct`.
- `buyProduct` ignores `askToBuyEnabled` and `failTransactionsEnabled`.
- `buyProduct` and refunds never reach `Transaction.updates`.
- `Transaction.unfinished` gives inconsistent answers between sessions, so it
  can't prove a transaction was finished.
- A second purchase of a consumable is refused while the first is unfinished.

So `TipStore.init` takes the update sequence and the finish call as parameters.
Tests feed the listener real transactions from the session, and count finishes
while still really finishing. **Not covered by automated tests, so check by hand:
the real purchase sheet, real `Transaction.updates`, and refunds through the
listener.** Use Xcode's Transaction Manager, then the sandbox (§9).

Per the standing constraint, the unit suite runs **serially** — `SKTestSession`
manipulates process-wide StoreKit state.

**UI, against the fake only.** The button is absent by default, appears with
the launch argument, and opens a screen whose row taps through to the thank-you. UI tests must never touch real StoreKit; `isUITesting` guarantees the
fake (§5.4). Two workers maximum, pre-booted, as always.

---

## 9. The switch-on checklist

The membership exists, so this is what's left:

1. **Sign the Paid Applications Agreement.** Agreements, Tax, and Banking in
   App Store Connect: accept the agreement, complete the tax forms, add banking
   details. **The In-App Purchase section does not unlock until this is done**,
   and it is a slower step than paying the fee — tax and bank verification can
   take days. This, not the $99, is the real gate. Start it first.

2. **Enrol in the Small Business Program.** 15% instead of 30% (§11). The
   application is short and qualifying is automatic at this revenue. Do it the
   same week; the rate applies from enrolment forward, not retroactively.

3. **Create the five products** as **Consumable** In-App Purchases, with the
   exact identifiers from §3. Set a price point per product, write a display
   name and description for each — these are what `displayPrice` and the
   product name in the rows render, so they are user-visible copy, not
   bookkeeping.

4. **Add screenshot and review notes for each product.** Every IAP is reviewed,
   and each one needs a screenshot of where it appears in the app. That is the
   screen from §4. Reviewers reject IAPs whose screenshot does not
   show the purchase point.

5. **Submit them with a build.** The first submission of an IAP must accompany
   an app binary; later ones can go on their own.

6. **Delete nothing.** No code changes. `Pondscroll.storekit` stays in the repo
   for local development, and the scheme's StoreKit Configuration setting is
   what selects it. That setting only affects running from Xcode, so it can stay
   set: archives never use it.

7. **Verify with a sandbox account** on a real device before release. The
   Simulator and `.storekit` file never exercise Apple's real purchase
   infrastructure; the sandbox is the first place a wrong product ID shows up.

---

## 10. Gotchas worth knowing before starting

**The listener must outlive the view.** Starting `Transaction.updates` when
Settings appears means an interrupted purchase is only ever collected if
the user happens to reopen Settings. Start it with the store, at launch.

**Do not offer a restore.** Consumables cannot be restored, Apple requires that
none be offered, and a Restore button that silently does nothing is a support
burden and a review risk.

**`displayPrice`, never a literal.** Repeated from §3 because it is the single
easiest thing to get wrong in a hurry, and the failure is invisible from the
developer's own storefront.

**Product IDs are permanent.** See §7.2.

**Tips are income.** Money arriving from Apple is reportable, in Canada, on the
usual schedule. Worth a note to whoever does the taxes before the first payout,
not after.

**macOS is a real target here.** `SUPPORTED_PLATFORMS` includes `macosx`, and
Settings is the `Settings` scene on ⌘, rather than a sheet. The screen has to
be checked in both, and the purchase sheet looks quite different on the Mac.

---

## 11. The money, concretely

Apple takes **30%**, or **15%** under the Small Business Program. At 15%, the
`pondscroll.tip.yearly` product nets roughly **$85** of a $99.99 tip; at 30% it
nets about **$70**. One tip at that level does not quite cover the fee either
way, which is worth knowing before the row is labelled as though it does —
"Cover a Year" is aspirational, and that is fine, but the ladder is not a
promise.

Payouts arrive monthly, and only once the balance clears Apple's minimum
threshold. A tip jar on an app of this size should be expected to produce a
slow trickle, not a lump sum.

---

## 12. If the answer is "never pay Apple"

The feature stays invisible forever and costs nothing — that is the §6 contract
doing its job. The code compiles, ships, and shows no button, exactly as it
would offline. Nothing has to be removed, and this note stays accurate.
