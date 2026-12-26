import SwiftUI

extension FocusedValues {
    /// The front project window's comparison zoom (1 = fit the page).
    @Entry var comparisonZoom: Binding<Double>?
    /// Whether the front project window draws the detected staff lines.
    @Entry var showStaffLines: Binding<Bool>?
    /// How the front project window compares a page before and after.
    @Entry var comparisonMode: Binding<ComparisonMode>?
    /// Whether the front project window is reviewing page numbers (overlay on the corrected page).
    @Entry var reviewPageNumbers: Binding<Bool>?
    /// Whether the page-number review list is shown while reviewing.
    @Entry var showReviewList: Binding<Bool>?
    /// Whether the front project window is in erase mode (Feature J).
    @Entry var eraseMode: Binding<Bool>?
    /// Opens the front project window's Go to Page dialog (nil when the packet is empty).
    @Entry var goToPage: MenuAction?
    /// Opens Go to Scan Page for the selected page's scan (nil unless one page is selected).
    @Entry var goToScanPage: MenuAction?
    /// Exports the front project window's packet (nil when it is empty or already exporting).
    @Entry var exportPDF: MenuAction?
}

/// A menu action published as a focused value. A bare closure can't be compared, so SwiftUI would
/// treat every newly built one as a change and re-evaluate the menus on each update of the window.
/// Equality is by `id`, which must identify what the action does.
struct MenuAction: Equatable {
    let id: AnyHashable
    let perform: () -> Void

    func callAsFunction() { perform() }

    static func == (lhs: MenuAction, rhs: MenuAction) -> Bool { lhs.id == rhs.id }
}

/// View menu items for the comparison (the mode, the staff-line overlay and zoom) and Go to Page (Go to Scan Page with Option). They act on the front
/// project window through the focused values it publishes, and are disabled when there is none.
struct ViewCommands: Commands {
    @FocusedBinding(\.comparisonZoom) private var zoom
    @FocusedBinding(\.showStaffLines) private var showLines
    @FocusedBinding(\.comparisonMode) private var mode
    @FocusedBinding(\.reviewPageNumbers) private var reviewNumbers
    @FocusedBinding(\.showReviewList) private var showReviewList
    @FocusedBinding(\.eraseMode) private var isErasing
    @FocusedValue(\.goToPage) private var goToPage
    @FocusedValue(\.goToScanPage) private var goToScanPage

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
            Toggle("Review Changes", isOn: Binding(get: { reviewNumbers ?? false }, set: { reviewNumbers = $0 }))
                .keyboardShortcut("r")
                .disabled(reviewNumbers == nil)
            Toggle("Show Review List", isOn: Binding(get: { showReviewList ?? false }, set: { showReviewList = $0 }))
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(showReviewList == nil || reviewNumbers != true)
            Toggle("Erase by Hand", isOn: Binding(get: { isErasing ?? false }, set: { isErasing = $0 }))
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(isErasing == nil)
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
            Button("Go to Page…") { goToPage?() }
                .keyboardShortcut("g")
                .disabled(goToPage == nil)
                // Shown in place of Go to Page while Option is held (⌥⌘G).
                .modifierKeyAlternate(.option) {
                    Button("Go to Scan Page…") { goToScanPage?() }
                        .disabled(goToScanPage == nil)
                }
        }
    }
}

/// File ▸ Export PDF…, for the front project window.
struct ExportCommands: Commands {
    @FocusedValue(\.exportPDF) private var exportPDF

    var body: some Commands {
        CommandGroup(after: .importExport) {
            Button("Export PDF…", systemImage: "square.and.arrow.up") { exportPDF?() }
                .keyboardShortcut("e")
                .disabled(exportPDF == nil)
        }
    }
}
