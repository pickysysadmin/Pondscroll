//
//  RemoteExtractionService.swift
//  Pondscroll
//

import Foundation

/// One self-hosted extractor, called over its own HTTP shape.
///
/// The three services agree on almost nothing — two endpoints are `GET`, one is
/// a `POST` of JSON to the root; two call the author `author` and one calls it
/// `byline` — so the differences live in `request(for:)` and `Payload`, and
/// everything else is shared.
///
/// Shapes were established against the dev instance rather than assumed:
///
/// - **Full-Text RSS** — `GET {base}/extract.php?url=…&format=json`
/// - **Mercury Parser** — `GET {base}/parser?url=…`
/// - **readability-js** — `POST {base}/` with `{"url": "…"}`
nonisolated struct RemoteExtractionService: ArticleExtracting {

    let service: FullTextService
    let baseURL: URL
    /// **Full-Text RSS only.** Mercury and readability-js accept no key at all,
    /// and `queryItems(for:)` refuses to attach one to either — a key sent to a
    /// service that doesn't want it is a secret leaked into someone else's logs
    /// for no benefit.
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
        session: URLSession = .shared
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
        guard url.scheme?.lowercased() == "https" else {
            throw ExtractionError.insecureScheme(url.scheme ?? "")
        }

        let (data, response) = try await session.data(for: try request(for: url))
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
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
            byline: (payload.byline ?? payload.author)?.nonEmpty
        )
        // Every one of the three answers 200 with a null or empty `content` when
        // it can't find an article, so an empty result is a failure here rather
        // than an empty reader.
        guard !article.isEmpty else { throw ExtractionError.noArticleFound }
        return article
    }

    // MARK: - Requests

    func request(for articleURL: URL) throws -> URLRequest {
        switch service {
        case .fiveFilters, .mercury:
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

        case .readabilityJS:
            var request = URLRequest(url: endpointURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["url": articleURL.absoluteString])
            return request
        }
    }

    /// The service's own path, appended to whatever the user configured — so a
    /// copy hosted under a subdirectory works without a special case.
    private var endpointURL: URL {
        switch service {
        case .fiveFilters: baseURL.appending(path: "extract.php")
        case .mercury: baseURL.appending(path: "parser")
        case .readabilityJS: baseURL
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
        case .mercury, .readabilityJS:
            // No key. Neither service accepts one, and `init` has already
            // dropped anything that was passed.
            break
        }
        return items
    }

    /// The union of the three response shapes.
    ///
    /// One type rather than three because they overlap almost entirely: all
    /// three name the body `content`, Full-Text RSS and Mercury name the author
    /// `author`, and readability-js names it `byline`. Every field is optional
    /// because every service omits at least one of them on a page it couldn't
    /// parse.
    private struct Payload: Decodable {
        let content: String?
        let title: String?
        let author: String?
        let byline: String?
    }
}

private extension String {
    nonisolated var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
