//
//  SummarySupport.swift
//  PondscrollTests
//

import Foundation
@testable import Pondscroll

/// A stand-in for `ArticleSummarizer`.
///
/// The real one talks to `SystemLanguageModel`, which **no simulator can run** —
/// availability there is `deviceNotEligible`, and the unit tests run in the app
/// host on whatever machine happens to be building. So the reader's
/// measure/stream/cache flow is driven against this and the real model is proved
/// in the running app, the same split Chunk 8 made for `WKWebView`.
@MainActor
final class FakeSummarizer: ArticleSummarizing {

    var availability: SummaryAvailability {
        get {
            availabilityReads += 1
            return answer
        }
        set { answer = newValue }
    }
    private var answer: SummaryAvailability = .available
    private var availabilityReads = 0

    /// Whether anything at all was asked of this model. For Private Cloud
    /// Compute even asking about availability contacts Apple (#76).
    var wasTouched: Bool { availabilityReads > 0 || !measured.isEmpty || !prompts.isEmpty }

    /// What `measure` answers. Defaults to a comfortable fit.
    var lengthCheck = SummaryLengthCheck(tokens: 100, budget: 3_072, isExact: true)

    /// Cumulative snapshots, delivered in order — the shape
    /// `streamResponse(to:)` produces.
    var chunks = ["Short", "Short summary", "Short summary of the article."]

    /// Set to fail the stream instead of yielding.
    var failure: (any Error)?

    /// Hands the test the continuation instead of yielding `chunks`, so a
    /// partial stream can be observed rather than raced against.
    var isManual = false

    private(set) var measured: [(text: String, instructions: String)] = []
    private(set) var prompts: [(text: String, instructions: String)] = []

    private var continuation: AsyncThrowingStream<String, any Error>.Continuation?

    func measure(text: String, instructions: String) async -> SummaryLengthCheck {
        measured.append((text, instructions))
        return lengthCheck
    }

    func summarize(
        text: String,
        instructions: String
    ) -> AsyncThrowingStream<String, any Error> {
        prompts.append((text, instructions))
        if let failure {
            return AsyncThrowingStream { $0.finish(throwing: failure) }
        }
        if isManual {
            return AsyncThrowingStream { continuation in
                self.continuation = continuation
            }
        }
        return AsyncThrowingStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        }
    }

    // MARK: Manual mode

    func emit(_ snapshot: String) { continuation?.yield(snapshot) }
    func finishStream() { continuation?.finish() }
    func failStream(_ error: any Error) { continuation?.finish(throwing: error) }
}

/// Waits for an expectation to become true, or gives up.
///
/// Streaming is the one thing here that genuinely can't be asserted
/// synchronously: the model's task and the test are two suspended things and
/// nothing orders them. A bounded poll fails as a timeout rather than hanging
/// the suite, which is what a `while` loop would do.
@MainActor
func waitUntil(
    timeout: Duration = .seconds(2),
    _ condition: () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return condition()
}
