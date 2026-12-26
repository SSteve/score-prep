import AppKit
import SwiftUI

/// Steps to the next or previous page on ↓ or ↑ (no modifiers) while no view in its window has
/// keyboard focus, i.e. the window itself is the first responder. A focused view keeps these keys:
/// a page list steps through its rows itself, a text field moves the cursor, a slider moves.
/// Place it as a background of the window's content.
struct PageStepKeys: NSViewRepresentable {
    /// Called with +1 for ↓ and −1 for ↑.
    var onStep: (Int) -> Void

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.onStep = onStep
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onStep = onStep
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) {
        view.stop()
    }

    final class KeyView: NSView {
        var onStep: ((Int) -> Void)?
        private var monitor: Any?

        private static let steps: [UInt16: Int] = [125: 1, 126: -1]

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        /// Returns nil when the event was used here.
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, let step = Self.steps[event.keyCode] else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard modifiers.isEmpty, window.firstResponder == nil || window.firstResponder === window else {
                return event
            }
            onStep?(step)
            return nil
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
