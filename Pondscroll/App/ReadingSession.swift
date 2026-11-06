//
//  ReadingSession.swift
//  Pondscroll
//

import Foundation

/// Where the user was, so a launch can put them back there.
///
/// **This is the half of Issue 32 that isn't a scroll offset.** iOS suspends an
/// app the moment it goes to the background and kills it whenever it wants the
/// memory back — a reader holding a `WKWebView` full of images is a large,
/// obvious target — and what comes back is a cold launch, not the app that was
/// switched away from. Nothing about `RootView`'s `@State` survives that, so the
/// three values that say what was on screen are written down as they change.
///
/// **Device-local, deliberately, and not part of `AppSettings`.** Every setting
/// is mirrored through iCloud because a preference belongs to the person; this
/// belongs to the screen in front of them. Two devices reading two articles are
/// not in disagreement, and mirroring would make them fight over one slot. It is
/// stored through `SettingsStoring` all the same, because that seam is what lets
/// a test hold the values in memory and what points a UI-test run at its own
/// scratch suite.
///
/// The sticky article is deliberately absent: restoring `openArticleID` pushes
/// the reader, and `ArticleListView` already makes a push the thing that sets
/// `ArticleListModel.stickyArticleID`. Storing it as well would be a second
/// copy of a fact the first one implies.
nonisolated struct ReadingSession: Sendable, Equatable {
    /// Pane 1's selection. Nil means the app was last on the launch state, where
    /// no row is selected and the detail column falls back to unread.
    var scope: ArticleQuery.Scope?
    /// Pane 2's bottom-bar filter.
    var readFilter: ArticleQuery.ReadFilter?
    /// The article Pane 3 had open, if any.
    var openArticleID: String?

    static let empty = ReadingSession()
}

/// Reads and writes `ReadingSession` one field at a time.
///
/// **Granular setters rather than one `save(_:)`.** Three different owners write
/// this — `RootView` owns the scope and the open article, `ArticleListModel`
/// owns the filter — and a whole-struct save from any of them would need to
/// read the other two back first, which is a lost update waiting for a race that
/// is hard to see and harder to test.
nonisolated struct ReadingSessionStore: Sendable {

    private enum Key {
        static let scope = "ca.pickysysadmin.Pondscroll.session.scope"
        static let readFilter = "ca.pickysysadmin.Pondscroll.session.readFilter"
        static let openArticle = "ca.pickysysadmin.Pondscroll.session.openArticle"
    }

    private let storage: any SettingsStoring

    init(storage: any SettingsStoring) {
        self.storage = storage
    }

    func load() -> ReadingSession {
        ReadingSession(
            scope: storage.string(forKey: Key.scope).flatMap(Self.scope(from:)),
            readFilter: storage.string(forKey: Key.readFilter).flatMap(Self.filter(from:)),
            openArticleID: storage.string(forKey: Key.openArticle)
        )
    }

    func setScope(_ scope: ArticleQuery.Scope?) {
        storage.setString(scope.map(Self.string(from:)), forKey: Key.scope)
    }

    func setReadFilter(_ filter: ArticleQuery.ReadFilter) {
        storage.setString(Self.string(from: filter), forKey: Key.readFilter)
    }

    func setOpenArticleID(_ id: String?) {
        storage.setString(id, forKey: Key.openArticle)
    }

    /// Called when the cache is emptied. Every value here names something that
    /// has just stopped existing — a feed of an account that was removed, an
    /// article id from a different server — so keeping any of it would restore
    /// a reader onto a row that isn't there.
    func clear() {
        setScope(nil)
        setOpenArticleID(nil)
        storage.setString(nil, forKey: Key.readFilter)
    }

    // MARK: - Encoding

    /// A string rather than `Codable`, because `SettingsStoring` stores strings
    /// and the two ids being wrapped are already strings. The prefix is what
    /// keeps `feed/123` and a category apart; ids contain `/` freely and never a
    /// leading `feed:` or `category:`, so splitting on the first colon is
    /// unambiguous.
    private static func string(from scope: ArticleQuery.Scope) -> String {
        switch scope {
        case .all: "all"
        case .category(let id): "category:\(id)"
        case .feed(let id): "feed:\(id)"
        }
    }

    /// Nil for anything this build doesn't recognise — an empty value, or a
    /// scope written by a future version. The caller falls back to the launch
    /// state, which is a worse restore and not a broken app.
    private static func scope(from string: String) -> ArticleQuery.Scope? {
        if string == "all" { return .all }
        if let id = string.dropPrefix("category:") { return .category(String(id)) }
        if let id = string.dropPrefix("feed:") { return .feed(String(id)) }
        return nil
    }

    private static func string(from filter: ArticleQuery.ReadFilter) -> String {
        switch filter {
        case .unread: "unread"
        case .all: "all"
        }
    }

    private static func filter(from string: String) -> ArticleQuery.ReadFilter? {
        switch string {
        case "unread": .unread
        case "all": .all
        default: nil
        }
    }
}

private nonisolated extension String {
    /// The remainder after `prefix`, or nil if it isn't there. Nil rather than
    /// an empty string for a bare prefix: `category:` with no id is not a scope.
    func dropPrefix(_ prefix: String) -> Substring? {
        guard hasPrefix(prefix), count > prefix.count else { return nil }
        return dropFirst(prefix.count)
    }
}
