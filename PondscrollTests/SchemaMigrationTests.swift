//
//  SchemaMigrationTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import SwiftData
@testable import Pondscroll

/// Opens a cache an earlier version wrote.
///
/// When that fails, `AppEnvironment` falls back to a cache in memory and the
/// reader loses theirs at every quit, so each shipped shape needs a file here.
@Suite("Schema migration")
struct SchemaMigrationTests {

    /// The file was written by 1.0.2's own models on 2026-12-31, not by
    /// `PondscrollSchemaV1`, so this also proves that the frozen copy matches.
    @Test("A 1.0.2 cache opens with everything in it (#76)")
    func opensShippedStore() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "store.sqlite")
        try Fixture.data("store-1.0.2", extension: "sqlite").write(to: file)

        let container = try PondscrollSchema.container(ModelConfiguration(url: file))
        let store = SwiftDataStore(modelContainer: container)
        let article = try #require(try await store.article(id: Sample.itemID(1)))

        #expect(article.title == "Kept")
        #expect(article.isRead)
        #expect(article.readingProgress == 0.5)
        #expect(article.aiSummary == "A summary from 1.0.2.")
        // There was only one model then.
        #expect(article.aiSummaryEngine == .onDevice)

        try await store.setAISummary("New.", by: .privateCloud, id: article.id)
        #expect(try await store.article(id: article.id)?.aiSummaryEngine == .privateCloud)
    }
}
