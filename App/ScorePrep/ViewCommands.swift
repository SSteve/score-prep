import SwiftUI

extension FocusedValues {
    /// The front project window's comparison zoom (1 = fit the page).
    @Entry var comparisonZoom: Binding<Double>?
    /// Whether the front project window draws the detected staff lines.
    @Entry var showStaffLines: Binding<Bool>?
    /// How the front project window compares a page before and after.
    @Entry var comparisonMode: Binding<ComparisonMode>?
}

/// View menu items for the comparison: the mode, the staff-line overlay and zoom. They act on the front
/// project window through the focused values it publishes, and are disabled when there is none.
struct ViewCommands: Commands {
    @FocusedBinding(\.comparisonZoom) private var zoom
    @FocusedBinding(\.showStaffLines) private var showLines
    @FocusedBinding(\.comparisonMode) private var mode

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            ForEach(Array(ComparisonMode.allCases.enumerated()), id: \.element) { index, item in
                Toggle(item.title, isOn: Binding(get: { mode == item }, set: { if $0 { mode = item } }))
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                    .disabled(mode == nil)
            }
            Divider()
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
