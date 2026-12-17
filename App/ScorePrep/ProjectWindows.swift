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
    }

    private var entries: [Entry] = []

    /// The name the project window's frame is saved under in user defaults.
    private static let frameName = "ProjectWindow"

    /// Call when `document`'s window appears.
    func opened(_ document: ProjectDocument, in window: NSWindow) {
        entries.removeAll { $0.document == nil || $0.window == nil }
        if document.configuration?.fileURL != nil {
            for entry in entries where entry.window !== window {
                if let other = entry.document, other.isPristine, let otherWindow = entry.window {
                    // Hand its saved frame over to the window replacing it.
                    otherWindow.setFrameAutosaveName("")
                    otherWindow.close()
                }
            }
        }
        rememberFrame(of: window)
        entries.append(Entry(document: document, window: window))
    }

    /// Puts the window where the last project window was and saves its frame whenever it moves
    /// or is resized. Only one window can use the saved frame at a time (AppKit's rule); Steve
    /// works on one project at a time, and further windows open where SwiftUI puts them.
    private func rememberFrame(of window: NSWindow) {
        guard window.frameAutosaveName != Self.frameName else { return }
        // A closed window that hasn't gone away yet still holds the name; release it.
        for entry in entries {
            if let other = entry.window, other !== window, !other.isVisible, other.frameAutosaveName == Self.frameName {
                other.setFrameAutosaveName("")
            }
        }
        guard window.setFrameAutosaveName(Self.frameName) else { return }
        window.setFrameUsingName(Self.frameName)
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
