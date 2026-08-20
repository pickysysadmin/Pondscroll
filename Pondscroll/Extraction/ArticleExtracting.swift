//
//  ArticleExtracting.swift
//  Pondscroll
//

import Foundation

/// What an extractor recovered from an article page.
///
/// `html` is a body fragment, not a document: it goes straight into
/// `ReaderDocument.html(body:)` so the extracted view carries the same CSS and
/// typography as the original one.
nonisolated struct ExtractedArticle: Sendable, Equatable {
    let html: String
    let title: String?
    let byline: String?

    /// Whitespace-only content is a failure dressed as a success — both remote
    /// services answer 200 with an empty `content` when they can't find an
    /// article.
    var isEmpty: Bool {
        html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// One extractor. Local Readability deliberately doesn't conform — see
/// `LocalReadabilityExtractor` for why.
nonisolated protocol ArticleExtracting: Sendable {
    func extract(from url: URL) async throws -> ExtractedArticle
}

nonisolated enum ExtractionError: Error, Equatable {
    /// Same transport rule as everywhere else: `https` only, no exceptions and
    /// no upgrade-in-place.
    case insecureScheme(String)
    /// The same rule, broken by the *article's* link rather than by a service
    /// address the user typed. A separate case because it needs a separate
    /// sentence: someone who tapped Full Text on an article never entered an
    /// address and would have no idea what "that service address" refers to.
    case insecureArticleLink(String)
    /// The URL names this device or the network around it. A feed's article
    /// link is arbitrary attacker-supplied text, so it is checked before the
    /// fetch and again at every redirect — see `PrivateNetworkGuard`.
    case privateAddress(String)
    /// A redirect pointed somewhere `PrivateNetworkGuard` refuses, so the chain
    /// was stopped rather than followed. Carries the host it refused: without
    /// it the reader can only say a redirect was blocked, which is no help to
    /// anyone trying to work out whether it was a real attack or their own NAS.
    case blockedRedirect(String)
    /// The article has no link to fetch — some feed items don't.
    case noArticleURL
    case httpFailure(status: Int)
    /// The body ran past `BoundedResponse.maximumBytes`. A feed picks the
    /// article's URL and the page at it picks its own size, so the read is
    /// bounded rather than trusted.
    case responseTooLarge(megabytes: Int)
    case malformedResponse(String)
    /// The extractor ran and found no article body.
    case noArticleFound
    /// The injected script threw, or the page never finished loading.
    case scriptFailed(String)
    case timedOut
    /// A service was chosen that is no longer configured — Settings can be open
    /// beside the reader on iPad and Mac, so this is reachable rather than
    /// theoretical.
    case serviceUnavailable(String)
}

extension ExtractionError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .insecureScheme(let scheme):
            "That service address must start with https:// (got \(scheme)://)."
        case .insecureArticleLink(let scheme):
            "This article's link isn't secure (\(scheme)://), so Pondscroll didn't fetch it."
        case .privateAddress(let host):
            host.isEmpty
                ? "That link has no server name in it, so Pondscroll didn't fetch it."
                : "That link points at a private or local address (\(host)), so Pondscroll didn't fetch it."
        case .blockedRedirect(let host):
            host.isEmpty
                ? "That page redirected to a private or local address, so Pondscroll stopped."
                : "That page redirected to a private or local address (\(host)), so Pondscroll stopped."
        case .noArticleURL:
            "This article has no link to fetch the full text from."
        case .httpFailure(let status):
            "The extractor returned an error (HTTP \(status))."
        case .responseTooLarge(let megabytes):
            "That page is larger than \(megabytes) MB, so Pondscroll stopped reading it."
        case .malformedResponse(let detail):
            "The extractor sent a response Pondscroll couldn't read: \(detail)"
        case .noArticleFound:
            "No article text could be found on that page."
        case .scriptFailed(let detail):
            "Extraction failed on this device: \(detail)"
        case .timedOut:
            "That page took too long to load."
        case .serviceUnavailable(let name):
            "\(name) isn't set up in Settings any more."
        }
    }
}

// MARK: - Sources

/// Which extractor the reader is being asked for.
///
/// `FullTextService` is Chunk 7's *configuration* enum and stays that; this is
/// the choice a user makes at the bottom bar, which has one more case than the
/// configuration does.
nonisolated enum ExtractionSource: Hashable, Sendable, Identifiable {
    case local
    case remote(FullTextService)

    var id: String {
        switch self {
        case .local: "local"
        case .remote(let service): service.rawValue
        }
    }

    /// Rebuilds a source from its `id`, which is how Settings persists the
    /// default one. Fails rather than guessing for an id this build has no
    /// service for — a mirror can hand down a value written by a version that
    /// still had it.
    init?(id: String) {
        if id == "local" {
            self = .local
        } else if let service = FullTextService(rawValue: id) {
            self = .remote(service)
        } else {
            return nil
        }
    }

    var displayName: String {
        switch self {
        case .local: "On This Device"
        case .remote(let service): service.displayName
        }
    }

    /// Distinguishes the two rows in the bottom-bar menu at a glance.
    var systemImage: String {
        switch self {
        case .local: "cpu"
        case .remote: "network"
        }
    }
}
