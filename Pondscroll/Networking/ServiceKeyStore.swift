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
/// exactly the same argument the account password is: `ReaderSettings.Key.synced`
/// is the complete list of what the iCloud mirror carries, and no key belongs on
/// it.
///
/// `hasKey(for:)` exists so the Settings row can render "a key is stored" without
/// ever loading the key. It asks the Keychain for the item's *attributes* and
/// never for `kSecReturnData`, so the secret does not enter the view layer at
/// all — `key(for:)` is called only by the extractor, immediately before the
/// request that needs it.
nonisolated protocol ServiceKeyStoring: Sendable {
    /// The stored key, or nil. The only caller is `RemoteExtractionService`'s
    /// construction site.
    func key(for service: FullTextService) -> String?
    /// Whether a key exists, without reading it. What Settings binds to.
    func hasKey(for service: FullTextService) -> Bool
    /// Nil or empty removes the key.
    func setKey(_ key: String?, for service: FullTextService) throws
}

/// Keychain-backed, one generic-password item per service.
///
/// A different `kSecAttrService` from `KeychainCredentialStore`'s, so clearing
/// the account can't take service keys with it and a service key can never be
/// returned where an account password is expected.
nonisolated struct KeychainServiceKeyStore: ServiceKeyStoring {

    private let service: String

    init(service: String = "ca.fizi.Pondscroll.serviceKey") {
        self.service = service
    }

    private func baseQuery(_ target: FullTextService) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: target.rawValue,
        ]
    }

    func key(for service: FullTextService) -> String? {
        var query = baseQuery(service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.isEmpty ? nil : text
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

    func setKey(_ key: String?, for service: FullTextService) throws {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            let status = SecItemDelete(baseQuery(service) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw CredentialStoreError.keychain(status)
            }
            return
        }

        let data = Data(trimmed.utf8)
        let updateStatus = SecItemUpdate(
            baseQuery(service) as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw CredentialStoreError.keychain(updateStatus)
        }

        var insert = baseQuery(service)
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw CredentialStoreError.keychain(addStatus)
        }
    }
}
