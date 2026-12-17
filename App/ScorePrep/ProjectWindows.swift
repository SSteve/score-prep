import AppKit
import SwiftUI

/// Keeps track of project windows: closes the new, empty project window when a saved project is
/// opened, as Preview and TextEdit do, so opening a file replaces the window the app started
/// with; and remembers the window's position and size between runs.
@MainActor
final class ProjectWindows {
    static let shared = ProjectWindows()

    private struct Entry {
        weak var document: ProjectDocument?
        weak var window: NSWindow?
        /// Adds scans to the window's project.
        var addScans: ([URL]) -> Void
    }

    private var entries: [Entry] = []
    /// Scans to add to the next new project window (File ▸ Open Recent ▸ Scans with no project
    /// window open).
    private var pendingScans: [URL] = []

    /// The window whose position, size and full-screen state are remembered.
    private let placement = WindowPlacement(key: "ProjectWindowPlacement")

    /// Call when `document`'s window appears. `addScans` adds scans to its project.
    func opened(_ document: ProjectDocument, in window: NSWindow, addScans: @escaping ([URL]) -> Void) {
        entries.removeAll { $0.document == nil || $0.window == nil }
        if document.configuration?.fileURL != nil {
            for entry in entries where entry.window !== window {
                if let other = entry.document, other.isPristine, let otherWindow = entry.window {
                    // Hand the remembered placement over to the window replacing it.
                    placement.release(otherWindow)
                    otherWindow.close()
                }
            }
        }
        placement.adopt(window)
        entries.append(Entry(document: document, window: window, addScans: addScans))
        if !pendingScans.isEmpty, document.isPristine {
            let scans = pendingScans
            pendingScans = []
            addScans(scans)
        }
    }

    /// Adds scans to the project in the frontmost project window, or to a new project if no
    /// project window is open (Steve works on one concert at a time, so another scan belongs to
    /// the project he has open).
    func addScansToFrontProject(_ urls: [URL]) {
        entries.removeAll { $0.document == nil || $0.window == nil }
        let front = NSApp.orderedWindows.lazy.compactMap { window in
            self.entries.first { $0.window === window && window.isVisible }
        }.first
        if let front, let window = front.window {
            window.makeKeyAndOrderFront(nil)
            front.addScans(urls)
        } else {
            pendingScans = urls
            NSDocumentController.shared.newDocument(nil)
        }
    }
}

/// Remembers one window's place between runs: its frame, which says which display it was on and
/// whether it was zoomed, and whether it was in full screen. Only one window holds the place at
/// a time; Steve works on one project at a time, and further windows open where SwiftUI puts them.
///
/// Not AppKit's frame autosave: it ignored a saved frame of a zoomed window, or of a window on a
/// display above the main one (Sidecar), and opened the window at its default place on the main
/// display; it doesn't keep full screen either. Setting the frame directly works on every display
/// and leaves a zoomed window zoomed (checked 2026-12-17 with three displays).
@MainActor
final class WindowPlacement {
    private let key: String
    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    /// True from the start of entering full screen until the end of leaving it: the frame then is
    /// the screen's, not the window's own.
    private var fullScreen = false

    init(key: String) {
        self.key = key
        // The frame AppKit's autosave kept before this replaced it.
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame ProjectWindow")
    }

    private struct Saved: Codable {
        var frame: CGRect
        var fullScreen: Bool
    }

    /// Puts `window` where the remembered window was and follows it from now on, unless a visible
    /// window holds the place already.
    func adopt(_ window: NSWindow) {
        if let holder = self.window {
            if holder === window || holder.isVisible { return }
            release(holder)
        }
        self.window = window
        fullScreen = window.styleMask.contains(.fullScreen)
        if let saved = load() {
            let onScreen = NSScreen.screens.contains { $0.frame.intersection(saved.frame).width >= 100
                && $0.frame.intersection(saved.frame).height >= 100 }
            if onScreen { window.setFrame(saved.frame, display: true) }
            if saved.fullScreen, onScreen, !fullScreen {
                // Once the window is on screen, or it enters full screen on the main display.
                DispatchQueue.main.async { [weak window] in
                    guard let window, window.isVisible, !window.styleMask.contains(.fullScreen) else { return }
                    window.toggleFullScreen(nil)
                }
            }
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.save() }
            })
        }
        observers.append(center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.fullScreen = true
                self?.save()
            }
        })
        observers.append(center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.fullScreen = false
                self?.save()
            }
        })
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                if let self, let window { self.release(window) }
            }
        })
    }

    /// Stops following `window`; what was saved stays for the next window.
    func release(_ window: NSWindow) {
        guard self.window === window else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        self.window = nil
    }

    private func save() {
        guard let window, window.isVisible else { return }
        var saved = load() ?? Saved(frame: window.frame, fullScreen: false)
        // In full screen, keep the frame from before it, for when the window leaves full screen.
        if !fullScreen { saved.frame = window.frame }
        saved.fullScreen = fullScreen
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: key) }
    }

    private func load() -> Saved? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
    }
}

/// Reports the window a view is in.
struct WindowAccessor: NSViewRepresentable {
    var onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: WindowView, context: Context) {
        view.onWindow = onWindow
    }

    final class WindowView: NSView {
        var onWindow: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = self.window
            // Report after this layout pass rather than during it.
            DispatchQueue.main.async { [weak self] in self?.onWindow?(window) }
        }
    }
}
