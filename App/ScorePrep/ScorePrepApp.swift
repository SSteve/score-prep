import AppKit
import SwiftUI

@main
struct ScorePrepApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() {
        // With iCloud Drive on, macOS document apps start with an Open panel. Start with a new,
        // empty project instead; double-clicking a project in the Finder still opens it.
        UserDefaults.standard.register(defaults: ["NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
    }

    var body: some Scene {
        DocumentGroup { document in
            ContentView(document: document)
        } makeDocument: { configuration, _ in
            ProjectDocument(configuration: configuration)
        }
        .defaultSize(width: 1280, height: 860)
        .commands {
            InspectorCommands()
            ViewCommands()
            ExportCommands()
        }
    }
}

/// Skips the new, empty project when the app was launched to open files (a double-click in the
/// Finder), so only those files' windows appear.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var launchedToOpenFiles = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedToOpenFiles = event?.eventClass == AEEventClass(kCoreEventClass)
            && event?.eventID == AEEventID(kAEOpenDocuments)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        OpenRecentMenu.shared.install()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        !launchedToOpenFiles
    }
}
