//
//  BundledReadabilityTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("Bundled Readability")
struct BundledReadabilityTests {

    /// The real Readability out of the app bundle, not a stub. If it's ever
    /// missing the extractor has nothing to inject.
    // THREAT-MODEL I18
    @Test("The script ships in the app bundle")
    func scriptIsBundled() async throws {
        let text = try await BundledReadability.script()
        #expect(text.contains("function Readability"))
        #expect(text.count > 50_000)
    }

    @Test("A bundle without the script reports it rather than crashing")
    func missingScriptThrows() async throws {
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("empty-\(UUID().uuidString).bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        let bundle = try #require(Bundle(url: empty))

        await #expect(throws: BundledReadability.Failure.scriptMissing) {
            try await BundledReadability.script(in: bundle)
        }
    }
}
