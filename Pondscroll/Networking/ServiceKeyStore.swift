//
//  ServiceKeyStore.swift
//  Pondscroll
//

import Foundation
import Security

/// Where a supplemental service's API key lives.
///
/// **Keychain, never `SettingsStoring`.** Chunk 7 verified four ways that nothing
/// credential-shaped reaches the key-value store, and an API key is a secret by
/// exactly the same argument the account password is: `AppSettings.Key.synced`
/// is the complete list of what the key-value store carries, and no key belongs
/// on it. A key that syncs goes through iCloud Keychain, in
/// `CloudBackedServiceKeyStore`.
///
/// `hasKey(for:)` exists so the Settings row can render "a key is stored" without
/// ever loading the key. It asks the Keychain for the item's *attributes* and
/// never for `kSecReturnData`, so the secret does not enter the view layer at
/// all — `key(for:)` is called only by the extractor, immediately before the
/// request that needs it.
nonisolated protocol ServiceKeyStoring: Sendable {
    /// The stored key, but only when `host` is the one it was saved against.
    /// The only caller is `RemoteExtractionService`'s construction site.
    func key(for service: FullTextService, host: String) -> String?
    /// Whether a key exists, without reading it. What Settings binds to.
    func hasKey(for service: FullTextService) -> Bool
    /// Where the stored key will be sent, so Settings can name it rather than
    /// claiming a bare "a key is stored". Nil when no key is stored.
    func pinnedHost(for service: FullTextService) -> String?
    /// Nil or empty removes the key. `host` is the destination it is pinned to;
    /// nil leaves it unpinned, to be adopted on first use.
    func setKey(_ key: String?, for service: FullTextService, host: String?) throws
}

/// A stored key and the host it is pinned to, read so it can be copied between
/// keychains as one unit. Without the pin, a copy would become an unpinned key
/// that adopts whatever address it is next used with.
nonisolated struct ServiceKeyEntry: Sendable, Equatable {
    var key: String
    var host: String?
}

/// A key store whose whole entry can be read, which copying needs and nothing
/// else may use. Settings and the extractor stay on `ServiceKeyStoring`.
nonisolated protocol ServiceKeyMirroring: ServiceKeyStoring {
    func entry(for service: FullTextService) -> ServiceKeyEntry?
}

/// Service keys with iCloud Keychain behind the toggle.
///
/// Same policy as `CloudBackedSettingsStore`: a device always keeps its own copy,
/// and reads the shared one while the toggle is on. Turning the toggle off, or
/// losing iCloud, therefore leaves the device with the last key it knew about.
nonisolated struct CloudBackedServiceKeyStore: ServiceKeyStoring {

    let local: any ServiceKeyMirroring
    let cloud: any ServiceKeyMirroring
    let control: any CloudSettingsSyncing

    private var active: any ServiceKeyStoring { control.isCloudEnabled ? cloud : local }

    func key(for service: FullTextService, host: String) -> String? {
        active.key(for: service, host: host)
    }

    func hasKey(for service: FullTextService) -> Bool {
        active.hasKey(for: service)
    }

    func pinnedHost(for service: FullTextService) -> String? {
        active.pinnedHost(for: service)
    }

    /// iCloud first: a failure there leaves both copies as they were, and the
    /// next refresh can't overwrite the new key with the old shared one.
    func setKey(_ key: String?, for service: FullTextService, host: String?) throws {
        if control.isCloudEnabled {
            try cloud.setKey(key, for: service, host: host)
        }
        try local.setKey(key, for: service, host: host)
    }

    /// Offers this device's keys for any service iCloud has none for. A key
    /// iCloud already holds wins, as it does for settings.
    func publishMissingKeys() throws {
        for service in FullTextService.allCases where cloud.entry(for: service) == nil {
            if let entry = local.entry(for: service) {
                // origin-rule: copies a saved pin.
                try cloud.setKey(entry.key, for: service, host: entry.host)
            }
        }
    }

    /// Brings this device's copies into line with iCloud, so a key removed or
    /// replaced on another device doesn't come back when the toggle goes off.
    func refreshLocalCopies() {
        for service in FullTextService.allCases {
            let shared = cloud.entry(for: service)
            if shared != local.entry(for: service) {
                // origin-rule: copies a saved pin.
                try? local.setKey(shared?.key, for: service, host: shared?.host)
            }
        }
    }
}

