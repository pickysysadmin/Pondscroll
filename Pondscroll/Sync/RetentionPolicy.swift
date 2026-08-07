//
//  RetentionPolicy.swift
//  Pondscroll
//

import Foundation

/// How long a read article stays cached — Reeder Classic's "Keep read items".
///
/// **The raw value is the day count**, which is what lets this replace the old
/// `Int` setting without touching its storage key, its `Double` representation
/// or its iCloud round-trip. `always` is `-1` rather than `Int.max` so it
/// survives that `Double` round trip exactly.
///
/// Declaration order is picker order and deliberately isn't raw-value order:
/// Always and Never lead because they're the two answers that aren't a duration.
/// `nonisolated` because `CachePruner` is an actor and reads it off the main
/// one, as `SyncReport` does for the same reason — the module defaults to
/// `@MainActor` isolation.
nonisolated enum RetentionPolicy: Int, CaseIterable, Identifiable, Sendable {
    case always = -1
    case never = 0
    case oneDay = 1
    case twoDays = 2
    case threeDays = 3
    case oneWeek = 7
    case twoWeeks = 14
    case oneMonth = 30

    var id: Int { rawValue }

    static let `default` = RetentionPolicy.oneMonth

    /// Nil for `always`, which has no horizon in either direction.
    ///
    /// This one number is both how far back read articles are kept *and* how far
    /// back the sync backfills them. They can't be separate settings: whichever
    /// were smaller would saw the other off at every sync. See the Issue 12
    /// section of the implementation plan.
    var days: Int? {
        self == .always ? nil : rawValue
    }

    /// The date a read article has to be newer than to survive.
    ///
    /// Nil for `always` — callers skip the work entirely rather than passing a
    /// cutoff in the distant past, which would still walk every row.
    func cutoff(from now: Date) -> Date? {
        guard let days else { return nil }
        return now.addingTimeInterval(-Double(days) * 86_400)
    }

    var displayName: String {
        switch self {
        case .always: "Always"
        case .never: "Never"
        case .oneDay: "1 Day"
        case .twoDays: "2 Days"
        case .threeDays: "3 Days"
        case .oneWeek: "1 Week"
        case .twoWeeks: "2 Weeks"
        case .oneMonth: "1 Month"
        }
    }

    /// Maps any stored number onto a case.
    ///
    /// The old setting was a free 0–30 slider, so an existing install can hold a
    /// value no case names — and iCloud means another device's build can send
    /// anything at all. Snapping to the **nearest** case rather than falling back
    /// to the default matters: someone who had 12 lands on 2 weeks, not on a
    /// silently wider month.
    ///
    /// Negative values other than `always`'s own sentinel are junk, not a request
    /// to keep everything, so they clamp to `never`.
    static func nearest(toDays days: Int) -> RetentionPolicy {
        if let exact = RetentionPolicy(rawValue: days) { return exact }
        if days < 0 { return .never }

        // Ties go to the longer window. 5 days sits exactly between 3 days and a
        // week, and the two directions are not equally bad: rounding up keeps
        // articles the user might still want, rounding down deletes them at the
        // next sync. Only one of those can be undone.
        let durations = allCases.filter { $0 != .always }
        return durations.min { lhs, rhs in
            let left = abs(lhs.rawValue - days)
            let right = abs(rhs.rawValue - days)
            return left == right ? lhs.rawValue > rhs.rawValue : left < right
        } ?? .default
    }
}
