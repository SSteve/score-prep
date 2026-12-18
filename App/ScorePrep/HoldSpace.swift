import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Space is held: page-number changes show the page as it was in the changed areas.
    @Entry var showsPageAsItWas = false
}

/// Reports whether Space is held down in its window (no modifiers), for showing the page as it
/// was where page numbers change. Only while `isActive` (the page shown has a page-number
/// change): elsewhere Space is left alone, so it scrolls the page and presses focused buttons as
/// usual. While active, Space no longer scrolls the page; in a text field it types, and on a
/// focused AppKit control (a checkbox, toggle or slider) it works the control. Place it as a
/// background of the view it serves.
struct HoldSpace: NSViewRepresentable {
    @Binding var isHeld: Bool
    var isActive = true

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onChange = { isHeld = $0 }
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) {
        view.isActive = false
    }

    final class KeyView: NSView {
        var onChange: ((Bool) -> Void)?
        var isActive = false {
            didSet { if isActive != oldValue { restart() } }
        }
        private var monitor: Any?
        private var resignObserver: NSObjectProtocol?
        private var held = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            restart()
        }

        /// Watches the keyboard while active and in a window; otherwise not at all.
        private func restart() {
            stop()
            guard isActive, let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
            // Letting go while another window is active never reaches this one.
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.set(false) }
            }
        }

        /// Returns nil when the event was used here.
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard event.window === window, event.keyCode == 49 else { return event }
            if event.type == .keyUp {
                guard held else { return event }
                set(false)
                return nil
            }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard modifiers.isEmpty, !Self.usesSpace(window?.firstResponder) else { return event }
            if !event.isARepeat { set(true) }
            return nil
        }

        /// Whether `responder` has a use for Space: a text view types it, and a focused AppKit
        /// control (with keyboard navigation on) is pressed by it. Not a table: the page lists
        /// have focus after clicking a page, and Space there is for this.
        private static func usesSpace(_ responder: NSResponder?) -> Bool {
            responder is NSText || (responder is NSControl && !(responder is NSTableView))
        }

        private func set(_ value: Bool) {
            guard held != value else { return }
            held = value
            onChange?(value)
        }

        private func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            monitor = nil
            resignObserver = nil
            // Let go of a held Space after this update, not during it (SwiftUI state can't
            // change while a view is being updated).
            if held {
                held = false
                let onChange = onChange
                DispatchQueue.main.async { onChange?(false) }
            }
        }
    }
}
