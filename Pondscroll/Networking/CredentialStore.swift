//
//  CredentialStore.swift
//  Pondscroll
//

import Foundation
import Security

/// The single FreshRSS account the app talks to.
///
/// `password` is the FreshRSS *API password*, not the web login — FreshRSS keeps
/// them separate and only the API one works against `ClientLogin`.
nonisolated struct GReaderCredentials: Sendable, Equatable {
    var serverURL: URL
    var username: String
    var password: String
}

/// Where credentials live. Keychain in the app; an in-memory double in tests.
nonisolated protocol CredentialStoring: Sendable {
    func load() throws -> GReaderCredentials?
    func save(_ credentials: GReaderCredentials) throws
    func clear() throws
}

nonisolated enum CredentialStoreError: Error, Equatable {
    case keychain(OSStatus)
    case corruptEntry
}

/// The store a UI-test launch gets instead of the Keychain.
///
/// The Keychain is device state, not app state: it outlives an install and is
/// shared by every launch on that simulator. A UI test that asserts the
/// signed-out shell — `LaunchTests.testSettingsButtonOpensSettings` is the one
/// that does — therefore passed or failed on whether anyone had ever signed in
/// on that particular simulator, which is not something the test says anywhere.
/// It passed on a fresh iPhone clone and failed on an iPad that had an account
/// in its keychain, with no product difference between them.
///
/// Empty at every launch and never written through, so a UI-test run neither
/// reads the developer's account nor leaves one behind. Same reasoning as the
/// in-memory container and the withheld ubiquitous store in `AppEnvironment`.
nonisolated final class EphemeralCredentialStore: CredentialStoring, @unchecked Sendable {

    private let lock = NSLock()
    private var stored: GReaderCredentials?

    func load() throws -> GReaderCredentials? {
        lock.withLock { stored }
    }

    func save(_ credentials: GReaderCredentials) throws {
        lock.withLock { stored = credentials }
    }

    func clear() throws {
        lock.withLock { stored = nil }
    }
}

/// Keychain-backed store for the one account Pondscroll supports.
///
/// A single generic-password item holds the whole credential set as JSON, keyed
/// by a fixed account name. Never `UserDefaults` and never the iCloud key-value
/// store — Chunk 7 syncs settings there, and this must not ride along.
nonisolated struct KeychainCredentialStore: CredentialStoring {

    private let service: String
    private let account: String

    init(service: String = "ca.pickysysadmin.Pondscroll.freshrss", account: String = "primary") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func load() throws -> GReaderCredentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw CredentialStoreError.keychain(status)
        }
        guard let stored = try? JSONDecoder().decode(StoredCredentials.self, from: data),
              let url = URL(string: stored.serverURL) else {
            throw CredentialStoreError.corruptEntry
        }
        return GReaderCredentials(
            serverURL: url,
            username: stored.username,
            password: stored.password
        )
    }

    func save(_ credentials: GReaderCredentials) throws {
        let stored = StoredCredentials(
            serverURL: credentials.serverURL.absoluteString,
            username: credentials.username,
            password: credentials.password
        )
        let data = try JSONEncoder().encode(stored)

        // Update in place if an entry exists; SecItemAdd would fail with
        // errSecDuplicateItem otherwise.
        let updateStatus = SecItemUpdate(
            baseQuery as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw CredentialStoreError.keychain(updateStatus)
        }

        var insert = baseQuery
        insert[kSecValueData as String] = data
        // The account is only usable while the device is unlocked anyway, and
        // this keeps the item off unlocked-once backups.
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw CredentialStoreError.keychain(addStatus)
        }
    }

    func clear() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CredentialStoreError.keychain(status)
        }
    }

    private struct StoredCredentials: Codable {
        let serverURL: String
        let username: String
        let password: String
    }
}
