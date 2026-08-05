//
//  InteractivePopGesture.swift
//  Pondscroll
//

#if canImport(UIKit)

import SwiftUI
import UIKit

/// Puts the left-edge swipe-back gesture back after
/// `navigationBarBackButtonHidden(true)` has taken it away.
///
/// UIKit wires `interactivePopGestureRecognizer` to the presence of the back
/// button, and SwiftUI's `NavigationStack` inherits that: hiding the button to
/// put the reader's X in its place silently disables the gesture too. Verified
/// on the iPhone simulator — the same swipe pops with the button visible and
/// does nothing with it hidden, so this isn't a synthesized-gesture artefact.
///
/// The delegate is the load-bearing part. `interactivePopGestureRecognizer`'s
/// own delegate is what refuses the gesture; replacing it with nil would let a
/// swipe fire on the root view controller as well, which pops nothing and
/// leaves the navigation bar wedged. This one allows the gesture only when
/// there is something to pop back to.
struct InteractivePopGestureEnabler: UIViewControllerRepresentable {

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var navigationController: UINavigationController?

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }
    }

    /// Finds the enclosing navigation controller once it has one — which is
    /// after `viewDidAppear`, not at `init`.
    final class Host: UIViewController {
        var coordinator: Coordinator?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let coordinator, let navigation = navigationController else { return }
            coordinator.navigationController = navigation
            navigation.interactivePopGestureRecognizer?.isEnabled = true
            navigation.interactivePopGestureRecognizer?.delegate = coordinator
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let host = Host()
        host.coordinator = context.coordinator
        host.view.isUserInteractionEnabled = false
        return host
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

#endif
