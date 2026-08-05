//
//  FullTextExtractor.swift
//  Pondscroll
//

import Foundation

/// The reader's seam onto extraction.
///
/// A protocol so `ArticleReaderModel`'s tests can drive the whole
/// extract-cache-toggle flow without a `WKWebView` — which the unit-test host
/// cannot run at all.
@MainActor
protocol FullTextExtracting: AnyObject {
    /// Local first, then whichever remote services are configured *and* usable.
    /// Order is stable, so the bottom-bar menu doesn't reshuffle itself.
    var availableSources: [ExtractionSource] { get }

    func extract(from url: URL, using source: ExtractionSource) async throws -> ExtractedArticle
}

/// Picks an extractor and runs it.
///
/// Reads the service configuration at call time rather than caching it, so a URL
/// typed into Settings takes effect on the next extraction without anything
/// having to be rebuilt. The API key is fetched from the Keychain here — one
/// call, immediately before the request that needs it — and never handed to
/// anything that persists.
@MainActor
final class FullTextExtractor: FullTextExtracting {

    /// Exposed so the Settings full-text section can show the active version and
    /// drive update and rollback. Extraction reads it through the local
    /// extractor.
    let library: ReadabilityLibrary

    private let settings: ReaderSettings
    private let keys: any ServiceKeyStoring
    private let session: URLSession
    private let local: LocalReadabilityExtractor

    init(
        library: ReadabilityLibrary,
        settings: ReaderSettings,
        keys: any ServiceKeyStoring = KeychainServiceKeyStore(),
        session: URLSession = .shared
    ) {
        self.library = library
        self.settings = settings
        self.keys = keys
        self.session = session
        self.local = LocalReadabilityExtractor(library: library, session: session)
    }

    var availableSources: [ExtractionSource] {
        // A service that's switched on but has no parsable URL isn't usable, and
        // `FullTextServiceSetting.isUsable` is the one place that rule lives.
        [.local] + FullTextService.allCases
            .filter { settings.setting(for: $0).isUsable }
            .map(ExtractionSource.remote)
    }

    func extract(from url: URL, using source: ExtractionSource) async throws -> ExtractedArticle {
        switch source {
        case .local:
            return try await local.extract(from: url)

        case .remote(let service):
            let setting = settings.setting(for: service)
            guard setting.isUsable, let baseURL = setting.url else {
                throw ExtractionError.serviceUnavailable(service.displayName)
            }
            // Full-Text RSS is the only one of the three that accepts a key;
            // `RemoteExtractionService.init` drops one passed to either other,
            // and this doesn't read the Keychain for them at all.
            let apiKey = service == .fiveFilters ? keys.key(for: service) : nil
            let remote = try RemoteExtractionService(
                service: service,
                baseURL: baseURL,
                apiKey: apiKey,
                session: session
            )
            return try await remote.extract(from: url)
        }
    }
}
