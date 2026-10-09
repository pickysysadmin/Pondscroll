//
//  PreparedItemTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("Prepared items")
struct PreparedItemTests {

    @Test("Preparing keeps the input order")
    func orderIsPreserved() async {
        // More items than cores, so the task group refills as tasks finish
        // and they complete out of order.
        let count = ProcessInfo.processInfo.activeProcessorCount * 4 + 3
        let items = (1...Int64(count)).map {
            Sample.item(id: Sample.itemID($0), body: "<p>\($0)</p>")
        }

        let prepared = await PreparedItem.prepare(items)

        #expect(prepared.map(\.dto.id) == items.map(\.id))
        #expect(prepared.map(\.contentHTML) == items.map(\.contentHTML))
    }

    @Test("The prepared body is the sanitized one")
    func bodyIsSanitized() async {
        let item = Sample.item(id: Sample.itemID(1), body: "<p>kept</p><style>h1{display:none}</style>")

        let prepared = await PreparedItem.prepare([item])

        #expect(prepared.first?.contentHTML == item.contentHTML)
        #expect(prepared.first?.contentHTML.contains("<style") == false)
    }

    @Test("An empty batch prepares to nothing")
    func emptyBatch() async {
        #expect(await PreparedItem.prepare([]).isEmpty)
    }
}
