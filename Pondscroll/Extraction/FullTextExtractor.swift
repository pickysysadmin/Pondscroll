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

    /// What the reader runs on a plain tap. Always one of `availableSources`.
    var defaultSource: ExtractionSource { get }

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

    private let settings: AppSettings
    private let keys: any ServiceKeyStoring
    private let session: URLSession
    private let local: LocalReadabilityExtractor

    init(
        library: ReadabilityLibrary,
        settings: AppSettings,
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

    /// The setting, resolved against what's configured right now.
    ///
    /// A stored default whose service has since been switched off or had its
    /// URL cleared falls back to on-device rather than throwing
    /// `serviceUnavailable` on every tap — the setting itself is left alone, so
    /// the choice comes back the moment the service does.
    var defaultSource: ExtractionSource {
        let stored = settings.defaultExtractionSource
        return availableSources.contains(stored) ? stored : .local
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
            // Full-Text RSS is the only one that accepts a key;
            // `RemoteExtractionService.init` drops one passed to Mercury, and
            // this doesn't read the Keychain for it at all.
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
