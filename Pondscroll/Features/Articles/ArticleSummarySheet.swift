//
//  ArticleSummarySheet.swift
//  Pondscroll
//

import SwiftUI

/// Where a summary appears, as it appears.
///
/// A sheet rather than something in the reader's own scroll: the summary is a
/// thing you glance at and dismiss, and injecting it above the body would mean
/// reloading the web view — which Chunk 6 built `documentID` specifically to
/// avoid doing for anything but a body change.
struct ArticleSummarySheet: View {

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    private var model: ArticleSummaryModel { environment.summary }

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Spacing.large)
            }
            .background(Palette.background)
            .navigationTitle("Summary")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("summary.done")
                }
            }
        }
        // Nothing runs until the sheet is on screen, and a cached summary never
        // reaches the model at all.
        .task { await model.summarizeIfNeeded() }
        .onDisappear { model.cancel() }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.medium) {
            switch model.phase {
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(Typography.syncStatus)
                    .foregroundStyle(Palette.secondaryText)
                    .accessibilityIdentifier("summary.error")

            case .idle where !model.hasSummary:
                // Only reachable for the moment between the sheet appearing and
                // the first snapshot arriving.
                ProgressView()
                    .accessibilityIdentifier("summary.progress")

            default:
                Text(model.summary)
                    .font(Typography.summaryBody)
                    .foregroundStyle(Palette.primaryText)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("summary.text")
            }

            HStack(spacing: Spacing.medium) {
                footer
                Spacer(minLength: Spacing.medium)
                regenerateButton
            }
        }
    }

    /// **In the content, not the toolbar.** `ToolbarItem(placement:
    /// .primaryAction)` inside a sheet draws on iOS and draws nothing at all on
    /// macOS — the live walkthrough found the control simply absent there, and
    /// with it the only way to ask for a second summary. Same class of trap as
    /// Chunk 8's `Menu` in the reader's bar: a placement that resolves
    /// differently per platform. A plain button in the sheet's own layout is
    /// one code path everywhere.
    private var regenerateButton: some View {
        Button {
            Task { await model.regenerate() }
        } label: {
            Label("Summarize Again", systemImage: "arrow.clockwise")
                .font(Typography.syncStatus)
        }
        .buttonStyle(.borderless)
        .disabled(model.phase == .streaming || model.isTooLong)
        .accessibilityLabel("Summarize again")
        .accessibilityIdentifier("summary.regenerate")
    }

    /// Says where the words came from. A summary that looks like the article's
    /// own writing is worth labelling as not being it.
    @ViewBuilder
    private var footer: some View {
        if model.phase == .streaming {
            Label("Summarizing on this device…", systemImage: "apple.intelligence")
                .font(Typography.syncStatus)
                .foregroundStyle(Palette.secondaryText)
                .accessibilityIdentifier("summary.status")
        } else if model.hasSummary {
            Label(
                model.isCached
                    ? "Summarized on this device by Apple Intelligence."
                    : "Summarized on this device by Apple Intelligence just now.",
                systemImage: "apple.intelligence"
            )
            .font(Typography.syncStatus)
            .foregroundStyle(Palette.tertiaryText)
            .accessibilityIdentifier("summary.status")
        }
    }
}
