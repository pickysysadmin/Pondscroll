//
//  SummaryBudget.swift
//  Pondscroll
//

import Foundation

/// How much article the on-device model can be given, in one place.
///
/// The plan asked for the window size and the margin to live in a single
/// constant in a single file, so that widening the model on a future OS is one
/// number. It turned out better than that: **the window is a public API.**
/// `SystemLanguageModel.contextSize` reports it, so a model with a larger
/// window on a later OS widens Pondscroll's threshold by itself with nothing
/// to edit. What is left here is
/// the part Apple cannot tell us — how much of that window to keep back — and
/// the fallbacks for when the model can't be asked at all.
///
/// Everything downstream follows from these numbers: the greying-out of the
/// summarize button, the message that explains it, and the pre-check that
/// decides both.
nonisolated enum SummaryBudget {

    /// Room kept back from the context window for the summary the model is
    /// about to write, plus the scaffolding the framework wraps a prompt in.
    ///
    /// The window counts input *and* output together, so spending all of it on
    /// the article leaves nothing to answer with. A three-or-four-sentence
    /// summary is a couple of hundred tokens; the rest is margin, because the
    /// cost of being wrong in this direction is a failed generation on an
    /// article the button said was fine.
    ///
    /// Measured on 27.0 (AFM 3 Core Advanced, 8 192-token window, #75): the
    /// default prompt's summaries ran 125–177 output tokens, and the framework
    /// added a flat 8 tokens to what `tokenCount(for:)` reported. So the default
    /// uses about a sixth of this. The rest is for the prompt being the user's
    /// to edit: "in detail, section by section" wrote past 1 700 tokens and
    /// overran the window anyway. The window caps input and output together, and
    /// running out mid-answer throws `contextSizeExceeded`, which
    /// `ArticleSummarizer` maps.
    static let reservedTokens = 1_024

    /// Used only when `SystemLanguageModel.contextSize` can't be read, which on
    /// a 27.0 deployment target means never. Matches the window the 26.x model
    /// reported. It is deliberately smaller than 27's 8 192, so a fallback errs
    /// towards greying the button out.
    static let fallbackContextSize = 4_096

    /// The estimator's ratio, used **only** when `tokenCount(for:)` throws.
    ///
    /// The plan assumed this was the primary path. It isn't — Foundation Models
    /// has exposed an exact count since 26.4, and Pondscroll deploys to 27.0 — so
    /// this is the backstop for a model that is present but refuses to
    /// tokenize, not the mechanism.
    static let charactersPerToken = 4.0

    /// Private Cloud Compute's window, for when it can't be asked. What it
    /// reported on 27.0 (#76), and the size in Apple's documentation.
    static let cloudContextSize = 32_768

    /// What's left for the article itself.
    static func inputBudget(contextSize: Int) -> Int {
        max(0, contextSize - reservedTokens)
    }

    /// The conservative fallback count. Rounded up, so a text that lands
    /// between two tokens is treated as the larger.
    static func estimatedTokens(in text: String) -> Int {
        // network-rule: a string's length over a constant.
        Int((Double(text.count) / charactersPerToken).rounded(.up))
    }
}

/// The answer to "will this article fit?".
///
/// Carries the numbers as well as the verdict so a diagnostic — or a test at the
/// boundary — can say by how much, rather than only that something was refused.
nonisolated struct SummaryLengthCheck: Equatable, Sendable {

    /// Article plus instructions, exact where the model could count them and
    /// estimated where it couldn't.
    var tokens: Int
    let budget: Int
    /// False when the count came from `SummaryBudget.estimatedTokens`.
    let isExact: Bool
    /// Whose window `budget` is.
    var engine: SummaryEngine = .onDevice

    var fits: Bool { tokens <= budget }

    /// What the reader shows beneath the bar when the button is greyed out.
    /// Deliberately says *why* and *where*, not just "too long".
    var explanation: String {
        switch engine {
        case .onDevice: "This article is too long to summarize on this device."
        case .privateCloud: "This article is too long to summarize, even with Private Cloud Compute."
        }
    }
}
