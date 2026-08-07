//
//  AppIconChanger.swift
//  Pondscroll
//

#if os(iOS)
import UIKit
#endif

/// The one place that asks UIKit to change the home-screen icon.
///
/// Split out of `AppSettings` for the same reason `CachePruner` is: the setting
/// is a stored preference that has to exist on both platforms, and applying it
/// is a platform call that exists on one. `AppSettings.appIcon` is the intent;
/// this is the effect, and `AppEnvironment.applyAppIcon()` is what joins them.
///
/// **macOS has no equivalent.** `setAlternateIconName` is UIKit-only, and
/// AppKit's nearest thing — `NSApplication.applicationIconImage` — changes the
/// Dock tile alone, leaving Finder, Launchpad and Spotlight on the shipped icon
/// and reverting on the next launch. A setting that changed one icon out of four
/// would be worse than not offering it, so `isSupported` is false there and
/// Settings doesn't draw the row at all.
@MainActor
enum AppIconChanger {

    /// False on macOS, and false on an iOS build whose asset catalog carries no
    /// alternates — which is what `supportsAlternateIcons` actually reports.
    static var isSupported: Bool {
        #if os(iOS)
        UIApplication.shared.supportsAlternateIcons
        #else
        false
        #endif
    }

    /// What the system is showing right now, which is not necessarily what the
    /// setting says: iCloud can hand down a choice made on another device, and a
    /// Mac can make one it never applied.
    static var current: AppIcon {
        #if os(iOS)
        AppIcon(alternateIconName: UIApplication.shared.alternateIconName)
        #else
        .dark
        #endif
    }

    /// Applies the choice, or does nothing if it is already applied.
    ///
    /// The early return is not just an optimization. iOS puts an alert on screen
    /// — "You have changed the icon for Pondscroll" — for every successful call,
    /// with no supported way to suppress it, so a redundant call is a redundant
    /// alert. That matters most at launch, where `AppEnvironment` reconciles the
    /// stored choice against the system on every cold start.
    ///
    /// A failure is swallowed deliberately. The documented ones are "this device
    /// doesn't support it" and "that name isn't an alternate in the catalog";
    /// neither is actionable by the user, and neither should cost them an error
    /// alert on top of the system's own.
    static func apply(_ icon: AppIcon) {
        #if os(iOS)
        guard isSupported, current != icon else { return }
        UIApplication.shared.setAlternateIconName(icon.alternateIconName)
        #endif
    }
}
