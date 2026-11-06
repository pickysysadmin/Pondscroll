# iCloud Settings Sync — State, Decisions, and the Switch-On Checklist

**Status as of 2026-08-06:** written, unit-tested, shipped in the binary, and
switched off at compile time. No iCloud entitlement, no iCloud container, no
cross-device sync. Nothing is broken; it is waiting on a paid Apple Developer
Program membership.

This note exists so that day is a checklist and not an archaeology dig.

---

## 1. What "iCloud sync" means here, exactly

**Settings only.** Appearance, cache retention, full-text service configuration,
and the AI system prompt mirror between devices through
`NSUbiquitousKeyValueStore` — Apple's key-value store, not CloudKit, not
SwiftData sync.

**Not synced, by construction:**

- **Articles and read state.** The FreshRSS instance is the source of truth
  (see `01-startingPlace.md`); syncing the local cache through iCloud would give
  two sources of truth and no rule for reconciling them. The article cache is
  disposable — prune it, resync it.
- **Credentials.** The server password lives in the Keychain via
  `CredentialStore`. There is no code path from `Networking/` to
  `SettingsStoring` at all, which is deliberate and asserted by a test (see
  §5). Service API keys go through `ServiceKeyStore`, also Keychain.
- **The "sync settings with iCloud" toggle itself.** Device-local on purpose. A
  toggle that could switch itself on from another device would be
  unturnoffable.

The exact key list is `AppSettings.Key.synced` in
`Pondscroll/Features/Settings/AppSettings.swift`. Every key is namespaced
`ca.pickysysadmin.Pondscroll.*`:

| Key | What |
|---|---|
| `reader.fontSize`, `reader.fontFamily` | Pane 4 typography |
| `list.fontSize`, `list.fontFamily` | Pane 2 typography |
| `appearance.theme` | Light/dark/system |
| `cache.retentionDays` | Prune threshold |
| `ai.systemPrompt` | Summarizer system prompt |
| `service.defaultSource` | Default extraction source |
| `service.<name>.url`, `service.<name>.enabled` | Per-service full-text config |

`AppSettings.Key.legacy` holds keys from a removed service. They are cleared
rather than ignored, because **an untouched value in the iCloud mirror outlives
every device that wrote it** — there is no other garbage collector. If a setting
is ever removed, add its key to `legacy` in the same change.

---

## 2. Why it is off

Team `8WB2PKB5YF` is a **free personal development team**. iCloud is a
paid-programme capability. Automatic signing rejects the entitlement outright:

```
Personal development teams, including 'Eric Schewe', do not support
the iCloud capability.
```

This is a provisioning limit, not a code problem. Nothing in Swift needs to
change to turn it on.

---

## 3. How "off" is implemented

Three pieces, all of which have to move together.

### 3.1 The entitlements file exists but is unreferenced

`Pondscroll.entitlements` sits at the repo root with the right contents:

```xml
<key>com.apple.developer.ubiquity-kvstore-identifier</key>
<string>$(TeamIdentifierPrefix)$(CFBundleIdentifier)</string>
```

No build configuration sets `CODE_SIGN_ENTITLEMENTS` to it. Chunk 7 wired it,
hit the signing error above, and backed it out — keeping the file so the content
is not re-derived later. The file's own XML comment is a short version of this
note.

### 3.2 A compile-time flag, `PONDSCROLL_ICLOUD`

`UbiquitousKeyValueStore.isAvailable` in
`Pondscroll/Features/Settings/CloudSettingsStore.swift`:

```swift
static var isAvailable: Bool {
    #if PONDSCROLL_ICLOUD
    UbiquitousKeyValueStore().synchronize()
    #else
    false
    #endif
}
```

The flag is **not set in any build configuration today**. Its absence is the
intended state, which is why there is no pbxproj change to find.

**Why a flag and not a runtime probe:** nothing readable at runtime reliably
reports whether the running binary was signed with a given entitlement, so the
build has to say so. That matters because the previous implementation *did*
probe — it called `synchronize()` unconditionally and read the `false` as "no
iCloud here". Correct answer, but merely touching
`NSUbiquitousKeyValueStore.default` without the entitlement makes the KVS daemon
log on every single launch:

