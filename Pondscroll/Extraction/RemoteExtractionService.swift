//
//  RemoteExtractionService.swift
//  Pondscroll
//

import Foundation

/// One self-hosted extractor, called over its own HTTP shape.
///
/// Both services are a `GET` with the article URL in the query and both name
/// the author `author`, so the differences left are the path and the key, which
/// live in `endpointURL` and `queryItems(for:)`.
///
/// Shapes were established against the dev instance rather than assumed:
///
/// - **Full-Text RSS** — `GET {base}/extract.php?url=…&format=json`
/// - **Mercury Parser** — `GET {base}/parser?url=…`
nonisolated struct RemoteExtractionService: ArticleExtracting {

    let service: FullTextService
    let baseURL: URL
    /// **Full-Text RSS only.** Mercury accepts no key at all, and
    /// `queryItems(for:)` refuses to attach one to it — a key sent to a service
    /// that doesn't want it is a secret leaked into someone else's logs for no
    /// benefit.
    let apiKey: String?

    private let session: URLSession

    /// Fails when the address isn't `https`. The settings layer already applies
    /// `ServerAddress`'s rule, so this is a second gate rather than the only
    /// one — but the extractor is what actually makes the request, and the
    /// transport rule belongs where the request is built.
    init(
        service: FullTextService,
        baseURL: URL,
        apiKey: String? = nil,
        session: URLSession = .keepingNothing
    ) throws {
        guard baseURL.scheme?.lowercased() == "https" else {
            throw ExtractionError.insecureScheme(baseURL.scheme ?? "")
        }
        self.service = service
        self.baseURL = baseURL
        self.apiKey = (service == .fiveFilters) ? apiKey : nil
        self.session = session
    }

    func extract(from url: URL) async throws -> ExtractedArticle {
        // `insecureArticleLink`, not `insecureScheme`: this is the feed's link,
        // not the address in Settings, and the two need different sentences.
        guard url.scheme?.lowercased() == "https" else {
            throw ExtractionError.insecureArticleLink(url.scheme ?? "")
        }

        // Bounded for the same reason the on-device path is: the service is
        // somebody else's server answering about an attacker-chosen page, and
        // its JSON reaches the decoder before anything has looked at its size.
        let (data, http) = try await BoundedResponse.data(
            for: try request(for: url),
            on: session,
            // The service's address has to be https, so a redirect does too. The
            // refused hop comes back as the redirect, which isn't a 2xx below.
            delegate: RedirectRecorder { $0.scheme?.lowercased() == "https" }
        )
        guard (200..<300).contains(http.statusCode) else {
            throw ExtractionError.httpFailure(status: http.statusCode)
        }

        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw ExtractionError.malformedResponse(error.localizedDescription)
        }

        let article = ExtractedArticle(
            html: payload.content ?? "",
            title: payload.title?.nonEmpty,
            byline: payload.author?.nonEmpty
        )
        // Both answer 200 with a null or empty `content` when they can't find an
        // article, so an empty result is a failure here rather than an empty
        // reader.
        guard !article.isEmpty else { throw ExtractionError.noArticleFound }
        return article
    }

    // MARK: - Requests

    func request(for articleURL: URL) throws -> URLRequest {
        guard var components = URLComponents(
            url: endpointURL,
            resolvingAgainstBaseURL: false
        ) else {
            throw ExtractionError.malformedResponse("bad service address")
        }
        components.queryItems = queryItems(for: articleURL)
        guard let url = components.url else {
            throw ExtractionError.malformedResponse("bad service address")
        }
        return URLRequest(url: url)
    }

    /// The service's own path, appended to whatever the user configured — so a
    /// copy hosted under a subdirectory works without a special case.
    private var endpointURL: URL {
        switch service {
        case .fiveFilters: baseURL.appending(path: "extract.php")
        case .mercury: baseURL.appending(path: "parser")
        }
    }

    private func queryItems(for articleURL: URL) -> [URLQueryItem] {
        var items = [URLQueryItem(name: "url", value: articleURL.absoluteString)]
        switch service {
        case .fiveFilters:
            items.append(URLQueryItem(name: "format", value: "json"))
            if let apiKey, !apiKey.isEmpty {
                items.append(URLQueryItem(name: "key", value: apiKey))
                // Without this, Full-Text RSS answers with a 302 to a URL
                // carrying the key's index and a hash of it — a redirect whose
                // only purpose is to keep the key out of a *published* feed URL.
                // Pondscroll isn't publishing anything, and following it turns
                // one request into two.
                items.append(URLQueryItem(name: "key_redirect", value: "0"))
            }
        case .mercury:
            // No key. Mercury doesn't accept one, and `init` has already
            // dropped anything that was passed.
            break
        }
        return items
    }

    /// The union of both response shapes.
    ///
    /// One type rather than two because they overlap almost entirely — same
    /// `content`, same `title`, same `author`. Every field is optional because
    /// both services omit at least one of them on a page they couldn't parse.
    private struct Payload: Decodable {
        let content: String?
        let title: String?
        let author: String?
    }
}

private extension String {
    nonisolated var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
