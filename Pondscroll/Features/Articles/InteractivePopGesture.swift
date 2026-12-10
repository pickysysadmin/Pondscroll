//
//  InteractivePopGesture.swift
//  Pondscroll
//

import SwiftUI

#if canImport(UIKit)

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
///
/// It also reports the moment a swipe commits — the finger lifts and the pop
/// is going to finish rather than snap back — through
/// `EnvironmentValues.interactivePopWillComplete`. `NavigationStack` only
/// writes `path` once the pop has fully settled, so anything driven from
/// `path` alone starts after the swipe is over (#125). `RootView` uses it to
/// bring Pane 1 back without that wait.
struct InteractivePopGestureEnabler: UIViewControllerRepresentable {

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var navigationController: UINavigationController?
        var willComplete: InteractivePopAction?

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }

        /// The pop's transition coordinator exists from `.began`; it says when
        /// the interactive part ends and whether that end is a cancel.
        @objc func popGestureChanged(_ recognizer: UIGestureRecognizer) {
            guard recognizer.state == .began,
                  let transition = navigationController?.transitionCoordinator
            else { return }
            transition.notifyWhenInteractionChanges { [weak self] context in
                guard !context.isCancelled else { return }
                self?.willComplete?()
            }
        }
    }

    /// Finds the enclosing navigation controller once it has one — which is
    /// after `viewDidAppear`, not at `init`.
    final class Host: UIViewController {
        var coordinator: Coordinator?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let coordinator, let navigation = navigationController else { return }
            let recognizer = navigation.interactivePopGestureRecognizer
            if coordinator.navigationController !== navigation {
                coordinator.navigationController = navigation
                recognizer?.addTarget(
                    coordinator,
                    action: #selector(Coordinator.popGestureChanged(_:))
                )
            }
            recognizer?.isEnabled = true
            recognizer?.delegate = coordinator
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let host = Host()
        host.coordinator = context.coordinator
        host.view.isUserInteractionEnabled = false
        context.coordinator.willComplete = context.environment.interactivePopWillComplete
        return host
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        context.coordinator.willComplete = context.environment.interactivePopWillComplete
    }

    /// The recognizer belongs to the navigation controller and outlives this
    /// reader, so the next reader's coordinator must not share it with this one.
    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        coordinator.navigationController?.interactivePopGestureRecognizer?.removeTarget(
            coordinator,
            action: #selector(Coordinator.popGestureChanged(_:))
        )
    }
}

#endif

/// Called when a left-edge swipe out of the reader commits, before the pop
/// finishes animating.
///
/// Equal to every other one, the way SwiftUI's own `DismissAction` is: a bare
/// closure in the environment can't be compared, so every update to the view
/// setting it would invalidate the reader reading it.
struct InteractivePopAction: Equatable {
    let perform: () -> Void
    func callAsFunction() { perform() }
    static func == (_: Self, _: Self) -> Bool { true }
}

extension EnvironmentValues {
    /// Nil where nothing needs to know.
    @Entry var interactivePopWillComplete: InteractivePopAction? = nil
}
