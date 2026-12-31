//
//  GReaderPagingCeilingTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// What bounds the unread-id pull, asserted in the unit the cost is paid in.
///
/// **The gap this closes.** `GReaderClientTests` already drives the fixed
/// behaviour: `unparseablePageStopsPaging` is #44's own payload, and
/// `pagingIsBoundedByRequestCount` proves the request cap works. Neither is
/// repeated here. What neither does is pin the cap at the *production*
/// numbers — both pass explicit `pageSize:` and `maximum:` arguments, so
/// `maxUnreadIDs` and `defaultPageSize` could be changed to anything at all
/// and every existing test would still be green.
///
/// That matters because #44 was not a missing guard. The author anticipated
/// the loop, wrote the comment, and wrote `repeatedContinuationTerminates`.
/// The defect was that **the budget was denominated in accepted ids while the
/// cost was incurred per request** — a units mismatch between two constants,
/// invisible to any test that supplies both constants itself. So this suite
/// takes the defaults and asserts the relationship between them.
///
/// The other half is the degenerate arguments. `maxRequests` is derived by
/// division, `limit:` by subtraction, and both have an argument that makes the
/// arithmetic meaningless — which is the shape of the next one of these.
@Suite("GReader paging — the request ceiling", .serialized)
nonisolated struct GReaderPagingCeilingTests {

    private static let serverURL = URL(string: "https://rss.pickysysadmin.ca")!

    private func makeClient() throws -> GReaderClient {
        try GReaderClient(
            credentials: GReaderCredentials(
                serverURL: Self.serverURL,
                username: "claude",
                password: "api-password"
            ),
            session: StubURLProtocol.makeSession()
        )
    }

    private var idRequestCount: Int {
        StubURLProtocol.requests.filter { $0.path.hasSuffix("stream/items/ids") }.count
    }

    /// A server that answers every id pull from `page`, and `ClientLogin` from
    /// the fixture. Nothing here ever runs out of pages — termination has to
    /// come from the client.
    private func installEndlessServer(
        _ page: @escaping @Sendable (Int) -> String
    ) -> LockedCounter {
        let counter = LockedCounter()
        StubURLProtocol.install { request in
            if request.path.hasSuffix("accounts/ClientLogin") {
                return .ok(Fixture.data("client-login", extension: "txt"))
            }
            return .ok(page(counter.next()))
        }
        return counter
    }

    // MARK: - The ceiling at production numbers

    /// **The test the two constants needed.**
    ///
    /// The adversary here evades the stall guard rather than tripping it: every
    /// page carries one id the client accepts and 999 it discards, with a fresh
    /// cursor. `accepted.isEmpty` is therefore never true and the continuation
    /// never repeats — so every stall guard passes on every page, exactly as
    /// they did for #44. What
    /// stops it is arithmetic: at one id per request, reaching `maxUnreadIDs`
    /// would take 25,000 round trips.
    ///
    /// No `pageSize:` or `maximum:` is passed, deliberately. Raising
    /// `maxUnreadIDs` or lowering `defaultPageSize` without thinking about
    /// their ratio fails here, which is the mistake #44 was.
    // THREAT-MODEL I21
    @Test("At the shipping defaults, a hostile server gets a bounded number of requests")
    func defaultsBoundTheRequestCount() async throws {
        defer { StubURLProtocol.reset() }
        _ = installEndlessServer { index in
            let junk = (0..<999).map { _ in #"{"id":"not-a-number"}"# }.joined(separator: ",")
            return #"{"itemRefs":[{"id":"\#(3_000 + index)"},\#(junk)],"continuation":"c\#(index)"}"#
        }
        let client = try makeClient()

        let pull = try await client.allItemIDs(in: .readingList, excluding: .read)

        // The formula, restated from the constants rather than hardcoded — so
        // this reads as the relationship it is protecting.
        let ceiling = GReaderClient.maxUnreadIDs / GReaderClient.defaultPageSize
            * GReaderClient.requestBudgetMultiplier + 2
        #expect(ceiling == 102)
        #expect(idRequestCount == ceiling)
        // One accepted id per request, and the pull is honest about being
        // partial — `isTruncated` is what keeps read-by-absence from marking
        // the whole cache read against a list that never finished.
        #expect(pull.ids.count == ceiling)
        #expect(pull.isTruncated)
        #expect(pull.discardedIDs == ceiling * 999)
    }

    /// The same ceiling from the other side: a server that is merely *slow* to
    /// run out, rather than hostile, must still not exceed it. This is the
    /// interop half of #44 — a proxy that mangles ids reaches the identical
    /// path with no malice anywhere.
    @Test("A server that never runs out is cut off at the same ceiling")
    func anEndlessHonestServerIsAlsoBounded() async throws {
        defer { StubURLProtocol.reset() }
        _ = installEndlessServer { index in
            let ids = (0..<1_000)
                .map { #"{"id":"\#(4_000_000 + index * 1_000 + $0)"}"# }
                .joined(separator: ",")
            return #"{"itemRefs":[\#(ids)],"continuation":"c\#(index)"}"#
        }
        let client = try makeClient()

        let pull = try await client.allItemIDs(in: .readingList, excluding: .read)

        // Here the id ceiling binds first — 25 full pages — and the request cap
        // is the backstop that was never reached. Both must hold.
        #expect(idRequestCount <= GReaderClient.maxUnreadIDs / GReaderClient.defaultPageSize
            * GReaderClient.requestBudgetMultiplier + 2)
        #expect(pull.ids.count == GReaderClient.maxUnreadIDs)
        #expect(pull.isTruncated)
    }

    // MARK: - Ids the parser refuses

    /// #44's payload across every id form `Int64` rejects.
    ///
    /// `GReaderClientTests.unparseablePageStopsPaging` covers `"not-a-number"`
    /// and the stall guard that stops it. This is the argument sweep: each of
    /// these decodes cleanly as JSON — `ItemRefDTO.id` is a `String` — and is
    /// discarded later by `ItemIdentifier.canonical`, which is what made the
    /// loop reachable at all. A future change to `canonical` that accepts one
    /// of these, or throws on it, shows up here.
    @Test(
        "Every id form the parser refuses terminates the pull",
        arguments: [
            "not-a-number",
            "0x10",                     // hex, which `Int64(_:)` will not take
            "9223372036854775808",      // Int64.max + 1
            "-9223372036854775809",     // Int64.min - 1
            "",                         // empty
            " 42 ",                     // padded
            "42.0",                     // a double
            "4 2",                      // embedded space
            "١٢٣",                       // Eastern Arabic numerals
        ]
    )
    func unparseableIDsTerminate(id: String) async throws {
        defer { StubURLProtocol.reset() }
        // A fresh cursor every page and a non-empty `itemRefs`, so the only
        // guard that can fire is the lack of forward progress.
        _ = installEndlessServer { index in
            #"{"itemRefs":[{"id":"\#(id)"}],"continuation":"c\#(index)"}"#
        }
        let client = try makeClient()

        let pull = try await client.allItemIDs(in: .readingList, excluding: .read)

        #expect(pull.ids.isEmpty, "\(id) should not have been accepted")
        #expect(pull.discardedIDs == 1)
        // One request, not a bounded-but-large number: no progress means stop
        // now, not stop eventually.
        #expect(idRequestCount == 1)
        // And the server still claims more, so the list is incomplete.
        #expect(pull.isTruncated)
    }

    /// The stall guard must not fire on a page that made *some* progress —
    /// servers do send ids in forms this client cannot store, mixed with ones
    /// it can, and refusing to page past the first such page would silently
    /// truncate an honest sync.
    ///
    /// The complement of the sweep above, and the reason the guard is
    /// `accepted.isEmpty` rather than `page.itemRefs.contains(where:)`.
    @Test("One usable id on a page is progress, and paging continues")
    func partialProgressIsStillProgress() async throws {
        defer { StubURLProtocol.reset() }
        _ = installEndlessServer { index in
            let refs = #"{"id":"bad"},{"id":"\#(5_000 + index)"},{"id":"also-bad"}"#
            return index < 3
                ? #"{"itemRefs":[\#(refs)],"continuation":"c\#(index)"}"#
                : #"{"itemRefs":[\#(refs)]}"#
        }
        let client = try makeClient()

        let pull = try await client.allItemIDs(in: .readingList, excluding: .read)

        #expect(pull.ids.count == 4)
        #expect(pull.discardedIDs == 8)
        #expect(idRequestCount == 4)
        // It ran out of continuations rather than out of budget, so the list is
        // complete and read-by-absence may run.
        #expect(!pull.isTruncated)
    }

    /// The interop case the first budget got wrong.
    ///
    /// `n=` is a maximum, not a promise. A server or proxy that trims pages is
    /// not hostile and trips none of the three stall guards — fresh cursor,
    /// non-empty `itemRefs`, ids the parser accepts — so the request cap is the
    /// only thing that can stop it early, and at `maximum / pageSize + 2` it
    /// did: 500 ids per page stopped at 13,500 of 25,000 and reported the
    /// ceiling warning, which names 25,000 and so describes the wrong cause.
    ///
    /// A quarter-full page is the documented slack. Anything shorter than that
    /// is still cut off, and still says so through `isTruncated`.
    @Test(
        "An honest server with short pages still reaches the id ceiling",
        arguments: [1_000, 500, 250]
    )
    func shortPagesStillReachTheCeiling(idsPerPage: Int) async throws {
        defer { StubURLProtocol.reset() }
        _ = installEndlessServer { index in
            let ids = (0..<idsPerPage)
                .map { #"{"id":"\#(8_000_000 + index * idsPerPage + $0)"}"# }
                .joined(separator: ",")
            return #"{"itemRefs":[\#(ids)],"continuation":"c\#(index)"}"#
        }
        let client = try makeClient()

        let pull = try await client.allItemIDs(in: .readingList, excluding: .read)

        #expect(pull.ids.count == GReaderClient.maxUnreadIDs)
        #expect(pull.discardedIDs == 0)
        // Still bounded — the budget is looser, not absent.
        #expect(idRequestCount <= GReaderClient.maxUnreadIDs / GReaderClient.defaultPageSize
            * GReaderClient.requestBudgetMultiplier + 2)
    }

    // MARK: - Degenerate arguments

    /// `maxRequests` is `maximum / max(1, pageSize) * 4 + 2` and `limit:` is
    /// `min(pageSize, maximum - ids.count)`. A zero `pageSize` is a division by
    /// zero in the first and a `n=0` on the wire in the second; the `max(1,)`
    /// is the only thing between this and a trap.
    ///
    /// No server can set `pageSize` — but `allItemIDs` is a method with
    /// defaults, and the next caller to pass a computed page size is the one
    /// this catches.
    @Test("A zero page size neither traps nor loops")
    func zeroPageSizeIsBounded() async throws {
        defer { StubURLProtocol.reset() }
        _ = installEndlessServer { index in
            #"{"itemRefs":[{"id":"\#(6_000 + index)"}],"continuation":"c\#(index)"}"#
        }
        let client = try makeClient()

        let pull = try await client.allItemIDs(
            in: .readingList,
            excluding: .read,
            pageSize: 0,
            maximum: 10
        )

        // `maximum / max(1, 0) * 4 + 2` is 42, and nothing divided by nothing.
        #expect(idRequestCount <= 42)
        #expect(pull.ids.count <= 10)
    }

    /// A page bigger than the whole budget. `limit:` is clamped so the last
    /// page cannot overshoot and be thrown away, and the ceiling is `+ 2`
    /// precisely so a `maximum` smaller than `pageSize` still gets a request.
    @Test("A page size past the ceiling still asks once, and asks for the ceiling")
    func oversizedPageIsClamped() async throws {
        defer { StubURLProtocol.reset() }
        _ = installEndlessServer { index in
            let ids = (0..<5).map { #"{"id":"\#(7_000 + index * 10 + $0)"}"# }.joined(separator: ",")
            return #"{"itemRefs":[\#(ids)],"continuation":"c\#(index)"}"#
        }
        let client = try makeClient()

        let pull = try await client.allItemIDs(
            in: .readingList,
            excluding: .read,
            pageSize: 10_000,
            maximum: 3
        )

        #expect(pull.ids.count == 3)
        #expect(pull.isTruncated)
        let requests = StubURLProtocol.requests.filter { $0.path.hasSuffix("stream/items/ids") }
        #expect(requests.count >= 1)
        // Asked for what the budget allows rather than for the page size — a
        // pull of 10,000 to keep 3 is the round trip the clamp exists to avoid.
        #expect(requests[0].query?.contains("n=3") == true)
    }

    /// A budget of nothing. The loop condition is `ids.count < maximum`, so
    /// this must make no request at all rather than one that is then discarded.
    @Test("A maximum of zero asks for nothing")
    func zeroMaximumMakesNoRequest() async throws {
        defer { StubURLProtocol.reset() }
        _ = installEndlessServer { _ in #"{"itemRefs":[{"id":"1"}],"continuation":"c"}"# }
        let client = try makeClient()

        let pull = try await client.allItemIDs(
            in: .readingList,
            excluding: .read,
            maximum: 0
        )

        #expect(pull.ids.isEmpty)
        #expect(idRequestCount == 0)
    }

    /// A negative budget cannot come from the app, and is here because the
    /// arithmetic — `maximum / pageSize + 2` — is where a negative would turn
    /// a ceiling into a floor.
    @Test("A negative maximum is not a licence to page")
    func negativeMaximumMakesNoRequest() async throws {
        defer { StubURLProtocol.reset() }
        _ = installEndlessServer { _ in #"{"itemRefs":[{"id":"1"}],"continuation":"c"}"# }
        let client = try makeClient()

        let pull = try await client.allItemIDs(
            in: .readingList,
            excluding: .read,
            maximum: -1
        )

        #expect(pull.ids.isEmpty)
        #expect(idRequestCount == 0)
    }

    // MARK: - What the sync engine is told

    /// A truncated pull and a complete one are acted on differently — the
    /// engine only marks-read-by-absence against a list it believes is whole —
    /// so "the loop stopped" is not enough on its own. Every way of stopping
    /// has to report which kind of stop it was.
    // THREAT-MODEL I20
    @Test("Every way of stopping reports whether the list is complete")
    func truncationIsReportedForEveryStop() async throws {
        defer { StubURLProtocol.reset() }

        // Ran out of continuations: complete.
        _ = installEndlessServer { _ in #"{"itemRefs":[{"id":"8001"}]}"# }
        var client = try makeClient()
        var pull = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 5)
        #expect(!pull.isTruncated)

        // Repeated the same continuation: complete, because the server is
        // saying nothing new rather than saying there is more.
        _ = installEndlessServer { _ in
            #"{"itemRefs":[{"id":"8002"}],"continuation":"same"}"#
        }
        client = try makeClient()
        pull = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 5)
        #expect(!pull.isTruncated)

        // Stalled on unparseable ids: incomplete. The server still claims more
        // and this client simply cannot read it.
        _ = installEndlessServer { index in
            #"{"itemRefs":[{"id":"nope"}],"continuation":"c\#(index)"}"#
        }
        client = try makeClient()
        pull = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 5)
        #expect(pull.isTruncated)

        // Claimed a fresh cursor and sent no refs at all: incomplete, for the
        // same reason as unparseable ids. The stop is prompt either way — the
        // difference the client has to get right is what it calls the list it
        // stopped with, because `isTruncated: false` here would hand the sync
        // engine a licence to mark every unnamed unread article read.
        _ = installEndlessServer { index in
            #"{"itemRefs":[],"continuation":"c\#(index)"}"#
        }
        client = try makeClient()
        pull = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 5)
        #expect(pull.isTruncated)
        #expect(pull.ids.isEmpty)

        // The same shape arriving after a good page: the ids already collected
        // are kept, and the list is still incomplete.
        _ = installEndlessServer { index in
            index == 0
                ? #"{"itemRefs":[{"id":"8003"}],"continuation":"c0"}"#
                : #"{"itemRefs":[],"continuation":"c\#(index)"}"#
        }
        client = try makeClient()
        pull = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 5)
        #expect(pull.isTruncated)
        #expect(pull.ids.count == 1)

        // Omitting `itemRefs` entirely decodes to the same empty array, so it
        // has to reach the same verdict.
        _ = installEndlessServer { index in #"{"continuation":"c\#(index)"}"# }
        client = try makeClient()
        pull = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 5)
        #expect(pull.isTruncated)

        // No refs *and* no continuation stays complete: an empty unread list is
        // a legal answer, and trusting it is what the pull is for.
        _ = installEndlessServer { _ in #"{"itemRefs":[]}"# }
        client = try makeClient()
        pull = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 5)
        #expect(!pull.isTruncated)
        #expect(pull.ids.isEmpty)

        // Hit the request ceiling: incomplete.
        _ = installEndlessServer { index in
            #"{"itemRefs":[{"id":"\#(9_000 + index)"}],"continuation":"c\#(index)"}"#
        }
        client = try makeClient()
        pull = try await client.allItemIDs(
            in: .readingList, excluding: .read, pageSize: 5, maximum: 100
        )
        #expect(pull.isTruncated)
    }
}
