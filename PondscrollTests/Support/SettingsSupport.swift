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

    init(doubles: [String: Double] = [:], strings: [String: String] = [:]) {
        self.doubles = doubles
        self.strings = strings
    }

    func double(forKey key: String) -> Double? {
        lock.withLock { doubles[key] }
    }

    func string(forKey key: String) -> String? {
        lock.withLock { strings[key] }
    }

    func setDouble(_ value: Double?, forKey key: String) {
        lock.withLock { doubles[key] = value }
    }

    func setString(_ value: String?, forKey key: String) {
        lock.withLock { strings[key] = value }
    }
}
