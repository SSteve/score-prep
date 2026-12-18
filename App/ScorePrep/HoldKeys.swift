import AppKit
import SwiftUI

/// What the "after" side shows of a page-number change, by the key held: the marks and onion skin
/// (no key), the page as it was (Space), only what is removed (←), only what is added (→).
nonisolated enum NumberChangeLayer: Sendable {
    case marked, asItWas, removed, added
}

extension EnvironmentValues {
    /// Which part of a page-number change the "after" side shows.
    @Entry var numberChangeLayer = NumberChangeLayer.marked
}

/// Reports which of Space, ← and → is held down in its window (no modifiers), for showing one
/// part of a page-number change. Only while `isActive` (the page shown has a page-number change):
/// elsewhere the keys are left alone, so Space scrolls the page and presses focused buttons and
/// the arrows scroll as usual. While active, these keys no longer scroll the page; in a text field
/// they type or move the cursor, and on a focused AppKit control (a checkbox, toggle or slider)
/// they work the control. Place it as a background of the view it serves.
struct HoldKeys: NSViewRepresentable {
    @Binding var layer: NumberChangeLayer
    var isActive = true

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onChange = { layer = $0 }
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) {
        view.isActive = false
    }

    final class KeyView: NSView {
        var onChange: ((NumberChangeLayer) -> Void)?
        var isActive = false {
            didSet { if isActive != oldValue { restart() } }
        }
        private var monitor: Any?
        private var resignObserver: NSObjectProtocol?
        /// The key whose layer is shown (the last one pressed), and every key held down here.
        private var held: UInt16?
        private var down: Set<UInt16> = []

        private static let layers: [UInt16: NumberChangeLayer] = [49: .asItWas, 123: .removed, 124: .added]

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
                MainActor.assumeIsolated { self?.releaseAll() }
            }
        }

        /// Returns nil when the event was used here.
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard event.window === window, Self.layers[event.keyCode] != nil else { return event }
            let key = event.keyCode
            if event.type == .keyUp {
                guard down.remove(key) != nil else { return event }
                // Back to another key still held, or to the marks.
                if held == key { show(down.first) }
                return nil
            }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard modifiers.isEmpty, !Self.usesKeys(window?.firstResponder) else { return event }
            if !event.isARepeat {
                down.insert(key)
                show(key)
            }
            return nil
        }

        /// Whether `responder` has a use for these keys: a text view types Space and moves the
        /// cursor with the arrows, and a focused AppKit control (with keyboard navigation on) is
        /// worked by them. Not a table: the page lists have focus after clicking a page, and
        /// these keys there are for this (↑ and ↓ still step through the pages).
        private static func usesKeys(_ responder: NSResponder?) -> Bool {
            responder is NSText || (responder is NSControl && !(responder is NSTableView))
        }

        private func show(_ key: UInt16?) {
            guard held != key else { return }
            held = key
            onChange?(key.flatMap { Self.layers[$0] } ?? .marked)
        }

        private func releaseAll() {
            down.removeAll()
            show(nil)
        }

        private func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            monitor = nil
            resignObserver = nil
            down.removeAll()
            // Let go of a held key after this update, not during it (SwiftUI state can't
            // change while a view is being updated).
            if held != nil {
                held = nil
                let onChange = onChange
                DispatchQueue.main.async { onChange?(.marked) }
            }
        }
    }
}
