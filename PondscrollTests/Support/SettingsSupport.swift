//
//  SettingsSupport.swift
//  PondscrollTests
//

import Foundation
@testable import Pondscroll

/// A `SettingsStoring` that keeps values in memory.
///
/// The unit tests run inside the app host, which shares one `UserDefaults`
/// domain with everything else that has ever run there — a suite that wrote the
/// real defaults would leak a font size into the next launch of the app. Locked
/// rather than an actor for the same reason `MockGReaderAPI` is: the tests read
/// it synchronously.
nonisolated final class InMemorySettingsStore: SettingsStoring, @unchecked Sendable {

    private let lock = NSLock()
    private var doubles: [String: Double] = [:]
    private var strings: [String: String] = [:]
    private var bools: [String: Bool] = [:]

    init(
        doubles: [String: Double] = [:],
        strings: [String: String] = [:],
        bools: [String: Bool] = [:]
    ) {
        self.doubles = doubles
        self.strings = strings
        self.bools = bools
    }

    func double(forKey key: String) -> Double? {
        lock.withLock { doubles[key] }
    }

    func string(forKey key: String) -> String? {
        lock.withLock { strings[key] }
    }

    func bool(forKey key: String) -> Bool? {
        lock.withLock { bools[key] }
    }

    func setDouble(_ value: Double?, forKey key: String) {
        lock.withLock { doubles[key] = value }
    }

    func setString(_ value: String?, forKey key: String) {
        lock.withLock { strings[key] = value }
    }

    func setBool(_ value: Bool?, forKey key: String) {
        lock.withLock { bools[key] = value }
    }
}

/// A `KeyValueStoring` standing in for `NSUbiquitousKeyValueStore`.
///
/// The real one is a process singleton wired to the app's iCloud container, so a
/// test that used it would write the developer's actual iCloud account. This
/// records every key written, which is what the "credentials never reach the
/// key-value store" check reads.
nonisolated final class FakeKeyValueStore: KeyValueStoring, @unchecked Sendable {

    private let lock = NSLock()
    private var values: [String: Any] = [:]
    private var written: [String] = []

    init(values: [String: Any] = [:]) {
        self.values = values
    }

    /// Every key ever written through this store, in order, including repeats.
    var writtenKeys: [String] {
        lock.withLock { written }
    }

    var keys: [String] {
        lock.withLock { Array(values.keys) }
    }

    func object(forKey key: String) -> Any? {
        lock.withLock { values[key] }
    }

    func set(_ value: Any?, forKey key: String) {
        lock.withLock {
            values[key] = value
            written.append(key)
        }
    }

    func removeObject(forKey key: String) {
        lock.withLock {
            values.removeValue(forKey: key)
            written.append(key)
        }
    }

    @discardableResult
    func synchronize() -> Bool { true }
}
