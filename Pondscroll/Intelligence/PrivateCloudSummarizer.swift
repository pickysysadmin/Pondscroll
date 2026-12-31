//
//  PrivateCloudSummarizer.swift
//  Pondscroll
//

import Foundation
import FoundationModels

/// Summaries from Apple's larger model on Private Cloud Compute (#76).
///
/// **This sends the article's text and the summary instructions to Apple.** Only
/// `ArticleSummaryModel` calls it, and only while the reader's
/// `SummaryPreference` allows it.
///
/// **Built only with `PONDSCROLL_PCC`.** Without Apple's entitlement `availability`
/// still says `.available`, and the first request then crashes the app rather
/// than throwing, so nothing at runtime can tell. `AppEnvironment` leaves this
/// out of a build that hasn't got it.
@MainActor
final class PrivateCloudSummarizer: ArticleSummarizing {

    /// Lazy, because creating it already contacts Apple to check that the app may
    /// use it. A reader who never turns this on never causes that.
    private lazy var model = PrivateCloudComputeLanguageModel()
    /// Counts tokens. Private Cloud Compute has no tokenizer to ask, and the
    /// on-device model's own count is closer than a guess from the length.
    private let counter: any ArticleSummarizing
    private var contextSize: Int?

    init(counter: any ArticleSummarizing) {
        self.counter = counter
    }

    var availability: SummaryAvailability { SummaryAvailability(model.availability) }

    /// Never exact, because the count is another model's.
    func measure(text: String, instructions: String) async -> SummaryLengthCheck {
        let counted = await counter.measure(text: text, instructions: instructions)
        if contextSize == nil, let reported = try? await model.contextSize, reported > 0 {
            contextSize = reported
        }
        return SummaryLengthCheck(
            tokens: counted.tokens,
            budget: SummaryBudget.inputBudget(
                contextSize: contextSize ?? SummaryBudget.cloudContextSize
            ),
            isExact: false,
            engine: .privateCloud
        )
    }

    /// The same shape as `ArticleSummarizer.summarize`, and a fresh session per
    /// summary for the same reason.
    ///
    /// **Doesn't check `quotaUsage` first**, though Apple's guide suggests it. On
    /// 27.3 it said the limit was reached while requests still worked, so checking
    /// it turned the feature off for nothing. Apple refuses a request that really
    /// is over, and `mapped` handles that.
    func summarize(
        text: String,
        instructions: String
    ) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                do {
                    let availability = self.availability
                    guard availability.isAvailable else {
                        throw SummarizationError.unavailable(availability)
                    }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { throw SummarizationError.emptyArticle }

                    let session = LanguageModelSession(
                        model: self.model,
                        instructions: instructions
                    )
                    for try await snapshot in session.streamResponse(to: trimmed) {
                        continuation.yield(snapshot.content)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.mapped(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Its own three errors, and `ArticleSummarizer.mapped` for the ones every
    /// model shares.
    nonisolated static func mapped(_ error: any Error) -> SummarizationError {
        guard let cloud = error as? PrivateCloudComputeLanguageModel.Error else {
            return ArticleSummarizer.mapped(error)
        }
        switch cloud {
        case .networkFailure:
            return .cloudUnreachable
        case .serviceUnavailable:
            return .cloudUnavailable
        case .quotaLimitReached(let limit):
            return .cloudLimitReached(resetDate: limit.resetDate)
        @unknown default:
            return .generationFailed(cloud.localizedDescription)
        }
    }
}
