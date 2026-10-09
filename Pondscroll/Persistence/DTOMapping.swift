//
//  DTOMapping.swift
//  Pondscroll
//

import Foundation

// The only place a network DTO becomes a stored model. Nothing above the store
// should ever read an `ItemDTO` field and assign it to a model property; if a
// mapping rule needs changing, it changes here.

// MARK: - Categories

extension FeedCategory {
    /// Nil for anything that isn't a real FreshRSS folder — state streams, and
    /// the per-article user tags that share the `user/-/label/…` shape.
    convenience init?(_ dto: TagDTO, sortIndex: Int = 0) {
        guard dto.isFolder, let name = dto.name else { return nil }
        self.init(id: dto.id, name: name, isCollapsed: false, sortIndex: sortIndex)
    }

    /// Applies a server refresh, leaving `isCollapsed` alone — the server has no
    /// idea whether the user has the folder open.
    func apply(_ dto: TagDTO, sortIndex: Int) {
        if let name = dto.name { self.name = name }
        self.sortIndex = sortIndex
    }
}

// MARK: - Feeds

extension Feed {
    convenience init(_ dto: SubscriptionDTO, sortIndex: Int = 0) {
        self.init(
            id: dto.id,
            title: dto.title,
            siteURL: dto.htmlURL,
            feedURL: dto.url,
            iconURL: dto.iconURL,
            iconData: nil,
            categoryID: dto.primaryCategoryID,
            sortIndex: sortIndex
        )
    }

    /// Applies a server refresh. `iconData` is left alone unless the icon URL
    /// itself changed — re-downloading a favicon on every sync would be a lot of
    /// requests for an image that almost never moves.
    func apply(_ dto: SubscriptionDTO, sortIndex: Int) {
        title = dto.title
        siteURL = dto.htmlURL
        feedURL = dto.url
        categoryID = dto.primaryCategoryID
        self.sortIndex = sortIndex

        if iconURL != dto.iconURL {
            iconURL = dto.iconURL
            iconData = nil
        }
    }
}

// MARK: - Articles

extension Article {
    /// Nil if the id can't be normalized to the long form the store keys on.
    /// A row keyed on the decimal form would look new on every single sync.
    ///
    /// Takes a `PreparedItem` rather than the bare DTO so the body is the one
    /// already sanitized, and isn't sanitized again here.
    convenience init?(_ item: PreparedItem) {
        let dto = item.dto
        guard let id = ItemIdentifier.canonical(dto.id) else { return nil }
        self.init(
            id: id,
            feedID: dto.feedID,
            title: dto.title ?? "",
            author: dto.author,
            url: dto.url,
            publishedAt: dto.publishedAt,
            // FreshRSS always sends `crawlTimeMsec`. The fallback is for servers
            // that don't, and it's the least-wrong option available: without it
            // the article would have no sync timestamp at all. Bounded at `now`
            // — see `ItemDTO.storedCrawledAt(now:)` for why an unbounded one
            // reaches Mark All Read.
            crawledAt: dto.storedCrawledAt(),
            contentHTML: item.contentHTML,
            isRead: dto.isRead,
            // The crawl date, never `.now`, for an article that arrives already
            // read. The API carries no read timestamp, so this is a guess either
            // way — but it's the guess that puts retention and the read backfill
            // on one clock. Stamping `.now` would give every backfilled article a
            // full retention window from the moment it was fetched, so it would
            // age out, be re-fetched by the next backfill, be stamped `.now`
            // again, and the two would churn against each other forever.
            readAt: dto.isRead ? dto.storedCrawledAt() : nil
        )
    }

    /// Applies a re-fetch to an article already cached.
    ///
    /// **Read state is deliberately not touched.** A content fetch can carry a
    /// server view of read state that predates a tap this device hasn't pushed
    /// yet, and clobbering it here would silently revert the user. Read state
    /// moves through `ArticleStore.setRead` only, driven by the sync engine's
    /// reconciliation once pending operations have been pushed.
    ///
    /// `extractedHTML` and `aiSummary` also survive, since both cost real work
    /// to regenerate and neither depends on anything the server just sent.
    ///
    /// **`readingProgress` survives too, and matters most of the three.** It is
    /// where the user stopped reading; a sync that reset it would take their
    /// place away from them, which is the whole defect Issue 32 reported.
    func apply(_ item: PreparedItem) {
        let dto = item.dto
        feedID = dto.feedID
        title = dto.title ?? ""
        author = dto.author
        url = dto.url
        publishedAt = dto.publishedAt
        if let crawledAt = dto.crawledAt { self.crawledAt = crawledAt }
        contentHTML = item.contentHTML
    }
}
