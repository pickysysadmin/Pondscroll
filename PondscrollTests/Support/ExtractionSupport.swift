//
//  ExtractionSupport.swift
//  PondscrollTests
//

import Foundation
@testable import Pondscroll

/// A stand-in for `FullTextExtractor`.
///
/// The real one drives a `WKWebView` for its local case, and Chunk 6 established
/// that a web view cannot be driven from this target at all — an offscreen load
/// inside the test host never completes and a test awaiting `didFinish` hangs
/// rather than failing. So the reader's extract-cache-toggle flow is tested
/// against this, and the local extractor itself is proved in the running app.
@MainActor
final class FakeFullTextExtractor: FullTextExtracting {

    var availableSources: [ExtractionSource] = [.local]
    /// What `toggleFullText()` runs. The real extractor resolves this against
    /// `availableSources`; here it's set outright, so a test can prove the
    /// reader honours whatever it's given.
    var defaultSource: ExtractionSource = .local
    var result: Result<ExtractedArticle, any Error> = .success(
        ExtractedArticle(html: "<p>extracted</p>", title: "Extracted", byline: "Someone")
    )

    private(set) var calls: [(url: URL, source: ExtractionSource)] = []

    func extract(from url: URL, using source: ExtractionSource) async throws -> ExtractedArticle {
        calls.append((url, source))
        return try result.get()
    }
}

/// A catalogue that answers from memory, so the updater's tests never reach
/// jsDelivr.
nonisolated final class FakeReadabilityCatalogue: ReadabilityCataloguing, @unchecked Sendable {

    private let lock = NSLock()
    nonisolated(unsafe) private var stored: Result<ReadabilityRelease, any Error>

    init(_ release: ReadabilityRelease) {
        stored = .success(release)
    }

    init(failing error: any Error) {
        stored = .failure(error)
    }

    func set(_ result: Result<ReadabilityRelease, any Error>) {
        lock.withLock { stored = result }
    }

    func latestRelease() async throws -> ReadabilityRelease {
        try lock.withLock { stored }.get()
    }
}

/// A `ServiceKeyStoring` that never touches the Keychain.
///
/// `readCount` is what a test asserts on to show the Settings row doesn't read a
/// key back out — the Keychain-backed store answers "is one stored?" from
/// attributes alone, and this mirrors that split.
nonisolated final class InMemoryServiceKeyStore: ServiceKeyStoring, @unchecked Sendable {

    private let lock = NSLock()
    nonisolated(unsafe) private var keys: [FullTextService: Entry] = [:]
    nonisolated(unsafe) private(set) var readCount = 0

    /// Same host-pinning rule as the Keychain store, including adopting the
    /// first host an unpinned key is used with — a fake that answered every
    /// host would let a wiring test pass while the real store returns nil.
    func key(for service: FullTextService, host: String) -> String? {
        lock.withLock {
            readCount += 1
            guard let stored = keys[service] else { return nil }
            guard let pinned = stored.host else {
                keys[service]?.host = host
                return stored.key
            }
            return pinned == host ? stored.key : nil
        }
    }

    func hasKey(for service: FullTextService) -> Bool {
        lock.withLock { keys[service] != nil }
    }

    func pinnedHost(for service: FullTextService) -> String? {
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

/// Settings preloaded with one usable service, for tests about what reaches the
/// bottom-bar menu.
@MainActor
func makeSettings(
    services: [FullTextService: String] = [:],
    storage: InMemorySettingsStore = InMemorySettingsStore()
) -> AppSettings {
    let settings = AppSettings(storage: storage)
    for (service, url) in services {
        settings.setServiceURL(url, for: service)
        settings.setService(service, enabled: true)
    }
    return settings
}
