import SwiftUI

@main
struct ScorePrepApp: App {
    var body: some Scene {
        DocumentGroup { document in
            ContentView(document: document)
        } makeDocument: { _, _ in
            ProjectDocument()
        }
        .defaultSize(width: 1280, height: 860)
        .commands {
            InspectorCommands()
        }
    }
}
