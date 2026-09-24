//
//  ArticleSummarizer.swift
//  Pondscroll
//

import Foundation
import FoundationModels

/// Summaries from Apple's on-device model.
///
/// **On-device only.** There is no third-party API surface here and no network
/// call of any kind: `SystemLanguageModel.default` is the model that ships with
/// the OS, and an article's text never leaves the machine to be summarized.
///
/// A fresh `LanguageModelSession` per summary, deliberately. A session carries
/// its transcript, and the transcript counts against the same context window the
/// article does — reusing one across articles would shrink the budget with every
/// summary until a piece that fitted an hour ago no longer did.
@MainActor
final class ArticleSummarizer: ArticleSummarizing {

    private let model: SystemLanguageModel

    init(model: SystemLanguageModel = .default) {
        self.model = model
    }

    var availability: SummaryAvailability { SummaryAvailability(model.availability) }

    /// The window this model actually has, not a number compiled in.
    ///
    /// `contextSize` reports the window of whichever model the OS ships; when
    /// that window grows, the threshold widens with no code change. See
    /// `SummaryBudget`.
    private var contextSize: Int {
        let reported = model.contextSize
        return reported > 0 ? reported : SummaryBudget.fallbackContextSize
    }

    // MARK: - Length

    /// Counts the prompt exactly where the model will answer, and estimates
    /// where it won't.
    ///
    /// `tokenCount(for:)` has been a real API since 26.4 and Pondscroll deploys
    /// to 27.0, so the exact path is the normal one — the plan predates it and
    /// assumed otherwise. The estimate survives only as a backstop for a model
    /// that is present but declines to tokenize; it counts the same two strings
    /// so the two paths can't disagree about *what* is being measured.
    func measure(text: String, instructions: String) async -> SummaryLengthCheck {
        let budget = SummaryBudget.inputBudget(contextSize: contextSize)
        do {
            let promptTokens = try await model.tokenCount(for: text)
            let instructionTokens = try await model.tokenCount(for: Instructions(instructions))
            return SummaryLengthCheck(
                tokens: promptTokens + instructionTokens,
                budget: budget,
                isExact: true
            )
        } catch {
            return SummaryLengthCheck(
                tokens: SummaryBudget.estimatedTokens(in: text)
                    + SummaryBudget.estimatedTokens(in: instructions),
                budget: budget,
                isExact: false
            )
        }
    }

    // MARK: - Generation

    /// Streams the summary, one cumulative snapshot at a time.
    ///
    /// The instructions are the user's from Settings, unmodified. Chunk 7 owns
    /// that string and its default; this reads it and nothing else.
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

    /// Turns the framework's errors into the four the reader knows how to say.
    ///
    /// `exceededContextWindowSize` is caught **regardless** of what the
    /// pre-check decided. The estimate can be wrong — and on the exact path the
    /// model's own accounting of scaffolding may differ from the sum of the two
    /// counts — so this is the backstop the plan asks for rather than a case
    /// that should never fire.
    ///
    /// iOS/macOS 27 replaced `GenerationError` with `LanguageModelError` and
    /// `SystemLanguageModel.Error`. The SDK doesn't say which one the 27
    /// runtime actually throws from `streamResponse`, so both are mapped.
    nonisolated static func mapped(_ error: any Error) -> SummarizationError {
        if let known = error as? SummarizationError { return known }
        if let language = error as? LanguageModelError {
            switch language {
            case .contextSizeExceeded:
                return .articleTooLong
            case .guardrailViolation, .refusal:
                return .guardrailViolation
            default:
                return .generationFailed(language.localizedDescription)
            }
        }
        if let system = error as? SystemLanguageModel.Error {
            switch system {
            case .assetsUnavailable:
                return .unavailable(.modelNotReady)
            @unknown default:
                return .generationFailed(system.localizedDescription)
            }
        }
        return mappedLegacy(error) ?? .generationFailed(error.localizedDescription)
    }

    /// The 26.x error type, deprecated in 27 but possibly still thrown. The
    /// warning is silenced here and only here, so any other use of it still
    /// warns.
    @diagnose(DeprecatedDeclaration, as: ignored)
    nonisolated private static func mappedLegacy(_ error: any Error) -> SummarizationError? {
        if let generation = error as? LanguageModelSession.GenerationError {
            switch generation {
            case .exceededContextWindowSize:
                return .articleTooLong
            case .guardrailViolation, .refusal:
                return .guardrailViolation
            default:
                return .generationFailed(generation.localizedDescription)
            }
        }
        return nil
    }
}
