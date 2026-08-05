//
//  ArticleListPlaceholderView.swift
//  Pondscroll
//

import SwiftUI

/// Scaffolding standing in for Pane 2 and Pane 3.
///
/// **Chunk 5 replaces this list and Chunk 6 replaces the reader.** It exists at
/// all because Chunk 4's verification is the iPad case that motivated the
/// project — open an article, background the app, return, rotate — and that
/// can't be checked against an empty detail column.
///
/// Deliberately inert: no date grouping, no bottom bar, no swipe, and **no
/// read-state change on open**. Marking read is Chunk 6's, and it goes through
/// `PendingOperationQueue`, never `ArticleStore.setRead` — a store write with no
/// queued push is reverted by the next sync's read-by-absence pass.
struct ArticleListPlaceholderView: View {

    @Environment(AppEnvironment.self) private var environment
    let scope: ArticleQuery.Scope

    @State private var articles: [ArticleSnapshot] = []
    @State private var failure: String?

    var body: some View {
        List(articles) { article in
            NavigationLink(value: article.id) {
                VStack(alignment: .leading, spacing: Spacing.tight) {
                    Text(article.title.isEmpty ? "Untitled" : article.title)
                        .font(Typography.articleTitle)
                        .foregroundStyle(article.isRead ? Palette.secondaryText : Palette.primaryText)
                    Text(article.publishedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(Typography.articleTime)
                        .foregroundStyle(Palette.tertiaryText)
                }
                .padding(.vertical, Spacing.tight)
            }
        }
        .accessibilityIdentifier("articles.root")
        .navigationTitle(title)
        .navigationDestination(for: String.self) { id in
            ArticleReaderPlaceholderView(articleID: id)
        }
        .overlay {
            if let failure {
                ContentUnavailableView("Couldn't read the cache", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else if articles.isEmpty {
                ContentUnavailableView("Nothing here yet", systemImage: "tray", description: Text("Pull down in the sidebar to sync."))
            }
        }
        .task(id: scope) { await load() }
        // A sync rewrites the cache underneath this list, so re-read it.
        .task(id: environment.lastSyncedAt) { await load() }
    }

    private var title: String {
        switch scope {
        case .all: "Unread"
        case .category(let id): environment.sidebar.categories.first { $0.id == id }?.name ?? "Category"
        case .feed(let id): environment.sidebar.feedSnapshots.first { $0.id == id }?.title ?? "Feed"
        }
    }

    private func load() async {
        do {
            articles = try await environment.store.articles(
                matching: ArticleQuery(scope: scope, readFilter: .all, limit: 200)
            )
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// Standing in for Pane 3. Chunk 6 replaces it with the `WKWebView` reader.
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
