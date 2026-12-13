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
        context.coordinator.press?.minimumPressDuration = holdSeconds
        context.coordinator.press?.allowableMovement = slop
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

        init(_ parent: BlockHoldOverlay) { self.parent = parent }

        @objc func handle(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                startY = recognizer.location(in: nil).y
                let local = recognizer.location(in: recognizer.view).y
                let height = recognizer.view?.bounds.height ?? 0
                parent.onBegan(local > height - parent.resizeZoneHeight)
            case .changed:
                parent.onMoved(recognizer.location(in: nil).y - startY)
            case .ended:
                parent.onEnded()
            case .cancelled, .failed:
                parent.onCancelled()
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
