//
//  StreamIDTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("Stream identifiers")
struct StreamIDTests {

    @Test("Feed streams accept both bare and prefixed ids")
    func feedStreams() {
        #expect(StreamID.feed("2").rawValue == "feed/2")
        #expect(StreamID.feed("feed/2").rawValue == "feed/2")
        #expect(StreamID.feed("2").isFeed)
    }

    @Test("Category streams keep the name unescaped")
    func categoryStreamsHoldRawNames() {
        // Escaping belongs to the request builder. A stream id that arrived
        // pre-encoded would be double-escaped on the wire.
        let stream = StreamID.category("Category&3")
        #expect(stream.rawValue == "user/-/label/Category&3")
        #expect(stream.categoryName == "Category&3")
        #expect(stream.isCategory)
    }

    @Test("Category constructor is idempotent")
    func categoryConstructorIsIdempotent() {
        let once = StreamID.category("Category 1")
        let twice = StreamID.category(once.rawValue)
        #expect(once == twice)
    }

    @Test("State streams aren't mistaken for categories")
    func stateStreamsAreNotCategories() {
        #expect(!StreamID.readingList.isCategory)
        #expect(!StreamID.read.isFeed)
        #expect(StreamID.readingList.categoryName == nil)
    }

    @Test("Decimal ids convert to the long form the app stores")
    func decimalToLongForm() {
        let long = ItemIdentifier.long(fromDecimal: "1785885508354392")
        #expect(long == "tag:google.com,2005:reader/item/00065840df55c158")
    }

    @Test("Long form converts back to decimal")
    func longFormToDecimal() {
        let decimal = ItemIdentifier.decimal(
            fromLong: "tag:google.com,2005:reader/item/00065840df55c158"
        )
        #expect(decimal == "1785885508354392")
    }

    @Test("Identifier conversion round-trips")
    func identifiersRoundTrip() {
        for decimal in ["1", "1785885508354392", "9223372036854775807"] {
            let long = ItemIdentifier.long(fromDecimal: decimal)
            #expect(long != nil)
            #expect(ItemIdentifier.decimal(fromLong: long!) == decimal)
        }
    }

    @Test("Negative ids survive as two's complement hex")
    func negativeIdentifiersRoundTrip() {
        // FreshRSS doesn't mint these, but Google Reader did and other servers
        // implementing the API still can.
        let long = ItemIdentifier.long(fromDecimal: "-1")
        #expect(long == "tag:google.com,2005:reader/item/ffffffffffffffff")
        #expect(ItemIdentifier.decimal(fromLong: long!) == "-1")
    }

    @Test("Canonical form passes long ids through and upgrades decimal ones")
    func canonicalNormalizes() {
        let long = "tag:google.com,2005:reader/item/00065840df55c158"
        #expect(ItemIdentifier.canonical(long) == long)
        #expect(ItemIdentifier.canonical("1785885508354392") == long)
    }

    @Test("Junk identifiers return nil rather than a bogus id")
    func junkIdentifiersFail() {
        #expect(ItemIdentifier.long(fromDecimal: "not-a-number") == nil)
        #expect(ItemIdentifier.decimal(fromLong: "tag:google.com,2005:reader/item/zzzz") == nil)
        #expect(ItemIdentifier.decimal(fromLong: "00065840df55c158") == nil)
    }
}
