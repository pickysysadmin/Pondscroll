//
//  BundledReadability.swift
//  Pondscroll
//

import Foundation

/// The copy of Mozilla Readability that ships in the app, which the local
/// extractor injects.
///
/// It only ever comes from the bundle. An earlier version could download newer
/// copies from jsDelivr, removed before the first App Store submission because
/// guideline 2.5.2 bars apps from downloading code that changes what they do.
/// Newer versions of Readability now ship in app updates.
nonisolated enum BundledReadability {

    /// The version of `Resources/Readability.js`. Update the two together, or
    /// Settings reports the wrong version.
    static let version = "0.6.0"

    enum Failure: LocalizedError, Equatable {
        /// A build error rather than a runtime one, surfaced instead of crashing
        /// so a broken build doesn't take the reader down with it.
        case scriptMissing

        var errorDescription: String? {
            "The bundled extractor is missing from this build."
        }
    }

    /// `@concurrent` so reading the file stays off the main actor the extractor
    /// runs on.
    @concurrent
    static func script(in bundle: Bundle = .main) async throws -> String {
        guard let url = bundle.url(forResource: "Readability", withExtension: "js"),
              // network-rule: a file in the app bundle.
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw Failure.scriptMissing
        }
        return text
    }
}
