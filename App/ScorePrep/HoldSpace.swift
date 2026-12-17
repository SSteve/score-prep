import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Space is held: page-number changes show the page as it was in the changed areas.
    @Entry var showsPageAsItWas = false
}

/// Reports whether Space is held down in its window (no modifiers), for showing the page as it
/// was where page numbers change. Space then no longer scrolls the page; while typing in a field
/// it types as usual. Place it as a background of the view it serves.
struct HoldSpace: NSViewRepresentable {
    @Binding var isHeld: Bool

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.onChange = { isHeld = $0 }
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onChange = { isHeld = $0 }
    }

    final class KeyView: NSView {
        var onChange: ((Bool) -> Void)?
        private var monitor: Any?
        private var resignObserver: NSObjectProtocol?
        private var held = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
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
            guard modifiers.isEmpty, !(window?.firstResponder is NSText) else { return event }
            if !event.isARepeat { set(true) }
            return nil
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
            set(false)
        }

        override func removeFromSuperview() {
            stop()
            super.removeFromSuperview()
        }
    }
}