/// The part of a service address a key is pinned to.
///
/// Host and port, folded to lower case. Not the path — a service that moves
/// from `/fivefilters` to `/ftr` is the same deployment and the same operator,
/// and re-entering the key for that would be noise. Not the scheme either:
/// `RemoteExtractionService.init` already refuses anything but `https`, so
/// there is only one value it can take.
nonisolated enum ServiceKeyHost {

    /// Nil for an address with no clear origin, so it's never given a key: a
    /// port too large to read is nil here, and would pass for no port (#135).
    ///
    /// Written this way, not as `WebOrigin.authority`, because saved keys are
    /// already pinned to it. Writing it differently would orphan them.
    static func of(_ url: URL?) -> String? {
        // origin-rule: names the pin. `WebOrigin` has already read every part.
        guard let url, WebOrigin(url) != nil, let host = url.host()?.lowercased() else { return nil }
        // origin-rule: as above.
        guard let port = url.port else { return host }
        return "\(host):\(port)"
    }
}

/// The store a test launch gets instead of the Keychain.
///
/// Same argument as `EphemeralCredentialStore`: `ca.pickysysadmin.Pondscroll.serviceKey`
/// is device state that outlives an install and is shared by every launch on
/// the device, so a test launch bound to the real store reads whichever key the
/// developer last saved, and a test that typed one in would leave it behind.
/// Empty at every launch; writes stay in memory for the life of the process so
/// a settings test can still read back the key it just entered.
nonisolated final class EphemeralServiceKeyStore: ServiceKeyMirroring, @unchecked Sendable {

    private let lock = NSLock()
    private var keys: [FullTextService: Entry] = [:]

    func entry(for service: FullTextService) -> ServiceKeyEntry? {
        // origin-rule: copies a saved pin.
        lock.withLock { keys[service].map { ServiceKeyEntry(key: $0.key, host: $0.host) } }
    }

    func key(for service: FullTextService, host: String) -> String? {
        lock.withLock {
            guard let stored = keys[service] else { return nil }
            // origin-rule: a saved pin.
            guard let pinned = stored.host else {
                // origin-rule: writes the pin.
                keys[service]?.host = host
                return stored.key
            }
            // origin-rule: a saved pin, compared as the text `ServiceKeyHost.of` wrote.
            return pinned == host ? stored.key : nil
        }
    }

    func hasKey(for service: FullTextService) -> Bool {
        lock.withLock { keys[service] != nil }
    }

    func pinnedHost(for service: FullTextService) -> String? {
        // origin-rule: a saved pin.
        lock.withLock { keys[service]?.host }
    }

    func setKey(_ key: String?, for service: FullTextService, host: String?) throws {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        lock.withLock {
            keys[service] = trimmed.isEmpty ? nil : Entry(key: trimmed, host: host)
        }
    }

    private struct Entry {
        var key: String
        var host: String?
    }
}

