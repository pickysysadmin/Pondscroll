//
//  PreparedItem.swift
//  Pondscroll
//

import Foundation

/// An item with its body already filtered, which is the only form the store
/// will take.
///
/// `ItemDTO.contentHTML` prunes and sanitizes every time it's read, and that
/// work is ~90 % of an upsert. Run inside `SwiftDataStore`, it ran serially and
/// held the store the whole time, so on a first sync of a few thousand articles
/// Pane 2 loads, reader opens and sidebar counts all waited seconds behind the
/// sanitizer. `prepare(_:)` does it before the store, across cores, and the
/// store copies out the finished string.
///
/// **The sanitizer is a security boundary (#55, #70), so a body can't get in
/// without passing it.** The only initializer reads `contentHTML`, both stored
/// properties are `let`, and `ArticleStore.upsert`, the one ingest path,
/// accepts nothing else. Any new way of getting articles into the store has to
/// build one of these, and so has to filter the body.
nonisolated struct PreparedItem: Sendable {
    let dto: ItemDTO
    /// `dto.contentHTML`, computed once. `DTOMapping` reads this and never the
    /// DTO's own property, so a body isn't filtered twice.
    let contentHTML: String

    init(_ dto: ItemDTO) {
        self.dto = dto
        contentHTML = dto.contentHTML
    }

    /// `items` prepared in parallel, in the same order.
    ///
    /// No more than one task per core runs at a time. A body can be up to
    /// `ItemDTO.maximumContentCharacters` (4 MB), so starting all 100 of a
    /// content batch at once could hold 100 copies of that in memory.
    ///
    /// `@concurrent` because under approachable concurrency a plain nonisolated
    /// async function runs on its caller's actor, which would put the work back
    /// on the sync engine or the main actor.
    @concurrent
    static func prepare(_ items: [ItemDTO]) async -> [PreparedItem] {
        guard items.count > 1 else { return items.map(PreparedItem.init) }
        let width = max(1, ProcessInfo.processInfo.activeProcessorCount)

        return await withTaskGroup(of: (Int, PreparedItem).self) { group in
            var prepared = [PreparedItem?](repeating: nil, count: items.count)
            var next = 0
            while next < min(width, items.count) {
                let index = next
                group.addTask { (index, PreparedItem(items[index])) }
                next += 1
            }
            while let (index, item) = await group.next() {
                prepared[index] = item
                if next < items.count {
                    let index = next
                    group.addTask { (index, PreparedItem(items[index])) }
                    next += 1
                }
            }
            // Every index was submitted exactly once and the group was drained,
            // so nothing is nil here.
            return prepared.compactMap { $0 }
        }
    }
}
