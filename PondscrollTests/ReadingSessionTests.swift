//
//  ReadingSessionTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Issue 32's navigation half: what was on screen has to survive the process
/// being killed while the app is in the background, which means it has to be
/// written down as it changes and read back at launch.
@Suite("Reading session")
struct ReadingSessionTests {

    private func store() -> (ReadingSessionStore, InMemorySettingsStore) {
        let storage = InMemorySettingsStore()
        return (ReadingSessionStore(storage: storage), storage)
    }

    @Test("A launch with nothing stored restores nothing")
    func emptyStoreIsEmptySession() {
        let (session, _) = store()
        #expect(session.load() == .empty)
    }

    @Test("Every scope round trips")
    func scopesRoundTrip() {
        let (session, _) = store()
        // The category id is the real FreshRSS shape: it contains slashes, which
        // is why the encoding splits on the first colon rather than on those.
        let scopes: [ArticleQuery.Scope] = [
            .all,
            .category("user/-/label/Technology"),
            .feed("feed/123"),
        ]

        for scope in scopes {
            session.setScope(scope)
            #expect(session.load().scope == scope)
        }
    }

    @Test("The filter and the open article round trip")
    func filterAndArticleRoundTrip() {
        let (session, _) = store()

        session.setReadFilter(.all)
        session.setOpenArticleID(Sample.itemID(7))

        let loaded = session.load()
        #expect(loaded.readFilter == .all)
        #expect(loaded.openArticleID == Sample.itemID(7))
    }

    @Test("Closing the reader clears the article without touching the scope")
    func clearingTheArticleKeepsTheScope() {
        let (session, _) = store()
        session.setScope(.feed("feed/9"))
        session.setOpenArticleID(Sample.itemID(1))

        session.setOpenArticleID(nil)

        #expect(session.load().openArticleID == nil)
        #expect(session.load().scope == .feed("feed/9"))
    }

    /// The three values have three different owners — `RootView` writes two of
    /// them and `ArticleListModel` the third — so a write of one must not carry
    /// a stale copy of the others back out.
    @Test("Writing one field leaves the other two alone")
    func fieldsAreIndependent() {
        let (session, _) = store()
        session.setScope(.all)
        session.setReadFilter(.all)
        session.setOpenArticleID(Sample.itemID(3))

        session.setScope(.feed("feed/2"))

        let loaded = session.load()
        #expect(loaded.scope == .feed("feed/2"))
        #expect(loaded.readFilter == .all)
        #expect(loaded.openArticleID == Sample.itemID(3))
    }

    /// A value written by a future build, or a truncated one. The launch state
    /// is a worse restore; a crash or a scope pointing at nothing is a bug.
    @Test("Unreadable stored values restore nothing rather than something wrong")
    func garbageIsIgnored() {
        let (session, storage) = store()

        for value in ["", "feed:", "category:", "everything", "Feed:feed/1"] {
            storage.setString(value, forKey: "ca.pickysysadmin.Pondscroll.session.scope")
            #expect(session.load().scope == nil)
        }

        storage.setString("neither", forKey: "ca.pickysysadmin.Pondscroll.session.readFilter")
        #expect(session.load().readFilter == nil)
    }

    /// Removing the account empties the cache, so every id in here names
    /// something that no longer exists.
    @Test("Clearing forgets all three")
    func clearForgetsEverything() {
        let (session, _) = store()
        session.setScope(.category("user/-/label/News"))
        session.setReadFilter(.all)
        session.setOpenArticleID(Sample.itemID(4))

        session.clear()

        #expect(session.load() == .empty)
    }
}
