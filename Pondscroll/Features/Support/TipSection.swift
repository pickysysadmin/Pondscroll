//
//  TipSection.swift
//  Pondscroll
//

import StoreKit
import SwiftUI

/// The Support Pondscroll section of Settings.
///
/// **No offers, no section.** Not a placeholder or a greyed-out row. That covers
/// products that aren't live yet, being offline, and a storefront that doesn't
/// sell them. It's also why loading hangs off the `Form` in `SettingsView`: a
/// section that isn't there would never appear, so it could never load itself.
///
/// There's deliberately no Restore button (Apple doesn't allow one for
/// consumables) and nothing here is ever promoted outside Settings.
struct TipSection: View {

    let store: any TipStoring

    @Environment(\.purchase) private var purchase

    var body: some View {
        if !store.offers.isEmpty {
            Section {
                ForEach(store.offers) { offer in
                    row(for: offer)
                }
                if let message = statusMessage {
                    Text(message)
                        .foregroundStyle(Palette.secondaryText)
                        .accessibilityIdentifier("settings.tip.status")
                }
            } header: {
                Text("Support Pondscroll")
            } footer: {
                Text("Pondscroll is free and always will be. If it's useful to you, a tip helps cover the yearly fee Apple charges to keep it on the store. Nothing in the app is locked behind it.")
            }
        }
    }

    private func row(for offer: TipOffer) -> some View {
        Button {
            Task {
                await store.purchase(offer.product) { try await purchase($0) }
            }
        } label: {
            LabeledContent(offer.displayName) {
                if store.purchasing == offer.product {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(offer.displayPrice)
                }
            }
        }
        // All of them, not just this one: a second sheet on top of the first
        // would only ever be a mistake.
        .disabled(store.purchasing != nil)
        .accessibilityIdentifier("settings.tip.\(offer.product)")
    }

    private var statusMessage: String? {
        switch store.status {
        case .thanked: "Thank you for the tip."
        case .awaitingApproval: "Waiting for approval."
        case .failed: "The tip didn't go through."
        case nil: nil
        }
    }
}
