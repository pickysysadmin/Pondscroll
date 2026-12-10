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
/// It also brings Pane 1 back itself when a swipe completes (#125). The
/// `columnVisibility` reveal in `RootView` animates after the X but not after
/// a swipe: once a pop has been driven interactively, the split view applies
/// a `columnVisibility` change in a single frame, however it is timed or
/// deferred. What does animate is asking `UISplitViewController` directly,
/// once the pop's transition has finished. Asking any earlier — at the moment
/// the finger lifts, or alongside the pop's own animation — is held back until
/// the transition ends and then applied unanimated too, so Pane 1 cannot slide
/// in while Pane 2 is still settling; straight after is the closest it gets.
/// Each finding is from frame-by-frame screen recordings on the iPad Pro
/// 13-inch simulator, iOS 27.2.
///
/// `RootView`'s own reveal has to stand aside for a swipe: it runs when
/// `path` empties, right as the pop finishes, and would put Pane 1 back in one
/// frame before this gets the chance to animate it. So the moment the finger
/// lifts on a swipe that will complete — which is before `path` changes — is
/// reported through `EnvironmentValues.interactivePopWillComplete`, and
/// `RootView` skips its reveal for that one close.
struct InteractivePopGestureEnabler: UIViewControllerRepresentable {

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var navigationController: UINavigationController?
        var willComplete: InteractivePopAction?

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }

        /// The pop's transition coordinator exists from `.began`. It says
        /// whether the pop completed or snapped back, and runs a completion
        /// once the pop has finished animating.
        @objc func popGestureChanged(_ recognizer: UIGestureRecognizer) {
            guard recognizer.state == .began,
                  let transition = navigationController?.transitionCoordinator
            else { return }
            weak let split = navigationController?.splitViewController
            // Collapsed — the iPhone, or an iPad window narrow enough — there
            // is no column to reveal and `show(.primary)` below is skipped, so
            // `RootView` keeps its own reveal. Otherwise `columnVisibility`
            // would be left at `.detailOnly`, and widening the window would
            // bring back a split view with Pane 1 hidden and no article open.
            guard split?.isCollapsed == false else { return }
            transition.notifyWhenInteractionChanges { [weak self] context in
                guard !context.isCancelled else { return }
                self?.willComplete?()
            }
            transition.animate(alongsideTransition: nil) { context in
                guard !context.isCancelled else { return }
                // A turn of the run loop later, outside the transition's own
                // bookkeeping.
                DispatchQueue.main.async {
                    // Collapsed — the iPhone — `show(.primary)` would pop all
                    // the way back to Pane 1 instead of revealing a column.
                    guard let split, !split.isCollapsed else { return }
                    split.show(.primary)
                }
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
            // `viewDidAppear` runs again after a swipe that snaps back; one
            // target per reader is enough.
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

/// Called when a left-edge swipe out of the reader commits: the finger has
/// lifted and the pop will finish rather than snap back. Arrives before
/// `NavigationStack` writes `path`.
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
