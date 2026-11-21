//
//  CredentialStoreTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import Security
@testable import Pondscroll

@Suite("Credential storage", .serialized)
struct CredentialStoreTests {

    private let credentials = GReaderCredentials(
        serverURL: URL(string: "https://rss.pickysysadmin.ca")!,
        username: "claude",
        password: "api-password"
    )

    private func makeStore() -> KeychainCredentialStore {
        // A unique account per run so a failed test can't poison the next one.
        KeychainCredentialStore(
            service: "ca.pickysysadmin.Pondscroll.tests",
            account: UUID().uuidString
        )
    }

    /// The keychain is unreachable from a unit-test bundle without a keychain
    /// entitlement, which the test target deliberately doesn't have. Rather
    /// than assert nothing, treat that one status as the expected outcome and
    /// leave the real round trip to the in-app check in Chunk 7.
    private func skipIfUnentitled(_ error: any Error) throws {
        guard case CredentialStoreError.keychain(let status) = error else { throw error }
        try #require(
            status == errSecMissingEntitlement || status == errSecNotAvailable,
            "Unexpected keychain status \(status)"
        )
    }

    @Test("Saving then loading returns the same credentials")
    func roundTrip() throws {
        let store = makeStore()
        do {
            try store.save(credentials)
        } catch {
            try skipIfUnentitled(error)
            return
        }
        defer { try? store.clear() }

        #expect(try store.load() == credentials)
    }

    @Test("Saving twice updates in place rather than failing")
    func saveIsIdempotent() throws {
        let store = makeStore()
        do {
            try store.save(credentials)
        } catch {
            try skipIfUnentitled(error)
            return
        }
        defer { try? store.clear() }

        var changed = credentials
        changed.password = "rotated"
        try store.save(changed)

        #expect(try store.load()?.password == "rotated")
    }

    @Test("Clearing removes the entry, and clearing again is harmless")
    func clearIsIdempotent() throws {
        let store = makeStore()
        do {
            try store.save(credentials)
        } catch {
            try skipIfUnentitled(error)
            return
        }

        try store.clear()
        #expect(try store.load() == nil)
        try store.clear()
    }

    @Test("Loading an account that was never saved returns nil, not an error")
    func missingEntryLoadsAsNil() throws {
        let store = makeStore()
        #expect(try store.load() == nil)
    }
}
