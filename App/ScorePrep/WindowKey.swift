import AppKit
import SwiftUI

/// Reports a key (without modifiers) pressed in its window while `isActive`, wherever the focus is,
/// and uses it up. Place it as a background of the view it serves.
///
/// - Delete (or Forward Delete), except in a text field: while erasing, or once a stroke is selected
///   in review, it deletes the selected eraser stroke. It is used up even with none selected, because
///   the page list would remove the selected page from the packet.
/// - Esc: cancels a sweep of the mark tool, rather than leaving erase mode.
struct WindowKey: NSViewRepresentable {
    enum Key {
        case delete, escape

        var codes: Set<UInt16> {
            switch self {
            case .delete: [51, 117]
            case .escape: [53]
            }
        }
    }

    var key: Key
    var isActive: Bool
    var onPress: () -> Void

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.key = key
        view.onPress = onPress
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) {
        view.isActive = false
    }

    final class KeyView: NSView {
        var key = Key.delete
        var onPress: (() -> Void)?
        var isActive = false {
            didSet { if isActive != oldValue { restart() } }
        }
        private var monitor: Any?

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
            guard let window, event.window === window, key.codes.contains(event.keyCode),
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  key == .escape || !(window.firstResponder is NSText) else { return event }
            // Holding Delete down deletes only one stroke.
            if !event.isARepeat { onPress?() }
            return nil
        }
    }
}
