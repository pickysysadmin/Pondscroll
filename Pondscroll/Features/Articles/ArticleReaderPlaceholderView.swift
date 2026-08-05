//
//  ArticleReaderPlaceholderView.swift
//  Pondscroll
//

import SwiftUI

/// Scaffolding standing in for Pane 3. **Chunk 6 replaces it** with the
/// `WKWebView` reader, its header, its bottom bar and its typography controls.
///
/// Chunk 5 replaced the list half of the old `ArticleListPlaceholderView`; this
/// is the half that survived, unchanged.
///
/// Deliberately inert: **no read-state change on open**. Marking read on open is
/// Chunk 6's, and it goes through `PendingOperationQueue`, never
/// `ArticleStore.setRead` — a store write with no queued push is reverted by the
/// next sync's read-by-absence pass. Pane 2's sticky-read behaviour is already
/// in place and waiting for it: opening an article makes it sticky, so the row
/// will stay visible and highlighted once Chunk 6 starts marking it read.
struct ArticleReaderPlaceholderView: View {

    @Environment(AppEnvironment.self) private var environment
    let articleID: String

    @State private var article: ArticleSnapshot?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.medium) {
                if let article {
                    Text(article.title)
                        .font(Typography.listTitle)
                        .foregroundStyle(Palette.primaryText)
                    Text(article.publishedAt.formatted(date: .long, time: .shortened))
                        .font(Typography.listSubtitle)
                        .foregroundStyle(Palette.secondaryText)
                    // Plain text on purpose — rendering feed HTML needs a real
                    // web view, which is Chunk 6's job.
                    Text(article.contentHTML)
                        .font(.body)
                        .foregroundStyle(Palette.primaryText)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.large)
        }
        .accessibilityIdentifier("reader.root")
        .navigationTitle(article?.title ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            article = try? await environment.store.article(id: articleID)
        }
    }
}