```
Unable to find entitlement for KVS store
  Subsystem: com.apple.kvs | Category: Connection | Type: Error

BUG IN CLIENT OF KVS: Trying to initialize NSUbiquitousKeyValueStore without a
store identifier. Please specify your store identifier in the
'com.apple.developer.ubiquity-kvstore-identifier' entitlement.
  Subsystem: com.apple.kvs | Category: Connection | Type: Fault
```

That was [issue #17](https://git.pickysysadmin.ca) — a debugger full of
complaints about a feature deliberately left off. Guarding on the flag means the
store is never constructed on an unentitled build, so the daemon has nothing to
complain about.

The runtime probe is **not gone**, only moved behind the flag. On an entitled
build `synchronize()` still answers the second question — *is an iCloud account
actually signed in on this device?* — and a `false` there still disables the
toggle honestly.

### 3.3 The environment declines to build a store

`AppEnvironment.init` (`Pondscroll/App/AppEnvironment.swift`):

```swift
self.cloudSettings = cloudSettings
    ?? ((uiTesting || Self.isHostingTests || !UbiquitousKeyValueStore.isAvailable)
        ? nil : UbiquitousKeyValueStore())
```

Three separate reasons to end up with no mirror:

- **`uiTesting` / `isHostingTests`** — the real ubiquitous store is a process
  singleton wired to the app's iCloud container, so a test run that wrote it
  would write *the developer's actual iCloud account*. Tests never get one.
  **This stays true on a paid team** and is not something to remove.
- **`!isAvailable`** — no entitlement, or no account.

`nil` propagates: `AppSettings` gets `cloud: nil`, `isCloudSyncAvailable`
returns false, and the Settings toggle is disabled with the copy
"Unavailable: this build carries no iCloud entitlement, or no iCloud account is
signed in on this device."

---

## 4. What the code already does (and will just start working)

All of this is written and unit-tested. None of it needs revisiting.

**`CloudSettingsStore.swift`**

- `KeyValueStoring` — the four-method slice of `NSUbiquitousKeyValueStore` the
  app uses, as a protocol so it can be faked in tests.
- `UbiquitousKeyValueStore` — the real conformance. Calls `synchronize()` after
  every write; it is not a network push, it hands the value to the daemon, and
  without it a value written just before termination can be lost.
- `KeyValueSettingsStore` — `SettingsStoring` over a `KeyValueStoring`.
- `CloudBackedSettingsStore` — the actual policy. **Local always; iCloud as well
  when the toggle is on. Reads prefer iCloud when it holds the key.** The local
  write happens whether or not the toggle is on, so a launch with iCloud
  unreachable still has the last known settings.

**First-enable merge** (`AppSettings.publishUnsyncedValues`): switching the
toggle on publishes this device's value **only for keys iCloud does not already
have**, then reads back. A device joining an existing set adopts what is up
there rather than clobbering it. One deliberate exception: `defaultSource` is
only published when it is not `.local`, because `.local` is what every device
already assumes and seeding it could beat a real choice made elsewhere.

**External change observation** (`AppEnvironment.beginObservingCloudSettings`):
subscribes to `NSUbiquitousKeyValueStore.didChangeExternallyNotification`,
reloads settings, and re-applies retention. Called from `RootView.task`, **not
`init`** — two reasons, both load-bearing: the observer captures `self`, and the
store only posts external changes to a process that has called `synchronize()`
at least once.

---

## 5. Tests

**`PondscrollTests/CloudSettingsStoreTests.swift`** — covers the merge policy
against a fake `KeyValueStoring`. Real coverage, runs today.

**The two credential-leak assertions**, same file:

- `onlySettingsKeysAreMirrored` — exercises every setting, then asserts the
  keys actually written are a subset of `AppSettings.Key.synced`. This is why
  `KeyValueStoring` exposes `keys` at all.
- `syncedKeysCarryNoCredentials` — asserts no key in `Key.synced` is
  credential-shaped (`password`, `token`, `secret`, …), and pins the count. A
  new synced setting fails this test until it is deliberately added.

Keep both.

**`PondscrollUITests/SettingsRoundTripTests.swift` →
`testCloudToggleIsDisabledAndOff()`** — asserts the toggle is disabled and off.
Note the deliberate limitation recorded in its doc comment: a UI-test launch is
denied the ubiquitous store outright, so this would be disabled **even on a paid
team**. The assertion is on the disabled state alone, never on *why*. Do not
"fix" it by asserting the reason.

**What is still owed:** a real cross-device round-trip test. Cannot be written
without two provisioned devices and an iCloud container. Track it as the first
task after switching on.

---

## 6. The switch-on checklist

When the Apple Developer Program membership exists:

1. **Enrol and update the team.** If team ID `8WB2PKB5YF` becomes a paid team,
   nothing else changes. If a *new* team ID is issued, update `DEVELOPMENT_TEAM`
   in all six build configurations in `Pondscroll.xcodeproj/project.pbxproj`
   (app, tests, UI tests × Debug/Release).

2. **Add the iCloud capability** in Xcode: target *Pondscroll* → Signing &
   Capabilities → + Capability → iCloud → check **Key-value storage**. Leave
   CloudKit and iCloud Documents unchecked — this app uses neither.

   Xcode will generate its own entitlements file. Either let it and delete
   `Pondscroll.entitlements`, or point `CODE_SIGN_ENTITLEMENTS` at the existing
   one. Prefer the existing one; its `$(TeamIdentifierPrefix)$(CFBundleIdentifier)`
   value is already correct and its comment carries the history.

3. **Set both build settings, in both app configurations** — configurations
   `241582B7` (Debug) and `241582B8` (Release), the ones with
   `PRODUCT_BUNDLE_IDENTIFIER = "ca.pickysysadmin.Pondscroll"`:

   ```
   CODE_SIGN_ENTITLEMENTS = Pondscroll.entitlements
   SWIFT_ACTIVE_COMPILATION_CONDITIONS = "PONDSCROLL_ICLOUD $(inherited)"
   ```

   `$(inherited)` is required — the project-level Debug config sets `DEBUG`
   there, and dropping it would silently kill every `#if DEBUG` in the app.

   **Both settings or neither.** Entitlement without the flag = feature stays
   dead with no error. Flag without the entitlement = issue #17 comes back.

4. **Do not touch the test guards.** `uiTesting || isHostingTests` must keep
   returning `nil` for `cloudSettings`. Tests writing the developer's real
   iCloud account is a worse outcome than untested sync.

5. **Verify.** Two devices, same Apple Account:
   - Toggle on, device A. Change reader font size. Confirm device B picks it up
     (`didChangeExternallyNotification` can take a few seconds).
   - Toggle on, device B *second*, with different local settings. Confirm B
     **adopts** A's values rather than overwriting them — that is
     `publishUnsyncedValues`' whole job and the most likely thing to be subtly
     wrong.
   - Confirm the Keychain never appears in the mirror. `AppSettings.Key.synced`
     is the allowed list; anything else in `dictionaryRepresentation` is a bug.
   - Confirm the launch log is clean.

6. **Write the cross-device test** owed from §5.

---

## 7. Gotchas worth knowing before starting

- **`NSUbiquitousKeyValueStore` has hard limits:** 1 MB total, 1024 keys, 1 MB
  per value. Pondscroll's settings are nowhere near this, and should stay that
  way — if a setting ever wants to be large (a big custom prompt, cached
  content), it does not belong in this store.
- **There is no delete-everything.** Values persist in the user's iCloud account
  after the app is deleted. This is what makes `Key.legacy` necessary.
- **The store is a process singleton.** It cannot be stood up per-test, which is
  why `KeyValueStoring` exists at all. Any new test must use the fake.
- **Changing the bundle ID changes the container.** The entitlement value is
  derived from `CFBundleIdentifier`, so renaming `ca.pickysysadmin.Pondscroll` orphans
  every synced value. Not a blocker, worth knowing.
- **macOS needs the sandbox entitlement too.** The app already sets
  `ENABLE_APP_SANDBOX = YES`; iCloud KVS works within it, but confirm the macOS
  build specifically — the KVS daemon and the sandbox interact, and the iOS
  build passing proves nothing about macOS.

---

## 8. If the answer is "never pay Apple"

The current state is a legitimate permanent resting place: the toggle is
present, honest, disabled, and explains itself. Nothing leaks, nothing lies,
nothing logs.

The alternative worth considering is deleting the feature entirely —
`CloudSettingsStore.swift`, the toggle, the tests, `Pondscroll.entitlements`,
and this note. Roughly 200 lines. It is not costing anything to keep, and it is
much cheaper to keep than to rewrite, so the recommendation is to keep it unless
the Settings screen needs the space.