/// Keychain-backed, one generic-password item per service.
///
/// A different `kSecAttrService` from `KeychainCredentialStore`'s, so clearing
/// the account can't take service keys with it and a service key can never be
/// returned where an account password is expected.
nonisolated struct KeychainServiceKeyStore: ServiceKeyMirroring {

    private let service: String
    private let scope: KeychainScope

    init(
        service: String = "ca.pickysysadmin.Pondscroll.serviceKey",
        scope: KeychainScope = .thisDevice
    ) {
        self.service = service
        self.scope = scope
    }

    func baseQuery(_ target: FullTextService) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: target.rawValue,
        ]
        query.merge(scope.queryAttributes) { _, new in new }
        return query
    }

    /// Unlike `key(for:host:)`, this doesn't check the pin or adopt a host. It
    /// only moves an entry between keychains, without sending it anywhere.
    func entry(for service: FullTextService) -> ServiceKeyEntry? {
        var query = baseQuery(service)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let found = item as? [String: Any],
              let data = found[kSecValueData as String] as? Data else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        guard !text.isEmpty else { return nil }
        return ServiceKeyEntry(
            key: text,
            host: (found[kSecAttrLabel as String] as? String)?.nonEmptyHost
        )
    }

    /// The key, or nil when none is stored *or* when the destination is not the
    /// one it was saved for.
    ///
    /// The key is Keychain-protected but its destination was not: the service
    /// address lives in plain `UserDefaults`, so a local process that cannot
    /// read the Keychain item could still write the address and have the app
    /// send the key wherever it liked — where it also lands in someone else's
    /// access logs. Pinning the host to the item makes the two travel together:
    /// moving the destination now means writing the Keychain, which is the
    /// protection the key was given in the first place.
    ///
    /// **An unpinned item adopts the host it is first used with.** One item
    /// predates this and there is nowhere trustworthy to migrate it from — the
    /// configured address is the very channel in question. Adopting on first use
    /// closes the window after one extraction rather than asking for the key
    /// again, and an attacker who could win that window could have read the
    /// defaults before the app was ever updated.
    func key(for service: FullTextService, host: String) -> String? {
        var query = baseQuery(service)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let found = item as? [String: Any],
              let data = found[kSecValueData as String] as? Data else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        guard !text.isEmpty else { return nil }

        let pinned = (found[kSecAttrLabel as String] as? String)?.nonEmptyHost
        guard let pinned else {
            pin(host, for: service)
            return text
        }
        // origin-rule: a saved pin, compared as the text `ServiceKeyHost.of` wrote.
        return pinned == host ? text : nil
    }

    /// Where the stored key goes. Nil when there is no key, and nil for an
    /// unpinned one — Settings says "on first use" rather than naming a host
    /// the app has not committed to yet.
    func pinnedHost(for service: FullTextService) -> String? {
        var query = baseQuery(service)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let found = item as? [String: Any] else { return nil }
        return (found[kSecAttrLabel as String] as? String)?.nonEmptyHost
    }

    /// Best-effort: a failed write leaves the item unpinned and the next use
    /// tries again. Refusing to hand over the key because the pin could not be
    /// recorded would break extraction over a Keychain hiccup.
    private func pin(_ host: String, for service: FullTextService) {
        _ = SecItemUpdate(
            baseQuery(service) as CFDictionary,
            [kSecAttrLabel as String: host] as CFDictionary
        )
    }

    /// Deliberately no `kSecReturnData`: this asks whether the item exists and
    /// gets back an attribute dictionary, so the secret is never copied out.
    func hasKey(for service: FullTextService) -> Bool {
        var query = baseQuery(service)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }

    /// Writes the key and its destination in one operation, so a rotated key
    /// can never keep the previous host's pin.
    func setKey(_ key: String?, for service: FullTextService, host: String?) throws {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            let status = SecItemDelete(baseQuery(service) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw CredentialStoreError.keychain(status)
            }
            return
        }

        let data = Data(trimmed.utf8)
        // The empty label is what "unpinned" looks like on disk: `SecItemUpdate`
        // has no way to remove an attribute, so a key saved with no address
        // configured has to overwrite any earlier host rather than leave it.
        var attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: host ?? "",
        ]
        let updateStatus = SecItemUpdate(
            baseQuery(service) as CFDictionary,
            attributes as CFDictionary
        )
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw CredentialStoreError.keychain(updateStatus)
        }

        attributes[kSecAttrAccessible as String] = scope.accessibility
        var insert = baseQuery(service)
        insert.merge(attributes) { _, new in new }
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw CredentialStoreError.keychain(addStatus)
        }
    }
}

private extension String {
    /// An empty label means unpinned, which reads better as nil everywhere it
    /// is used than as a host nobody can match.
    nonisolated var nonEmptyHost: String? { isEmpty ? nil : self }
}
