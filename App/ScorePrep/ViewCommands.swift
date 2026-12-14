import SwiftUI

extension FocusedValues {
    /// The front project window's comparison zoom (1 = fit the page).
    @Entry var comparisonZoom: Binding<Double>?
    /// Whether the front project window draws the detected staff lines.
    @Entry var showStaffLines: Binding<Bool>?
}

/// View menu items for the comparison: the staff-line overlay and zoom. They act on the front
/// project window through the focused values it publishes, and are disabled when there is none.
struct ViewCommands: Commands {
    @FocusedBinding(\.comparisonZoom) private var zoom
    @FocusedBinding(\.showStaffLines) private var showLines

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Toggle("Show Staff Lines", isOn: Binding(get: { showLines ?? false }, set: { showLines = $0 }))
                .keyboardShortcut("l")
                .disabled(showLines == nil)
            Divider()
            Button("Zoom In") { zoom.map { zoom = ComparisonView.zoomedIn($0) } }
                .keyboardShortcut("+")
                .disabled(zoom.map { $0 >= ComparisonView.zoomRange.upperBound } ?? true)
            Button("Zoom Out") { zoom.map { zoom = ComparisonView.zoomedOut($0) } }
                .keyboardShortcut("-")
                .disabled(zoom.map { $0 <= ComparisonView.zoomRange.lowerBound } ?? true)
            Button("Zoom to Fit Page") { zoom = 1 }
                .keyboardShortcut("0")
                .disabled(zoom == nil)
            Divider()
        }
    }
}
