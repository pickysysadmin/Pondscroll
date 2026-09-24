//
//  ArticleSummarizing.swift
//  Pondscroll
//

import Foundation
import FoundationModels

/// Whether the on-device model can be used, and why not when it can't.
///
/// Pondscroll's own type rather than `SystemLanguageModel.Availability` for two
/// reasons: the reasons need user-facing wording that Apple's enum doesn't
/// carry, and a case this build doesn't recognise has to degrade to "not
/// available" rather than failing to compile against a later SDK.
nonisolated enum SummaryAvailability: Equatable, Sendable {

    case available
    /// The hardware can't run Apple Intelligence at all — every simulator, and
    /// any Intel Mac or pre-A17 iPhone.
    case deviceNotEligible
    /// Eligible hardware with the feature switched off in Settings.
    case appleIntelligenceNotEnabled
    /// Enabled, but the assets aren't downloaded or the device is busy. The one
    /// reason that resolves on its own.
    case modelNotReady
    /// A reason added after this build shipped.
    case unknown

    init(_ availability: SystemLanguageModel.Availability) {
        switch availability {
        case .available:
            self = .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: self = .deviceNotEligible
            case .appleIntelligenceNotEnabled: self = .appleIntelligenceNotEnabled
            case .modelNotReady: self = .modelNotReady
            @unknown default: self = .unknown
            }
        @unknown default:
            self = .unknown
        }
    }

    var isAvailable: Bool { self == .available }

    /// Shown only where the reason is worth stating — the Settings summaries
    /// section. The bottom bar hides the button instead of explaining itself,
    /// per the plan: a dead control that argues with you is worse than no
    /// control.
    var message: String? {
        switch self {
        case .available:
            nil
        case .deviceNotEligible:
            "This device can't run Apple Intelligence, so article summaries are unavailable."
        case .appleIntelligenceNotEnabled:
            "Turn on Apple Intelligence in System Settings to summarize articles."
        case .modelNotReady:
            "Apple Intelligence is still getting ready. Summaries will work shortly."
        case .unknown:
            "Apple Intelligence isn't available on this device right now."
        }
    }
}

// MARK: - Errors

nonisolated enum SummarizationError: Error, Equatable {

    /// Checked before every run, not only at launch: `modelNotReady` resolves
    /// on its own and Apple Intelligence can be switched off while the app is
    /// open.
    case unavailable(SummaryAvailability)

    /// The pre-check refused it, or the model did. Both land here so the reader
    /// says one thing either way.
    case articleTooLong

    /// Nothing to summarize — a feed item with an empty body and no extraction.
    case emptyArticle

    /// The model declined on safety grounds. Its own case because it isn't a
    /// malfunction and shouldn't read like one; a security feed carries plenty
    /// of text that trips a guardrail.
    case guardrailViolation

    /// The article is in a language the model doesn't handle. A property of
    /// the article, not a fault — the framework's own text tells the reader to
    /// "try a different language or locale", which they can't.
    case unsupportedLanguage

    /// Rate limited: too many requests in a short window. Clears on its own.
    case busy

    case timedOut

    case generationFailed(String)
}

extension SummarizationError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .unavailable(let availability):
            availability.message ?? "Apple Intelligence isn't available on this device."
        case .articleTooLong:
            "This article is too long to summarize on this device."
        case .emptyArticle:
            "There's no article text to summarize."
        case .guardrailViolation:
            "Apple Intelligence declined to summarize this article."
        case .unsupportedLanguage:
            "Apple Intelligence can't summarize articles in this language yet."
        case .busy:
            "Apple Intelligence is busy. Try again in a moment."
        case .timedOut:
            "Apple Intelligence took too long to respond. Try again."
        case .generationFailed(let detail):
            "The summary couldn't be generated: \(detail)"
        }
    }
}

// MARK: - The seam

/// One summarizer.
///
/// A protocol for the same reason `FullTextExtracting` is one: the concrete
/// implementation drives a system service the unit-test target cannot reach —
/// every simulator reports `deviceNotEligible` — so the reader's
/// measure/stream/cache flow is tested against a fake and the real model is
/// proved in the running app.
///
/// `@MainActor` to match the rest of the reader's collaborators. Generation is
/// `async` and the framework does its work off this actor regardless.
@MainActor
protocol ArticleSummarizing: AnyObject {

    /// Read fresh at each use rather than cached at launch.
    var availability: SummaryAvailability { get }

    /// The length pre-check. Exact where the model can count tokens, estimated
    /// where it can't — `SummaryLengthCheck.isExact` says which.
    ///
    /// Takes the instructions as well as the article because both share one
    /// context window, and a long custom system prompt eats into what's left
    /// for the text.
    func measure(text: String, instructions: String) async -> SummaryLengthCheck

    /// Cumulative snapshots of the summary as it generates: each element is the
    /// whole summary so far, not a delta, which is what the framework's
    /// `streamResponse(to:)` yields and what a `Text` view wants to show.
    func summarize(text: String, instructions: String) -> AsyncThrowingStream<String, any Error>
}
