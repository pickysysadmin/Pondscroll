//
//  GReaderEndpoint.swift
//  Pondscroll
//

import Foundation

/// Percent-encoding for GReader parameters.
///
/// `URLComponents.queryItems` is not usable here: `&` is a member of
/// `.urlQueryAllowed`, so a category named `Category&3` would be written through
/// unescaped and split the query in half. Encoding to the unreserved set by hand
/// is the only way to get `user/-/label/Category&3` across intact.
nonisolated enum GReaderFormEncoding {
    /// RFC 3986 unreserved characters. Everything else — including `/`, `&`,
    /// space and `,` — is escaped.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    /// Encodes ordered pairs. Order is preserved and duplicate names are kept,
    /// which `stream/items/contents` depends on — it takes a repeated `i=`.
    static func query(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&")
    }
}

/// Builds `URLRequest`s for one FreshRSS server.
///
/// Holds no session state — the actor owns tokens. This type exists so URL
/// shapes and encoding can be tested without a network round trip.
nonisolated struct GReaderEndpoint: Sendable, Equatable {

    /// The user-supplied server root, e.g. `https://rss.pickysysadmin.ca/`.
    let serverURL: URL

    /// `<server>/api/greader.php` — the script every path hangs off.
    let apiRoot: URL

    /// Validates the server URL and derives the API root.
    ///
    /// - Throws: `GReaderError.insecureScheme` for anything but `https`, per the
    ///   transport decision. There is no opt-out and no ATS exception.
    init(serverURL: URL) throws {
        guard let scheme = serverURL.scheme?.lowercased() else {
            throw GReaderError.malformedServerURL(serverURL.absoluteString)
        }
        guard scheme == "https" else {
            throw GReaderError.insecureScheme(scheme)
        }
        // A host or port that can't be read clearly is refused here, because
        // `URLSession` would still connect somewhere (#135).
        guard WebOrigin(serverURL) != nil else {
            throw GReaderError.malformedServerURL(serverURL.absoluteString)
        }

        self.serverURL = serverURL

        // A user may paste the bare host, the greader script, or anything in
        // between; normalize all of them to the same root.
        let path = serverURL.path
        if path.hasSuffix("/api/greader.php") {
            apiRoot = serverURL
        } else {
            apiRoot = serverURL
                .appending(path: "api", directoryHint: .notDirectory)
                .appending(path: "greader.php", directoryHint: .notDirectory)
        }
    }

    /// Convenience for the common case of a string typed into Settings.
    init(serverURLString: String) throws {
        let trimmed = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme != nil else {
            throw GReaderError.malformedServerURL(serverURLString)
        }
        try self.init(serverURL: url)
    }

    // MARK: Paths

    /// `POST accounts/ClientLogin` — the only endpoint outside `/reader/api/0/`.
    func clientLogin(username: String, password: String) -> URLRequest {
        var request = URLRequest(url: apiRoot.appending(path: "accounts/ClientLogin"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(
            GReaderFormEncoding.query([("Email", username), ("Passwd", password)]).utf8
        )
        return request
    }

    /// A `GET` under `/reader/api/0/`. `output=json` is added for every path
    /// that supports it; `token` is the one that doesn't, and passes `json: false`.
    func get(_ path: String, query pairs: [(String, String)] = [], json: Bool = true) -> URLRequest {
        var all = pairs
        if json { all.append(("output", "json")) }

        var components = URLComponents(
            url: apiRoot.appending(path: "reader/api/0/\(path)"),
            resolvingAgainstBaseURL: false
        )!
        if !all.isEmpty {
            components.percentEncodedQuery = GReaderFormEncoding.query(all)
        }

        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        return request
    }

    /// A `POST` under `/reader/api/0/`. The edit token goes in the body as `T`,
    /// not in a header — that's what FreshRSS reads.
    func post(_ path: String, form pairs: [(String, String)], editToken: String?) -> URLRequest {
        var components = URLComponents(
            url: apiRoot.appending(path: "reader/api/0/\(path)"),
            resolvingAgainstBaseURL: false
        )!
        components.percentEncodedQuery = GReaderFormEncoding.query([("output", "json")])

        var body = pairs
        if let editToken { body.append(("T", editToken)) }

        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(GReaderFormEncoding.query(body).utf8)
        return request
    }
}
