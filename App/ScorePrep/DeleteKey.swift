import AppKit
import SwiftUI

/// Reports Delete (or Forward Delete, no modifiers) in its window while `isActive`, wherever the
/// focus is, except in a text field. While erasing, or once a stroke is selected in review, the key deletes the selected eraser stroke; it is
/// used up even with none selected, because the page list would remove the selected page from the
/// packet. Place it as a background of the view it serves.
struct DeleteKey: NSViewRepresentable {
    var isActive: Bool
    var onDelete: () -> Void

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onDelete = onDelete
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) {
        view.isActive = false
    }

    final class KeyView: NSView {
        var onDelete: (() -> Void)?
        var isActive = false {
            didSet { if isActive != oldValue { restart() } }
        }
        private var monitor: Any?

        private static let keys: Set<UInt16> = [51, 117]

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            restart()
        }

        private func restart() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard isActive, window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        /// Returns nil when the event was used here.
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, Self.keys.contains(event.keyCode),
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  !(window.firstResponder is NSText) else { return event }
            // Holding the key down deletes only one stroke.
            if !event.isARepeat { onDelete?() }
            return nil
        }
    }
}
