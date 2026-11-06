//
//  CloudSettingsStore.swift
//  Pondscroll
//

import Foundation

/// The bit of `NSUbiquitousKeyValueStore` this app uses.
///
/// A protocol so the conformance below is testable: the real ubiquitous store
/// is a singleton wired to the process's iCloud container and can't be stood up
/// in a unit test, and a test that used it would write the developer's real
/// iCloud account.
nonisolated protocol KeyValueStoring: Sendable {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
    @discardableResult func synchronize() -> Bool
    /// Every key currently held. Used by the verification that credentials
    /// never reach this store.
    var keys: [String] { get }
}

/// `NSUbiquitousKeyValueStore.default` behind `KeyValueStoring`.
///
/// A wrapper rather than a retroactive conformance on the Foundation class,
/// which would need `@retroactive` and would claim `Sendable` for a type this
/// app doesn't own.
nonisolated struct UbiquitousKeyValueStore: KeyValueStoring, @unchecked Sendable {

    private let store: NSUbiquitousKeyValueStore

    init(store: NSUbiquitousKeyValueStore = .default) {
        self.store = store
    }

    func object(forKey key: String) -> Any? { store.object(forKey: key) }

    func set(_ value: Any?, forKey key: String) {
        store.set(value, forKey: key)
        // Not a network push — it hands the value to the daemon, which decides
        // when to upload. Cheap, and without it a value written just before
        // termination can be lost.
        store.synchronize()
    }

    func removeObject(forKey key: String) {
        store.removeObject(forKey: key)
        store.synchronize()
    }

    @discardableResult
    func synchronize() -> Bool { store.synchronize() }

    var keys: [String] { Array(store.dictionaryRepresentation.keys) }

    /// Whether this build can mirror anything at all.
    ///
    /// Two questions, answered in order.
    ///
    /// *Was this build signed with the iCloud entitlement?* Nothing readable at
    /// runtime says so, so the build says it: `PONDSCROLL_ICLOUD` is set in the
    /// same build configurations that set `CODE_SIGN_ENTITLEMENTS`, and both are
    /// unset today. Guarding on it rather than probing matters because merely
    /// touching `NSUbiquitousKeyValueStore.default` without the entitlement makes
    /// the KVS daemon log an error and a fault on every launch — a debugger full
    /// of complaints about a feature deliberately left off. See
    /// `docs/notes/03-iCloudImplementation.md`.
    ///
    /// *Is an iCloud account signed in on this device?* That one is only worth
    /// asking on an entitled build, and `synchronize()` answers it: false means
    /// there is nowhere to mirror to, and the toggle reports itself unavailable
    /// instead of silently doing nothing.
    static var isAvailable: Bool {
        #if PONDSCROLL_ICLOUD
        UbiquitousKeyValueStore().synchronize()
        #else
        false
        #endif
    }
}

/// A `SettingsStoring` over a key-value store — the iCloud half of the mirror.
nonisolated struct KeyValueSettingsStore: SettingsStoring, @unchecked Sendable {

    let store: any KeyValueStoring

    init(store: any KeyValueStoring) {
        self.store = store
    }

    func double(forKey key: String) -> Double? { store.object(forKey: key) as? Double }
    func string(forKey key: String) -> String? { store.object(forKey: key) as? String }
    func bool(forKey key: String) -> Bool? { store.object(forKey: key) as? Bool }

    func setDouble(_ value: Double?, forKey key: String) { write(value, forKey: key) }
    func setString(_ value: String?, forKey key: String) { write(value, forKey: key) }
    func setBool(_ value: Bool?, forKey key: String) { write(value, forKey: key) }

    private func write(_ value: Any?, forKey key: String) {
        if let value {
            store.set(value, forKey: key)
        } else {
            store.removeObject(forKey: key)
        }
    }
}

/// What the iCloud toggle drives, separate from `SettingsStoring` so
/// `AppSettings` can hold one reference and still not know how the mirror
/// works.
nonisolated protocol CloudSettingsSyncing: AnyObject, Sendable {
    var isCloudEnabled: Bool { get }
    func setCloudEnabled(_ enabled: Bool)
    /// Whether iCloud already holds a value for a key. The toggle uses it to
    /// decide which of this device's values to publish on first enable —
    /// anything iCloud already has wins, so switching on doesn't clobber
    /// another device.
    func cloudHasValue(forKey key: String) -> Bool
}

/// The store every setting actually goes through.
///
/// Local always, iCloud as well when the toggle is on and the key is on the
/// synced list. Reads prefer iCloud when it has the key, which is what makes
/// another device's change visible; the local copy is still written on every
/// read-back so a launch with iCloud unreachable has the last known value.
///
/// **`syncedKeys` is the gate.** Every setting goes through this store, but only
/// the listed ones reach iCloud. The rest, such as font sizes, stay on the device
/// so each screen can be set up on its own.
///
/// **Only `AppSettings.Key` values pass through here.** Credentials go to the
/// Keychain through `CredentialStore` and have no path to this type — nothing in
/// `Networking/` references `SettingsStoring` at all.
nonisolated final class CloudBackedSettingsStore: SettingsStoring, CloudSettingsSyncing, @unchecked Sendable {

    static let enabledKey = "ca.pickysysadmin.Pondscroll.icloud.enabled"

    private let local: any SettingsStoring
    private let cloud: any SettingsStoring
    private let cloudKeys: any KeyValueStoring
    private let syncedKeys: Set<String>
    private let lock = NSLock()
    private var enabled: Bool

    init(
        local: any SettingsStoring,
        cloud store: any KeyValueStoring,
        syncedKeys: Set<String> = Set(AppSettings.Key.synced)
    ) {
        self.local = local
        self.cloud = KeyValueSettingsStore(store: store)
        self.cloudKeys = store
        self.syncedKeys = syncedKeys
        // The toggle's own state is device-local, so it is read from — and
        // written to — the local store only.
        self.enabled = local.bool(forKey: Self.enabledKey) ?? false
    }

    private func mirrors(_ key: String) -> Bool {
        isCloudEnabled && syncedKeys.contains(key)
    }

    var isCloudEnabled: Bool {
        lock.withLock { enabled }
    }

    func setCloudEnabled(_ newValue: Bool) {
        lock.withLock { enabled = newValue }
        local.setBool(newValue, forKey: Self.enabledKey)
    }

    func cloudHasValue(forKey key: String) -> Bool {
        cloudKeys.object(forKey: key) != nil
    }

    func double(forKey key: String) -> Double? {
        mirrors(key) ? cloud.double(forKey: key) ?? local.double(forKey: key)
                     : local.double(forKey: key)
    }

    func string(forKey key: String) -> String? {
        mirrors(key) ? cloud.string(forKey: key) ?? local.string(forKey: key)
                     : local.string(forKey: key)
    }

    func bool(forKey key: String) -> Bool? {
        mirrors(key) ? cloud.bool(forKey: key) ?? local.bool(forKey: key)
                     : local.bool(forKey: key)
    }

    func setDouble(_ value: Double?, forKey key: String) {
        local.setDouble(value, forKey: key)
        guard mirrors(key) else { return }
        cloud.setDouble(value, forKey: key)
    }

    func setString(_ value: String?, forKey key: String) {
        local.setString(value, forKey: key)
        guard mirrors(key) else { return }
        cloud.setString(value, forKey: key)
    }

    func setBool(_ value: Bool?, forKey key: String) {
        local.setBool(value, forKey: key)
        guard mirrors(key) else { return }
        cloud.setBool(value, forKey: key)
    }
}
