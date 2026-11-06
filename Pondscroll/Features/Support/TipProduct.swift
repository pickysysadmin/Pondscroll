//
//  TipProduct.swift
//  Pondscroll
//

import Foundation

/// The tip ladder, and the only place in the app that names a raw product ID.
///
/// **The raw values are permanent.** Once App Store Connect has approved a
/// product its ID can never change or be reused, so a typo here costs that ID
/// for the life of the account. They have to match `Pondscroll.storekit` and App
/// Store Connect exactly; `TipStoreTests` pins the first of those.
///
/// Declaration order is display order. StoreKit doesn't promise to return
/// products in the order they were asked for.
///
/// No prices live here or anywhere else in the code: they come from
/// `Product.displayPrice`, in the viewer's own currency. See
/// `docs/notes/04-tipJar.md`.
nonisolated enum TipProduct: String, CaseIterable, Sendable {
    case small = "pondscroll.tip.small"
    case medium = "pondscroll.tip.medium"
    case large = "pondscroll.tip.large"
    case generous = "pondscroll.tip.generous"
    case humongous = "pondscroll.tip.humongous"
}
