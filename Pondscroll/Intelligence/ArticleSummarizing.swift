//
//  ArticleSummarizing.swift
//  Pondscroll
//

import Foundation
import FoundationModels

/// The two models that can write a summary. The raw value is stored beside the
/// summary, so don't rename a case.
nonisolated enum SummaryEngine: String, Sendable {
    case onDevice
    /// Apple's servers. The article's text leaves the device.
    case privateCloud
}

/// Which model summarizes, chosen in Settings (#76).
///
/// One choice rather than a switch plus a default, so no combination of the two
/// can be contradictory. The raw value is what's stored.
nonisolated enum SummaryPreference: String, CaseIterable, Identifiable, Sendable {
    /// The default. Nothing leaves the device, and Private Cloud Compute isn't
    /// even asked whether it's available.
    case onDeviceOnly
    /// Private Cloud Compute only for an article the on-device model can't fit.
    case cloudForLongArticles
    /// Private Cloud Compute, with the on-device model for when it can't be
    /// reached or its daily limit is used up.
    case cloudFirst

    var id: String { rawValue }

    var allowsCloud: Bool { self != .onDeviceOnly }

    /// Short enough for an iPhone's picker row. The text below it in Settings
    /// says "Private Cloud Compute" in full.
    var displayName: String {
        switch self {
        case .onDeviceOnly: "This Device Only"
        case .cloudForLongArticles: "Private Cloud for Long Articles"
        case .cloudFirst: "Private Cloud First"
        }
    }
}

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

    init(_ availability: PrivateCloudComputeLanguageModel.Availability) {
        switch availability {
        case .available:
            self = .available
        case .unavailable(.deviceNotEligible):
            self = .deviceNotEligible
        case .unavailable(.systemNotReady):
            self = .modelNotReady
        case .unavailable:
            self = .unknown
        @unknown default:
            self = .unknown
        }
    }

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

    /// Private Cloud Compute couldn't be reached: no network (#76).
    case cloudUnreachable

    /// Private Cloud Compute is down.
    case cloudUnavailable

    /// The reader's daily allowance is used up. Apple sets it per person, and
    /// doesn't always say when it resets.
    case cloudLimitReached(resetDate: Date?)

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
        case .cloudUnreachable:
            "Private Cloud Compute couldn't be reached. Check your connection and try again."
        case .cloudUnavailable:
            "Private Cloud Compute isn't available right now. Try again later."
        case .cloudLimitReached(let resetDate?):
            "You've reached today's Private Cloud Compute limit. It resets \(resetDate.formatted(date: .abbreviated, time: .shortened))."
        case .cloudLimitReached(nil):
            "You've reached today's Private Cloud Compute limit. Try again tomorrow."
        case .generationFailed(let detail):
            "The summary couldn't be generated: \(detail)"
        }
    }
}

extension SummarizationError {

    /// Whether the on-device model should have a go after Private Cloud Compute
    /// failed this way (#76). Only the failures that say nothing about the
    /// article: a refusal or an unsupported language would fail there too.
    var isCloudOutage: Bool {
        switch self {
        case .cloudUnreachable, .cloudUnavailable, .cloudLimitReached: true
        default: false
        }
    }
}

// MARK: - The seam

/// One summarizer: the on-device model, or Private Cloud Compute (#76).
/// `ArticleSummaryModel` decides which gets an article.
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
