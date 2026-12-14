import AppKit
import SwiftUI

/// Closes the new, empty project window when a saved project is opened, as Preview and TextEdit
/// do, so opening a file replaces the window the app started with.
@MainActor
final class ProjectWindows {
    static let shared = ProjectWindows()

    private struct Entry {
        weak var document: ProjectDocument?
        weak var window: NSWindow?
    }

    private var entries: [Entry] = []

    /// Call when `document`'s window appears.
    func opened(_ document: ProjectDocument, in window: NSWindow) {
        entries.removeAll { $0.document == nil || $0.window == nil }
        if document.configuration?.fileURL != nil {
            for entry in entries where entry.window !== window {
                if let other = entry.document, other.isPristine { entry.window?.close() }
            }
        }
        entries.append(Entry(document: document, window: window))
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
