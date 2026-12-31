//
//  PrivateSession.swift
//  Pondscroll
//

import Foundation

nonisolated extension URLSession {

    /// The one session Pondscroll makes requests with (#135): no cookies, no
    /// cache and no credential storage, on disk or in memory.
    ///
    /// Everything used `.shared`, which writes responses, and requests with
    /// their `Authorization` header, to `Cache.db` in the app's Caches folder,
    /// and keeps every site's cookies from one article to the next. Neither
    /// went away with the account. Ephemeral alone isn't enough: it keeps all
    /// three in memory, which for a session this long-lived is the whole run.
    ///
    /// `scripts/check-network-rules.sh` fails on a session made elsewhere.
    static let keepingNothing = makeKeepingNothing()

    /// - Parameter configuration: carries a caller's own settings, such as a
    ///   test's stub. The three stores are cleared whatever it held.
    static func makeKeepingNothing(
        _ configuration: URLSessionConfiguration = .ephemeral
    ) -> URLSession {
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        // Global Privacy Control, as the reader's web view sends (#136). Set
        // here so no request can leave without it. `withOwnCookies` copies it.
        configuration.httpAdditionalHeaders = (configuration.httpAdditionalHeaders ?? [:])
            .merging(["Sec-GPC": "1"]) { _, new in new }
        // network-rule: the factory itself.
        return URLSession(configuration: configuration)
    }

    /// The same, with a cookie jar of its own that goes when the session does.
    ///
    /// For one article page. Some publishers set a cookie, redirect, and send
    /// the reader round again until it comes back, so with no cookies at all
    /// those pages never load. Kept to one fetch, a cookie can't follow the
    /// reader from article to article. The caller invalidates the session.
    func withOwnCookies() -> URLSession {
        let configuration = configuration
        // Each ephemeral configuration makes a new store, in memory only.
        configuration.httpCookieStorage = URLSessionConfiguration.ephemeral.httpCookieStorage
        configuration.httpShouldSetCookies = true
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        // network-rule: the factory itself.
        return URLSession(configuration: configuration)
    }
}

/// Clears what builds before #135 left in the shared cache and cookie store.
nonisolated enum SharedSessionLeftovers {

    /// Runs at every launch rather than once behind a flag. Nothing uses either
    /// store now, so it's cheap and there's no state to get wrong.
    @concurrent
    static func purge(cache: URLCache = .shared, cookies: HTTPCookieStorage = .shared) async {
        cache.removeAllCachedResponses()
        cookies.removeCookies(since: .distantPast)
    }
}
