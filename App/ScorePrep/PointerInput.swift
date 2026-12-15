import AppKit
import OSLog
import SwiftUI

private let log = Logger(subsystem: "com.harmonyridgesoftware.score-prep", category: "PointerInput")

/// Mouse input SwiftUI doesn't offer: a scroll wheel turned over the view (zoom) and dragging with
/// the middle button (pan). Place it as a background filling the view it serves; locations are in
/// that view's coordinates (top-left origin).
///
/// Panning moves the AppKit scroll view under the pointer directly. Setting SwiftUI's
/// `ScrollPosition` on every drag event lagged and jumped.
///
/// Only a mouse wheel zooms. Trackpads and Magic Mouse send scroll events with gesture phases
/// (began, changed, ended, momentum), so those keep scrolling normally; pinch zooms on a trackpad.
/// A wheel has no phases, even when the mouse's software smooths it into precise deltas.
struct PointerInput: NSViewRepresentable {
    /// Wheel turned by `steps` notches (positive = away from you; fractional when smoothed).
    var onWheel: (_ steps: CGFloat, _ location: CGPoint) -> Void

    func makeNSView(context: Context) -> EventView {
        let view = EventView()
        view.input = self
        return view
    }

    func updateNSView(_ view: EventView, context: Context) {
        view.input = self
    }

    final class EventView: NSView {
        var input: PointerInput?
        private var monitor: Any?
        /// The scroll view being panned and its clip view's origin when the pan started.
        private var pan: (scrollView: NSScrollView, start: NSPoint, translation: CGSize)?

        override var isFlipped: Bool { true }

        // Never take clicks from the views above it; events arrive through the monitor.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.scrollWheel, .otherMouseDown, .otherMouseDragged, .otherMouseUp]
            ) { [weak self] event in
                // Local monitors run on the main thread.
                guard let self else { return event }
                return self.handle(event)
            }
        }

        /// Returns nil when the event was used here, so nothing else acts on it.
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let input, event.window === window else { return event }
            let location = convert(event.locationInWindow, from: nil)
            switch event.type {
            case .scrollWheel:
                // Pressing the wheel to pan often turns it a little too; ignore that.
                if pan != nil { return nil }
                guard bounds.contains(location) else { return event }
                guard event.phase.isEmpty, event.momentumPhase.isEmpty, event.scrollingDeltaY != 0
                else { return event }
                // Precise deltas are in points; about 10 make one notch. (A Logitech M720 sends
                // 12-13 per notch in both its notched and free-spinning modes, with acceleration.)
                var steps = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 10 : event.scrollingDeltaY
                // Undo "natural" scrolling so the wheel zooms the same way either way.
                if event.isDirectionInvertedFromDevice { steps = -steps }
                input.onWheel(steps, location)
                return nil
            case .otherMouseDown:
                guard event.buttonNumber == 2, bounds.contains(location) else { return event }
                guard let scrollView = scrollView(at: event.locationInWindow) else {
                    log.notice("pan: no scroll view under the pointer")
                    return event
                }
                pan = (scrollView, scrollView.contentView.bounds.origin, .zero)
                NSCursor.closedHand.push()
                return nil
            case .otherMouseDragged:
                guard var pan else { return event }
                pan.translation.width += event.deltaX
                pan.translation.height += event.deltaY
                self.pan = pan
                let clip = pan.scrollView.contentView
                // deltaY is positive downwards; a flipped document's y also grows downwards.
                let dy = clip.isFlipped ? -pan.translation.height : pan.translation.height
                var bounds = clip.bounds
                bounds.origin = NSPoint(x: pan.start.x - pan.translation.width, y: pan.start.y + dy)
                clip.setBoundsOrigin(clip.constrainBoundsRect(bounds).origin)
                pan.scrollView.reflectScrolledClipView(clip)
                return nil
            case .otherMouseUp:
                guard pan != nil, event.buttonNumber == 2 else { return event }
                pan = nil
                NSCursor.pop()
                return nil
            default:
                return event
            }
        }

        /// The innermost scroll view in the window that contains a point (window coordinates).
        private func scrollView(at point: NSPoint) -> NSScrollView? {
            guard let root = window?.contentView else { return nil }
            var best: NSScrollView?
            func visit(_ view: NSView) {
                if let scrollView = view as? NSScrollView, !scrollView.isHidden,
                   scrollView.convert(scrollView.bounds, to: nil).contains(point),
                   best.map({ scrollView.isDescendant(of: $0) }) ?? true {
                    best = scrollView
                }
                view.subviews.forEach(visit)
            }
            visit(root)
            return best
        }

        override func removeFromSuperview() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if pan != nil { NSCursor.pop(); pan = nil }
            super.removeFromSuperview()
        }
    }
}
