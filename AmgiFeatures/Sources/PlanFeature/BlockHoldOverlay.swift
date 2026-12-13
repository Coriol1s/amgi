import SwiftUI

#if canImport(UIKit)
import UIKit

/// A touch layer for a calendar block that only reacts to a press held in
/// place. A swipe starts moving before the hold time is up, so the recognizer
/// gives up and the surrounding scroll view scrolls as usual. This is a UIKit
/// recognizer on purpose: a SwiftUI long-press-then-drag on a block keeps the
/// touch away from the scroll view even when the press never completes.
///
/// A hold near the bottom edge starts a resize; anywhere else starts a move.
/// The trailing strip, where a block's play button and menu sit, is left to
/// those controls.
struct BlockHoldOverlay: UIViewRepresentable {
    var holdSeconds: Double
    var slop: CGFloat
    var resizeZoneHeight: CGFloat
    var passThroughTrailing: CGFloat
    /// `true` when the hold started in the resize zone.
    var onBegan: (Bool) -> Void
    /// Vertical finger travel since the hold started, in points.
    var onMoved: (CGFloat) -> Void
    var onEnded: () -> Void
    var onCancelled: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> HoldView {
        let view = HoldView()
        view.backgroundColor = .clear
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handle(_:)))
        press.minimumPressDuration = holdSeconds
        press.allowableMovement = slop
        press.delegate = context.coordinator
        press.cancelsTouchesInView = false
        view.addGestureRecognizer(press)
        view.passThroughTrailing = passThroughTrailing
        context.coordinator.press = press
        return view
    }

    func updateUIView(_ view: HoldView, context: Context) {
        context.coordinator.parent = self
        view.passThroughTrailing = passThroughTrailing
        // Touching a live recognizer's settings on every re-render (each drag step re-renders the
        // block) can disturb a gesture in flight, so only write what actually changed.
        if let press = context.coordinator.press {
            if press.minimumPressDuration != holdSeconds { press.minimumPressDuration = holdSeconds }
            if press.allowableMovement != slop { press.allowableMovement = slop }
        }
    }

    static func dismantleUIView(_ view: HoldView, coordinator: Coordinator) {
        // A block that disappears mid-hold must not leave the calendar unscrollable.
        coordinator.resumeScrolling()
    }

    final class HoldView: UIView {
        var passThroughTrailing: CGFloat = 0

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            if passThroughTrailing > 0, bounds.width >= 140, point.x > bounds.width - passThroughTrailing {
                return false
            }
            return super.point(inside: point, with: event)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: BlockHoldOverlay
        weak var press: UILongPressGestureRecognizer?
        private var startY: CGFloat = 0
        private var active = false
        /// The scroll view the hold started in. Finger travel is measured in its content space, so
        /// the block still tracks the finger if the content moves underneath it.
        private weak var contentSpace: UIScrollView?

        private func fingerY(_ recognizer: UILongPressGestureRecognizer) -> CGFloat {
            if let contentSpace { return recognizer.location(in: contentSpace).y }
            return recognizer.location(in: nil).y
        }
        private weak var pausedScrollView: UIScrollView?

        init(_ parent: BlockHoldOverlay) { self.parent = parent }

        /// The scroll view the block sits in. It is switched off straight away when a hold
        /// begins, rather than waiting for SwiftUI to re-render, so no stray scroll fights the drag.
        private func enclosingScrollView(of view: UIView?) -> UIScrollView? {
            var current = view?.superview
            while let candidate = current {
                if let scroll = candidate as? UIScrollView { return scroll }
                current = candidate.superview
            }
            return nil
        }

        func resumeScrolling() {
            pausedScrollView?.panGestureRecognizer.isEnabled = true
            pausedScrollView = nil
        }

        @objc func handle(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                active = true
                if let scroll = enclosingScrollView(of: recognizer.view) {
                    pausedScrollView = scroll
                    contentSpace = scroll
                    scroll.panGestureRecognizer.isEnabled = false
                } else {
                    contentSpace = nil
                }
                startY = fingerY(recognizer)
                let local = recognizer.location(in: recognizer.view).y
                let height = recognizer.view?.bounds.height ?? 0
                parent.onBegan(local > height - parent.resizeZoneHeight)
            case .changed:
                parent.onMoved(fingerY(recognizer) - startY)
            case .ended:
                resumeScrolling()
                if active { parent.onEnded() }
                active = false
            case .cancelled, .failed:
                resumeScrolling()
                // A press that never became a hold (a tap or a scroll) has nothing to cancel.
                if active { parent.onCancelled() }
                active = false
            default:
                break
            }
        }

        // Never hold the scroll view back, and never be held back by it.
        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }
    }
}
#else
struct BlockHoldOverlay: View {
    var holdSeconds: Double
    var slop: CGFloat
    var resizeZoneHeight: CGFloat
    var passThroughTrailing: CGFloat
    var onBegan: (Bool) -> Void
    var onMoved: (CGFloat) -> Void
    var onEnded: () -> Void
    var onCancelled: () -> Void
    var body: some View { Color.clear }
}
#endif
