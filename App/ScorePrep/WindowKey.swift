import AppKit
import SwiftUI

/// Reports a key (without modifiers) pressed in its window while `isActive`, wherever the focus is,
/// and uses it up. Place it as a background of the view it serves.
///
/// - Delete (or Forward Delete), except in a text field: while erasing, or once a stroke is selected
///   in review, it deletes the selected eraser stroke. It is used up even with none selected, because
///   the page list would remove the selected page from the packet.
/// - Esc: cancels a sweep of the mark tool, rather than leaving erase mode. While the mouse is down
///   AppKit takes key presses off the event queue and drops them, before event monitors, so the key
///   itself is watched as well. `onPress` may be called more than once for one press.
/// - A letter, except in a text field: chooses a tool in erase mode.
struct WindowKey: NSViewRepresentable {
    enum Key: Equatable {
        case delete, escape
        /// A lowercase letter, wherever the keyboard layout has it.
        case letter(String)

        var codes: Set<UInt16> {
            switch self {
            case .delete: [51, 117]
            case .escape: [53]
            case .letter: []
            }
        }

        func matches(_ event: NSEvent) -> Bool {
            if case .letter(let letter) = self { return event.charactersIgnoringModifiers?.lowercased() == letter }
            return codes.contains(event.keyCode)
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
        private var timer: Timer?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            restart()
        }

        private func restart() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            timer?.invalidate()
            timer = nil
            guard isActive, window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
            guard key == .escape else { return }
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkKey() }
            }
            // Also during a drag, when the run loop is in event tracking mode.
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        private func checkKey() {
            guard key.codes.contains(where: { CGEventSource.keyState(.combinedSessionState, key: $0) }) else { return }
            timer?.invalidate()
            timer = nil
            onPress?()
        }

        /// Returns nil when the event was used here.
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, key.matches(event),
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  key == .escape || !(window.firstResponder is NSText) else { return event }
            // Holding Delete down deletes only one stroke.
            if !event.isARepeat { onPress?() }
            return nil
        }
    }
}
