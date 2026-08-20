//
//  BoundedResponse.swift
//  Pondscroll
//

import Foundation

/// Reads a response body with a ceiling on it.
///
/// **The last unbounded feed-controlled input in the app.** `ItemDTO`
/// `contentHTML` caps what a feed sends, because everything downstream walks the
/// body end to end and the publisher picks its length — but extraction fetches
/// its own body, from a URL the same feed supplied, and that path had no cap at
/// any layer. `URLSession.data(for:)` buffers whatever arrives, `String(data:)`
/// copies it, and the sanitizer's output copies it again, so a page serving a
/// few hundred megabytes cost two to three times that with one tap on Full Text
/// and no confirmation in front of it.
///
/// Milder than the `collapse` case #42 was opened for — the reader is not
/// re-entered at launch, so a kill does not recur — which is why the answer here
/// is a ceiling rather than a rewrite. It is the same argument all the same: the
/// size is the attacker's to choose, so something has to choose it back.
nonisolated enum BoundedResponse {

    /// The ceiling, in bytes.
    ///
    /// Sixteen megabytes is an order of magnitude past the article pages this
    /// was measured against — a heavy news page with its scripts, inline SVG and
    /// tracking runs one to three — and past anything the remote services
    /// return, since their JSON holds the extracted body rather than the page it
    /// came from. It is not a guess at a page's size so much as a number above
    /// which the app stops caring what the page claims to be.
    static let maximumBytes = 16 * 1_024 * 1_024

    /// `URLSession.data(for:delegate:)` with a budget.
    ///
    /// Two checks, because either alone is insufficient. `Content-Length` is
    /// refused before a byte of the body is read, which is what makes an honest
    /// oversized response cheap to turn down — but a server may omit it, send a
    /// chunked response, or simply lie, so the stream is the enforcement and the
    /// header is the shortcut.
    ///
    /// Byte-at-a-time costs about 114 ms per 3 MB against Foundation's own
    /// buffering, measured at `-O`. That sits under a network round trip on the
    /// pages this actually reads, and the only inputs that approach the ceiling
    /// are the ones being refused, where slow is the correct speed.
    static func data(
        for request: URLRequest,
        on session: URLSession,
        delegate: (any URLSessionTaskDelegate)? = nil,
        limit: Int = maximumBytes
    ) async throws -> (Data, HTTPURLResponse) {
        let (stream, response) = try await session.bytes(for: request, delegate: delegate)

        // `guard`, not `if let`: a response that isn't an `HTTPURLResponse` —
        // which a `data:` redirect target produces — would otherwise skip every
        // status check its caller makes and have its body read as the article.
        guard let http = response as? HTTPURLResponse else {
            throw ExtractionError.malformedResponse("the server didn't answer with HTTP")
        }
        if http.expectedContentLength > Int64(limit) {
            throw ExtractionError.responseTooLarge(megabytes: limit / 1_024 / 1_024)
        }

        var bytes: [UInt8] = []
        // Only on a declared length this side of the ceiling — the check above
        // has already refused anything larger, so this cannot be told to
        // allocate more than the budget.
        if http.expectedContentLength > 0 {
            bytes.reserveCapacity(Int(http.expectedContentLength))
        }
        for try await byte in stream {
            bytes.append(byte)
            if bytes.count > limit {
                throw ExtractionError.responseTooLarge(megabytes: limit / 1_024 / 1_024)
            }
        }
        return (Data(bytes), http)
    }
}
