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

    // THREAT-MODEL I25
    @Test("An off-spelled long id is re-canonicalised, not trusted")
    func canonicalRepairsLongFormSpelling() {
        let canonical = "tag:google.com,2005:reader/item/00065840df55c158"
        // Unpadded and uppercase both name the same item as the decimal id
        // `stream/items/ids` returns for it. Passed through verbatim they become
        // store keys the ids path can never produce: every arriving article gets
        // marked read on the spot by `reconcile`, and every body re-downloads on
        // every sync forever, with no warning — `discardedIDs` only counts
        // ids-endpoint strings that fail `Int64()`.
        #expect(ItemIdentifier.canonical("tag:google.com,2005:reader/item/65840df55c158")
                == canonical)
        #expect(ItemIdentifier.canonical("tag:google.com,2005:reader/item/00065840DF55C158")
                == canonical)
        #expect(ItemIdentifier.canonical("tag:google.com,2005:reader/item/0000000000000001")
                == ItemIdentifier.canonical("1"))
        // The canonical spelling still comes back unchanged.
        #expect(ItemIdentifier.canonical(canonical) == canonical)
        // And a negative id still round-trips through the repair.
        #expect(ItemIdentifier.canonical("tag:google.com,2005:reader/item/FFFFFFFFFFFFFFFF")
                == "tag:google.com,2005:reader/item/ffffffffffffffff")
    }

    @Test("Junk identifiers return nil rather than a bogus id")
    func junkIdentifiersFail() {
        #expect(ItemIdentifier.long(fromDecimal: "not-a-number") == nil)
        #expect(ItemIdentifier.decimal(fromLong: "tag:google.com,2005:reader/item/zzzz") == nil)
        #expect(ItemIdentifier.decimal(fromLong: "00065840df55c158") == nil)
        // A long-form id whose hex doesn't parse is now refused rather than
        // stored under a key nothing else can produce.
        #expect(ItemIdentifier.canonical("tag:google.com,2005:reader/item/zzzz") == nil)
        #expect(ItemIdentifier.canonical("tag:google.com,2005:reader/item/") == nil)
        #expect(ItemIdentifier.canonical("tag:google.com,2005:reader/item/1ffffffffffffffff") == nil)
    }
}
