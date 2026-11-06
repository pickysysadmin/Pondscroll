# Tip Jar — Design, Constraints, and the Switch-On Checklist

**Status as of 2026-09-08:** specified, not written. Blocked on the same paid
Apple Developer Program membership as `03-iCloudImplementation.md`, plus one
thing that note does not need — a signed Paid Applications Agreement.

Issue #64. This note is the answer to "give me your thoughts before
implementing", written down so it does not have to be re-derived.

Unlike iCloud, **this one can be written, tested and merged before the
membership exists**, and it will switch itself on with no code change and no app
update on the day the products go live. §7 is how; §6 is why that works.

---

## 1. What it is

A **Support Pondscroll** section in Settings holding a short ladder of one-tap
tips. Apple takes its cut, the rest covers the yearly developer fee. Nothing in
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

A `Section` in `SettingsView`, slotted **immediately above `aboutSection`**.
That position is deliberate: `aboutSection` is documented as last on purpose
because it is the one read-only section, and the tip rows are its natural
neighbour — the two sections a curious person scrolls to the bottom to find.

Header text, close to #64's own words:

> Pondscroll is free and always will be. If it's useful to you, a tip helps
> cover the yearly fee Apple charges to keep it on the store. Nothing in the
> app is locked behind it.

That last sentence does three jobs: it is true, it tells a reviewer this is not
disguised feature gating, and it removes the "am I buying something" question
before it is asked.

**Rows** are the localized display name and `displayPrice`, one tap each. A row
in flight disables itself and shows progress; the others stay live but the
store refuses concurrent purchases.

**After a successful tip:** a quiet inline thank-you in the section, and that is
all. No confetti, no alert to dismiss, no receipt.

**No nagging, anywhere.** No prompt after N articles read, no badge on the gear,
no launch-count trigger, no reminder if a previous tip was declined. The section
exists for someone who went looking for it. Given how the app is positioned, a
tip jar that chases people would cost more goodwill than the fee is worth.

**Tipped state stays device-local.** It does not go through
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

1. **Loading.** `Product.products(for:)` at first appearance of the section,
   not at launch — nothing should hit StoreKit on a cold start that is already
   doing a sync.
2. **Purchasing.** `product.purchase()`, then verify the result: a
   `VerificationResult` that fails verification is discarded, not finished and
   not thanked for.
3. **The updates listener.** A `Task` iterating `Transaction.updates`, started
   when the store is created and **not** when the section appears. This is what
   catches a purchase that completed while the app was backgrounded, or one
   interrupted by an Ask-to-Buy approval that arrives days later.
4. **Finishing.** Every verified transaction gets `finish()` called on it, from
   both the purchase path and the listener path. A consumable that is never
   finished is re-delivered on every launch until it is.

StoreKit 2 verifies transactions locally. There is no server, no receipt
validation endpoint, and nothing to add to `Networking/`.

### 5.3 The Settings section

Reads the store, renders §4. It is the only file in `Features/Settings/` that
changes.

### 5.4 Where the store hangs

`AppEnvironment`, as `let tips: any TipStoring`, constructed unconditionally.
Under `isUITesting` it gets the fake, the way the rest of the fixture already
works — UI tests must never reach real StoreKit, and `uiTestingArgument` is the
existing switch for that.

---

## 6. How "off" is implemented — and why there is no `PONDSCROLL_TIPS` flag

`03-iCloudImplementation.md` needed a compile-time flag because an entitlement
the app does not hold is a build-and-sign failure, not a runtime nil. StoreKit
is different, and the difference is the whole reason this feature can ship
early:

**`Product.products(for:)` returns an empty array when the identifiers do not
exist on the store.** Not an error, not a crash — an empty array.

So the contract is: **the section renders nothing when the product array is
empty.** Not a placeholder, not an error message, not a greyed-out row. The
`Section` itself is absent from the `Form`.

Which means the feature can be merged and shipped now, invisible in production,
and appears on its own the day the products are approved in App Store Connect —
with no code change and no app update. A user on an old build gets the tip jar
the moment the products go live.

A compile-time flag would actively cost that property. Do not add one.

The same contract covers the failure cases that will happen in production
anyway: offline at the moment Settings opens, a storefront where the products
are not available, a StoreKit outage. All of them render as "no section", which
is the right answer for all of them.

---

## 7. Pre-staging without the membership

Everything in §5 can be written, run and tested now. The tool is Xcode's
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

**Not inside `Pondscroll/`.** As `docs/README.md` records, the project uses
file-system synchronized groups: anything under `Pondscroll/` is added to the
app target automatically, and a `.storekit` file has no business in a shipping
bundle. Put it at the repo root as `Pondscroll.storekit`. Schemes reference it
by path, so target membership is irrelevant to it working.

### 7.2 The IDs written now are the IDs typed in later

The five identifiers in §3 are the contract between the local file and App Store
Connect. They must match exactly, and after the first product is approved they
can never be changed — a product ID is permanent, and a typo means a dead
product ID burned for the life of the account. Check them against §3 twice
before the first one is created.

### 7.3 What genuinely cannot be done yet

- Creating the products in App Store Connect
- Sandbox tester accounts, and TestFlight against real StoreKit
- Small Business Program enrolment
- Real localized prices per storefront
- Any actual money moving

None of it changes a line of app code.

---

## 8. Tests

Three layers, matching how the rest of the repo is tested:

**Unit, against a fake `TipStoring`.** Ladder order, the empty-array contract
(§6) renders no section, a failed verification produces no thank-you, a
cancelled purchase leaves no state behind.

**Unit, against `SKTestSession`.** The real `TipStore` against a real local
StoreKit: purchase succeeds and the transaction is finished; a declined purchase
finishes nothing; an interrupted purchase delivered later through
`Transaction.updates` is finished by the listener. `SKTestSession` can force
each of these, which is the only practical way to test the interrupted path.

Per the standing constraint, the unit suite runs **serially** — `SKTestSession`
manipulates process-wide StoreKit state and will race exactly as
`StubURLProtocol` does if it is run in parallel.

**UI, against the fake only.** The section appears, a row taps through to the
thank-you. UI tests must never touch real StoreKit; `isUITesting` guarantees the
fake (§5.4). Two workers maximum, pre-booted, as always.

---

## 9. The switch-on checklist

When the Apple Developer Program membership exists:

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
   Settings section from §4. Reviewers reject IAPs whose screenshot does not
   show the purchase point.

5. **Submit them with a build.** The first submission of an IAP must accompany
   an app binary; later ones can go on their own.

6. **Delete nothing.** No code changes. `Pondscroll.storekit` stays in the repo
   for local development, and the scheme's StoreKit Configuration setting is
   what selects it — leave it set for Debug, unset for Release.

7. **Verify with a sandbox account** on a real device before release. The
   Simulator and `.storekit` file never exercise Apple's real purchase
   infrastructure; the sandbox is the first place a wrong product ID shows up.

---

## 10. Gotchas worth knowing before starting

**The listener must outlive the view.** Starting `Transaction.updates` when the
Settings section appears means an interrupted purchase is only ever collected if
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
Settings is the `Settings` scene on ⌘, rather than a sheet. The section has to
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
doing its job. The code compiles, ships, and renders no section, exactly as it
would offline. Nothing has to be removed, and this note stays accurate.
