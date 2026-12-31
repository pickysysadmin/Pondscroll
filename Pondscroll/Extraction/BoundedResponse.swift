//
//  BoundedResponse.swift
//  Pondscroll
//

import Foundation
import os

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
    /// Read in the chunks they arrive in, by a delegate. `URLSession.AsyncBytes`
    /// is less code and was used here first, but it hands over one byte at a
    /// time, and in a debug build that takes minutes for a body near the ceiling
    /// (#135). Sync's answers come through here too, and they're large.
    ///
    /// - Parameter delegate: asked about redirects, and nothing else.
    static func data(
        for request: URLRequest,
        on session: URLSession,
        delegate: (any URLSessionTaskDelegate)? = nil,
        limit: Int = maximumBytes
    ) async throws -> (Data, HTTPURLResponse) {
        let reader = BoundedBodyReader(limit: limit, redirects: delegate)
        // network-rule: this is the bounded read; the reader stops at `limit`.
        let task = session.dataTask(with: request)
        task.delegate = reader
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                reader.start(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// Collects one task's body and cancels it when it passes `limit`.
///
/// Everything it holds is behind the lock, since `URLSession` calls it on its
/// own queue.
nonisolated private final class BoundedBodyReader: NSObject, URLSessionDataDelegate, Sendable {

    typealias Output = (Data, HTTPURLResponse)

    private struct State {
        var continuation: CheckedContinuation<Output, any Error>?
        var response: HTTPURLResponse?
        var body = Data()
        /// The outcome, if it came before `start`. A caller that's already
        /// cancelled cancels the task first, and would otherwise wait for good.
        var early: Result<Output, any Error>?
    }

    private let limit: Int
    private let redirects: (any URLSessionTaskDelegate)?
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(limit: Int, redirects: (any URLSessionTaskDelegate)?) {
        self.limit = limit
        self.redirects = redirects
    }

    func start(_ continuation: CheckedContinuation<Output, any Error>) {
        let early = state.withLock { state in
            if state.early == nil { state.continuation = continuation }
            return state.early
        }
        if let early { continuation.resume(with: early) }
    }

    private var tooLarge: ExtractionError {
        .responseTooLarge(megabytes: limit / 1_024 / 1_024)
    }

    /// The completion-handler spelling for the reason `PublicHostRedirectPolicy`
    /// gives, which is also the one this forwards to.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let decide = redirects?.urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:) else {
            return completionHandler(request)
        }
        decide(session, task, response, request, completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        // `guard`, not `if let`: a response that isn't an `HTTPURLResponse`,
        // which a `data:` redirect target produces, would otherwise skip every
        // status check its caller makes and have its body read as the article.
        guard let http = response as? HTTPURLResponse else {
            finish(.failure(ExtractionError.malformedResponse("the server didn't answer with HTTP")))
            return completionHandler(.cancel)
        }
        if http.expectedContentLength > Int64(limit) {
            finish(.failure(tooLarge))
            return completionHandler(.cancel)
        }
        state.withLock { $0.response = http }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let isOver = state.withLock { state in
            guard state.body.count + data.count <= limit else { return true }
            state.body.append(data)
            return false
        }
        guard isOver else { return }
        finish(.failure(tooLarge))
        dataTask.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error { return finish(.failure(error)) }
        let output = state.withLock { state in state.response.map { (state.body, $0) } }
        guard let output else { return finish(.failure(URLError(.badServerResponse))) }
        finish(.success(output))
    }

    /// Resumes the caller, once. The completion that follows a cut-off read
    /// finds no continuation and does nothing.
    private func finish(_ result: Result<Output, any Error>) {
        let continuation = state.withLock { state in
            defer {
                state.continuation = nil
                state.body = Data()
            }
            if state.continuation == nil, state.early == nil { state.early = result }
            return state.continuation
        }
        continuation?.resume(with: result)
    }
}
