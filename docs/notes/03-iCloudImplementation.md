# iCloud Sync: State, Decisions, and Checks

**Status as of 2026-11-05:** switched on for the app target and unit-tested
against fakes. Signed iOS builds provision correctly. The two-device checks in §6
are still owed, and the Mac can't sign until it is registered on the paid team.
Issue #63 has the decisions.

---

## 1. What syncs

Sync is opt-in per device, through one toggle. It exists to make a second device
easy to set up, while each device keeps whatever depends on its screen.

**iCloud Keychain** (`KeychainScope.iCloud`), end-to-end encrypted:

- The FreshRSS account: server, username and API password, as one item so they
  can't disagree.
- The FiveFilters API key, with the host it is pinned to.

**iCloud key-value store** (`AppSettings.Key.synced` is the exact list):

- FiveFilters and Mercury server addresses and on/off states
- The default full-text source
- The summarization prompt
- Words per minute

**Stays on each device:** reader and list fonts, app and icon theme, progress
indicator placement, Keep Read Items, the toggle itself, and the reading position.

**Not synced at all:** articles and read state. FreshRSS is the source of truth
for those.

Secrets never go in the key-value store, which isn't end-to-end encrypted.

---

## 2. How it behaves

**Every device keeps its own copy.** Writes go to the local store and, with the
toggle on, to iCloud as well. Reads prefer iCloud while the toggle is on. So
turning the toggle off writes nothing, and a device that loses iCloud stays signed
in with the last values it knew.

**A new device** can't reach Settings, because the sign-in sheet can't be
dismissed. The sheet has its own toggle, and polls every 5 seconds while waiting,
because Keychain items arrive with no notification. `AppEnvironment.needsAccount`
going false dismisses it.

**`AppEnvironment.reconcileCloudAccount()`** follows other devices, at launch, on
returning to the foreground, and from that polling loop:

| iCloud Keychain holds | What this device does |
|---|---|
| The same account | Nothing |
| The same account, new password | Adopts it and keeps the cache |
| A different account | Pushes unsent changes, deletes the cache, switches |
| Nothing | Pushes unsent changes, signs out, deletes the cache |
| A read error | Nothing. A locked device must not sign anyone out |

**Nothing in iCloud Keychain means the account was removed.** Turning sync on
always leaves an item there, and reads come from the device's own copy of the
keychain, so an item can't simply be late. Turning off iCloud Keychain in system
settings and choosing to delete its items looks the same, and also signs the
device out.

**Remove Account with sync on removes it everywhere**, and the confirmation says
so. Leaving it for the other devices would leave the API password in iCloud after
the user "removed" it. Other devices try to send unsent read state first, but an
offline device loses it, which the confirmation also says.

**Turning sync on with a different account in iCloud asks** which to keep
(`AccountConflict`), and sync stays off until it is answered. A same-account
password difference doesn't ask: iCloud wins.

**First-enable merge:** a value is published only if iCloud has none *and* someone
chose it. A new device can turn sync on before iCloud has delivered anything, and
publishing its defaults would overwrite another device's choices.

**Clearing a service stores empty values rather than removing the keys.** Reads
fall back to the local copy when iCloud has nothing, so removing them would leave
other devices holding the old address.

**Service key pins sync with the key**, as `kSecAttrLabel`. A synced address can't
redirect a key, because the pin has to match. `CloudBackedServiceKeyStore` copies
whole entries so a copy never arrives unpinned.

---

## 3. How it is switched on

Set both of these on the app target, or neither:

```
CODE_SIGN_ENTITLEMENTS = Pondscroll.entitlements
SWIFT_ACTIVE_COMPILATION_CONDITIONS = PONDSCROLL_ICLOUD $(inherited)
```

Entitlement without the flag: the feature stays dead with no error. Flag without
the entitlement: touching `NSUbiquitousKeyValueStore` logs a KVS fault on every
launch (#17). `$(inherited)` is required, or `DEBUG` is lost.

`UbiquitousKeyValueStore.isAvailable` then asks `synchronize()` whether an iCloud
account is signed in. If not, the toggle is disabled and says so.

---

## 4. Test safety

`uiTesting || isHostingTests` must keep returning nil for the real stores. A test
that wrote them would write the developer's own iCloud account.

The real iCloud Keychain stores are only built when the real key-value store was,
so a test that passes a fake key-value store can't reach them by accident.
`CloudAccountSyncTests.fakesNeverReachTheRealKeychain` pins that. No test may
construct `KeychainCredentialStore(scope: .iCloud)` and call its write methods.

---

## 5. Tests

- `CloudSettingsStoreTests`: the allowlist, the merge rules, and that nothing
  credential-shaped is in `Key.synced`.
- `CloudAccountSyncTests`: every row of the §2 table, the conflict, sign-in and
  sign-out with sync on and off, and the shape of the Keychain queries.
- `CloudServiceKeyTests`: pins, publishing and local copies.
- `SettingsRoundTripTests.testCloudToggleIsDisabledAndOff`: a UI-test launch has
  no iCloud, so the toggle is disabled. That also means **no UI test ever shows
  the sign-in sheet's toggle or the conflict alert**. §6 covers them by hand.

---

## 6. Manual checks

All passed on 2026-12-03 (iPhone, iPad and Mac; #63). Repeat them after a change to
how the account or settings sync.

Two devices on the same Apple Account, with iCloud Keychain on:

1. Set up device A and turn sync on. Delete and reinstall on device B, then turn
   on Sync with iCloud on B's sign-in sheet. B should sign in by itself, with A's
   service addresses, API key, prompt and reading speed.
2. Change the font size and theme on A. B must not change.
3. Change the words per minute on A. B picks it up within a few seconds to minutes.
4. Clear the FiveFilters address on A. It clears on B.
5. A saved password can't be edited, so a new one arrives by remove and re-add.
   Quit the app on B fully, not just backgrounded. On A, rotate the API password
   in FreshRSS, remove the account, and sign in again with the new password and
   sync on. Launch B. It adopts the new password and keeps its cache. If B sees
   the removal first, it signs out instead, which is check 7.
6. Sign in to a different account on B with sync off, then turn sync on. It should
   ask. Try both answers.
7. Remove Account on A. Read the confirmation, then bring B to the foreground. It
   should sign out and empty its cache. The API key stays.
8. Repeat 1 and 7 with the Mac as one of the devices, to prove the sandboxed Mac
   build and the data protection keychain. **This can't start until the Mac is
   registered on the paid team.** Check the sandbox entitlement survived with
   `codesign -d --entitlements - --xml <path>/Pondscroll.app`, where the app is
   in `~/Library/Developer/Xcode/DerivedData/Pondscroll-*/Build/Products/Debug/`.
9. Confirm the launch log has no KVS or keychain errors.

---

## 7. Gotchas

- **The key-value store has hard limits:** 1 MB total, 1024 keys. Pondscroll is
  nowhere near them.
- **Values outlive the app.** They stay in the iCloud account after deletion, so
  anything added to `Key.synced` and later removed needs cleaning up deliberately.
- **Changing the bundle ID changes the container**, and orphans every synced value.
- **Keychain items have no change notification.** Hence reconciling on foreground.
- **The prompt writes on every keystroke.** It is bound straight to the editor, so
  another device can see it mid-edit. Harmless, and the last write wins.
- **macOS keeps two keychains.** This device's items stay in the file-based one,
  and synced items are in the data protection one, by `kSecUseDataProtectionKeychain`.
