import AppKit
import ScorePrepCore
import ScorePrepPlatform
import SwiftUI
import UniformTypeIdentifiers

/// The project window: packet pages on the left, the before/after comparison in the middle and
/// page details in the inspector.
struct ContentView: View {
    @Bindable var document: ProjectDocument
    @Environment(\.undoManager) private var undoManager

    @State private var session = PacketSession()
    @State private var previews = PreviewModel()
    @State private var exporter = ExportModel()
    @State private var numbers = PageNumbersModel()
    @State private var titleDraft = SongTitleDraft()
    @State private var overlayPlacement = PageNumberOverlayPlacement()
    /// Whether the page-number review is shown beside the page.
    @SceneStorage("showPageNumbers") private var showPageNumbers = false
    /// Whether the review list is shown while reviewing page numbers (the overlay shows either way).
    /// Remembered between runs and across windows, as it was when last changed.
    @AppStorage("showReviewList") private var showReviewList = true
    /// The review list's filter (set in the list), for stepping through the pages it shows.
    @AppStorage(PageNumberReviewView.Filter.storageKey) private var reviewFilter = PageNumberReviewView.Filter.all
    @State private var selection: Set<UUID> = []
    @State private var showInspector = true
    @State private var showLines = false
    /// Which part of a page-number change is shown, by the key held (Space, ←, →).
    @State private var numberChangeLayer = NumberChangeLayer.marked
    @State private var zoom = 1.0
    /// The swipe divider's position as a fraction of the page area's width, kept between pages.
    @State private var swipeDivider = 0.5
    @AppStorage("comparisonMode") private var comparisonMode = ComparisonMode.swipe
    /// Erase mode (Feature J), and the brush's width in page pixels.
    @State private var isErasing = false
    @State private var isSizingBrush = false
    @State private var eraserTool = EraserTool.brush
    /// The eraser stroke selected, as an index into its page's strokes.
    @State private var selectedStroke: (page: UUID, index: Int)?
    /// Set once a stroke has been selected in review, until another page is: Delete then acts only on
    /// strokes, so pressing it again (or holding it) can't remove the page from the packet.
    @State private var keepsDeleteForStrokes = false
    @AppStorage("eraserWidth") private var eraserWidth = 24.0
    @State private var isAddingScans = false
    @State private var locating: SourceFile?
    @State private var message: String?
    /// Set when exporting would leave page-number changes out: why, for the user to confirm.
    @State private var exportWarning: String?
    @State private var window: NSWindow?
    /// The Go to Page dialog, while it's open, and the number typed in it.
    @State private var goTo: GoToTarget?
    @State private var goToText = ""
    /// Why the typed page couldn't be shown; reported once the dialog has closed.
    @State private var goToProblem: String?

    var body: some View {
        NavigationSplitView {
            PageListView(project: document.project, session: session, selection: $selection,
                         onRemove: removePages, onSetMode: setMode, onSetRemoveEdges: setRemoveEdges, onMoveGroup: moveGroup,
                         onMovePages: movePages)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 420)
        } detail: {
            detail
        }
        .inspector(isPresented: $showInspector) {
            InspectorView(project: document.project, selection: selection, session: session,
                          preview: previews.preview, onSetMode: setMode, onSetRemoveEdges: setRemoveEdges,
                          onSetJPEGQuality: setJPEGQuality,
                          onGoToPage: { showGoTo(.packet) }, onGoToScanPage: { showGoTo(.scan($0)) },
                          numbers: numbers, titleDraft: titleDraft, onCommitSongTitle: commitSongTitle,
                          onNumberAction: numberAction, isReviewing: showPageNumbers)
                .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
        }
        .toolbar { toolbar }
        .focusedSceneValue(\.comparisonZoom, $zoom)
        .focusedSceneValue(\.showStaffLines, $showLines)
        .focusedSceneValue(\.comparisonMode, $comparisonMode)
        .focusedSceneValue(\.reviewPageNumbers, $showPageNumbers)
        .focusedSceneValue(\.showReviewList, $showReviewList)
        .focusedSceneValue(\.goToPage, goToPageAction)
        .focusedSceneValue(\.goToScanPage, goToScanPageAction)
        .focusedSceneValue(\.exportPDF, exportAction)
        .fileImporter(isPresented: $isAddingScans, allowedContentTypes: [.pdf],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { addScans(urls) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
            addScans(pdfs)
            return !pdfs.isEmpty
        }
        .background { WindowAccessor { window = $0 } }
        .background { PageStepKeys(onStep: stepPage) }
        .onChange(of: window) { _, window in
            if let window { ProjectWindows.shared.opened(document, in: window, addScans: addScans) }
        }
        .task { refresh() }
        .onChange(of: document.project) { refresh() }
        .onChange(of: session.revision) { numbers.update(project: document.project, session: session) }
        .onChange(of: selection) { updatePreview() }
        // Edge marks are marked on the page only while reviewing page numbers.
        .onChange(of: showPageNumbers) { updatePreview() }
        .sheet(isPresented: exportSheetBinding) { ExportSheet(exporter: exporter) }
        .modifier(Alerts(message: $message, exportWarning: $exportWarning, onExport: startExport))
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if showPageNumbers && showReviewList && !document.project.pages.isEmpty {
            ReviewSplitView {
                PageNumberReviewView(model: numbers, approval: numbers.approval(in: document.project),
                                     approvedPages: Set(numbers.approvedDrawings(in: document.project).keys),
                                     edgeMarks: edgeMarksToRemove,
                                     selection: $selection, onAction: numberAction, onApprove: approvePageNumbers)
            } detail: {
                pageDetail
            }
        } else {
            pageDetail
        }
    }

    /// Selects the next page (`step` +1) or the previous one (−1): in the review list's order and
    /// filter while it is shown, otherwise in packet order. From several selected pages, steps
    /// from the last one down or the first one up. Stops at the ends.
    private func stepPage(_ step: Int) {
        let packet = document.project.pages.map(\.id)
        let order = showPageNumbers && showReviewList
            ? PageNumberReviewView.shownPages(numbers, filter: reviewFilter, edgeMarks: edgeMarksToRemove)
            : packet
        guard !order.isEmpty else { return }
        // Where the selection is in packet order; the shown pages may not include it (filtered out).
        let packetIndex = Dictionary(uniqueKeysWithValues: packet.enumerated().map { ($1, $0) })
        let selected = selection.compactMap { packetIndex[$0] }
        let target: UUID?
        if step > 0 {
            if let from = selected.max() {
                target = order.first { (packetIndex[$0] ?? -1) > from }
            } else {
                target = order.first
            }
        } else {
            if let from = selected.min() {
                target = order.last { (packetIndex[$0] ?? Int.max) < from }
            } else {
                target = order.last
            }
        }
        if let target { selection = [target] }
    }

    /// Edge marks to be removed, by page: pages whose switch is on and where some were found.
    private var edgeMarksToRemove: [UUID: Int] {
        var marks: [UUID: Int] = [:]
        for entry in document.project.pages where entry.removeEdges {
            if let count = session.pageStates[entry.id]?.edgeMarks, count > 0 { marks[entry.id] = count }
        }
        return marks
    }

    @ViewBuilder
    private var pageDetail: some View {
        VStack(spacing: 0) {
            ForEach(session.missingSources) { source in
                MissingSourceBanner(source: source) { locating = source }
            }
            if isErasing {
                EraserBar(tool: $eraserTool, width: $eraserWidth, isSizing: $isSizingBrush, strokes: selectedEntry?.erasures.count ?? 0,
                          onRestore: restoreErased, onDone: { isErasing = false })
            }
            if let entry = selectedEntry, let preview = previews.preview,
               entry.holdsBackErasures(on: preview.fingerprint) {
                HeldBackErasuresBanner(onApply: { applyErasures(of: entry.id, to: preview.fingerprint) },
                                       onDiscard: restoreErased)
            }
            ZStack {
                if document.project.pages.isEmpty {
                    ContentUnavailableView {
                        Label("No Scans", systemImage: "doc.viewfinder")
                    } description: {
                        Text("Add scanned PDFs to build a packet. You can also drag them into this window.")
                    } actions: {
                        Button("Add Scans…") { isAddingScans = true }
                    }
                } else if selection.count != 1 {
                    ContentUnavailableView(selection.isEmpty ? "No Page Selected" : "\(selection.count) Pages Selected",
                                           systemImage: "doc.on.doc")
                } else if let preview = previews.preview {
                    comparison(preview)
                        .overlay(alignment: .bottomTrailing) {
                            if previews.isLoading {
                                ProgressView().controlSize(.small).padding()
                            }
                        }
                } else if let error = previews.error {
                    ContentUnavailableView("Can't Show This Page", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else {
                    loadingPlaceholder
                }
            }
            // The page area: the comparison and the loading placeholder share it, so the
            // page-number panel can stay in place between pages.
            .coordinateSpace(.named(PageNumberOverlay.space))
            .environment(overlayPlacement)
            .environment(\.numberChangeLayer, numberChangeLayer)
            .environment(\.selectedErasure, selectedErasure)
            .environment(\.hidesPreviewNumber, hidesPreviewNumber)
            .background { HoldKeys(layer: $numberChangeLayer, isActive: showsNumberChange) }
            .background { WindowKey(key: .delete, isActive: isErasing || keepsDeleteForStrokes, onPress: deleteSelectedStroke) }
        }
        .onChange(of: previewNumbering) { updatePreview() }
        .onChange(of: manualNumber != nil) { updatePreview() }
        .onChange(of: isErasing) {
            selectNoStroke()
            updatePreview()
        }
        .onChange(of: showPageNumbers) { selectNoStroke() }
        // The index is only good for the strokes it was chosen from (undo, a new stroke, another page).
        .onChange(of: selectedEntry?.erasures) { selectedStroke = nil }
        .onChange(of: selection) { selectNoStroke() }
        .focusedSceneValue(\.eraseMode, $isErasing)
        .sheet(isPresented: Binding(get: { goTo != nil }, set: { if !$0 { goTo = nil } }),
               onDismiss: showGoToProblem) {
            GoToPageSheet(title: goToTitle, message: goToMessage, text: $goToText,
                          onGo: goToPage, onCancel: { goTo = nil })
        }
        .fileImporter(isPresented: Binding(get: { locating != nil }, set: { if !$0 { locating = nil } }),
                      allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result, let source = locating { relocate(source, to: url) }
            locating = nil
        }
    }

    /// Shown while the selected page is being straightened. When reviewing page numbers, the
    /// page's panel stays where it was on the previous page (by default the upper middle of the
    /// right half, where the corrected page's top half goes), and the progress indicator moves to the left half.
    private var loadingPlaceholder: some View {
        GeometryReader { geometry in
            let size = geometry.size
            if let numberOverlay {
                ProgressView("Straightening…")
                    .position(x: size.width / 4, y: size.height / 2)
                PageNumberOverlay(info: numberOverlay, recordsPlacement: false)
                    .position(overlayPlacement.center ?? CGPoint(x: size.width * 0.75, y: size.height / 4))
            } else {
                ProgressView("Straightening…")
                    .position(x: size.width / 2, y: size.height / 2)
            }
        }
    }

    @ViewBuilder
    private func comparison(_ preview: PagePreview) -> some View {
        switch comparisonMode {
        case .swipe: ComparisonView(preview: preview, zoom: $zoom, showLines: showLines, numberOverlay: numberOverlay,
                                    manualNumber: manualNumber, eraser: eraser(for: preview), divider: $swipeDivider)
        case .sideBySide: SideBySideView(preview: preview, zoom: $zoom, showLines: showLines, numberOverlay: numberOverlay,
                                         manualNumber: manualNumber, eraser: eraser(for: preview))
        }
    }

    /// The selected page, when exactly one is selected.
    private var selectedEntry: PacketPageEntry? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return document.project.pages.first { $0.id == id }
    }

    /// The eraser for the page shown: in erase mode, in review (to select strokes), or while
    /// `preview` lacks the last strokes.
    private func eraser(for preview: PagePreview) -> PageEraser? {
        // Held back, they aren't on the page; and new ones can't be mixed with them.
        guard let entry = selectedEntry, !entry.holdsBackErasures(on: preview.fingerprint) else { return nil }
        // An undone stroke is still in the preview until the new one is ready.
        let pending = entry.erasures.filter { !preview.erasures.contains($0) }
        let canSelect = isErasing || (showPageNumbers && !entry.erasures.isEmpty)
        guard canSelect || !pending.isEmpty else { return nil }
        return PageEraser(pending: pending, strokes: entry.erasures, selected: selectedStrokeIndex(in: entry),
                          tool: eraserTool, marks: preview.marks, width: eraserWidth,
                          paper: preview.paper, isSizing: isSizingBrush, onErase: isErasing ? { erase($0, on: entry.id, image: preview.fingerprint) } : nil,
                          onSelect: canSelect ? { selectStroke($0, on: entry.id) } : nil)
    }

    private func selectStroke(_ index: Int?, on page: UUID) {
        selectedStroke = index.map { (page, $0) }
        if index != nil { keepsDeleteForStrokes = true }
    }

    private func selectNoStroke() {
        selectedStroke = nil
        keepsDeleteForStrokes = false
    }

    private func selectedStrokeIndex(in entry: PacketPageEntry) -> Int? {
        guard isErasing || showPageNumbers, let selectedStroke, selectedStroke.page == entry.id,
              entry.erasures.indices.contains(selectedStroke.index) else { return nil }
        return selectedStroke.index
    }

    private var selectedErasure: EraserStroke? {
        guard let entry = selectedEntry else { return nil }
        return selectedStrokeIndex(in: entry).map { entry.erasures[$0] }
    }

    /// Deletes the selected eraser stroke, bringing back what only it erased.
    private func deleteSelectedStroke() {
        guard let entry = selectedEntry, let index = selectedStrokeIndex(in: entry) else { return }
        selectedStroke = nil
        document.change("Delete Eraser Stroke", undoManager: undoManager) { project in
            guard let i = project.pages.firstIndex(where: { $0.id == entry.id }) else { return }
            project.pages[i].erasures.remove(at: index)
        }
    }

    /// Whether the page shown has a change marked on it (a page number, or edge marks removed while
    /// reviewing page numbers), which holding Space, ← or → changes.
    private var showsNumberChange: Bool {
        guard let preview = previews.preview else { return false }
        return (preview.numberMarks != nil || manualNumber != nil) && preview.after != nil
    }

    /// The page-number panel for the selected page, while reviewing page numbers.
    private var numberOverlay: PageNumberOverlayInfo? {
        guard showPageNumbers, selection.count == 1, let id = selection.first, let row = numbers.row(id) else { return nil }
        return PageNumberOverlayInfo(row: row, songTitle: numbers.songName(row),
                                     isApproved: numbers.approvedDrawings(in: document.project)[id] != nil)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button("Add Scans…", systemImage: "plus") { isAddingScans = true }
                .help("Add scanned PDFs to the packet")
        }
        ToolbarItem(placement: .status) {
            if let progress = session.progress {
                HStack(spacing: 8) {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                        .frame(width: 120)
                    Text("Analyzing \(progress.done) of \(progress.total)")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Stop", systemImage: "xmark.circle.fill") { session.cancel() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Stop analyzing")
                }
                // Keep the bar and the Stop button clear of the toolbar item's rounded ends.
                .padding(.horizontal, 10)
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("Comparison", selection: $comparisonMode) {
                ForEach(ComparisonMode.allCases, id: \.self) { mode in
                    Label(mode.title, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .help("Compare by swiping a divider (⌘1) or side by side (⌘2)")
            Toggle("Review", systemImage: "checklist", isOn: $showPageNumbers)
                .help("Review the changes to the pages: page numbers and edge marks (⌘R)")
            if showPageNumbers {
                Toggle("Review List", systemImage: "list.bullet.rectangle", isOn: $showReviewList)
                    .help("Show or hide the list of changes (⇧⌘R)")
            }
            Toggle("Erase", systemImage: "eraser", isOn: $isErasing)
                .help("Erase by hand on the corrected page (⌘B)")
            Toggle("Staff Lines", systemImage: "lines.measurement.horizontal", isOn: $showLines)
                .help("Show the detected staff lines (⌘L)")
            // The keyboard shortcuts for these are on the View menu items (ViewCommands).
            ControlGroup {
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom = ComparisonView.zoomedOut(zoom) }
                Button("Fit Page", systemImage: "arrow.up.left.and.down.right.magnifyingglass") { zoom = 1 }
                Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom = ComparisonView.zoomedIn(zoom) }
            }
            Button("Export PDF…", systemImage: "square.and.arrow.up") { exportPDF() }
                .disabled(exportAction == nil)
                .help("Export the packet as two PDFs, for printing and for tablets (⌘E)")
            Button("Inspector", systemImage: "sidebar.trailing") { showInspector.toggle() }
                .help("Show or hide the inspector")
        }
    }

    // MARK: Actions

    private func refresh() {
        session.sync(with: document.project)
        numbers.update(project: document.project, session: session)
        let live = Set(document.project.pages.map(\.id))
        selection = selection.intersection(live)
        if selection.isEmpty, let first = document.project.pages.first {
            selection = [first.id]
        }
        updatePreview()
    }

    private func updatePreview() {
        guard selection.count == 1, let id = selection.first,
              let entry = document.project.pages.first(where: { $0.id == id }),
              let url = session.sourceURLs[entry.sourceID]
        else {
            previews.show(nil)
            return
        }
        previews.show(.init(url: url, page: entry.page, mode: entry.mode, jpegQuality: document.project.jpegQuality,
                            numbering: previewNumbering, removeEdges: entry.removeEdges, markEdges: showPageNumbers,
                            needsAfter: manualNumber.map { $0.state != .automatic } ?? false || (isErasing && entry.mode == .off),
                            erasures: entry.erasures,
                            markErasures: showPageNumbers && !isErasing && !entry.erasures.isEmpty,
                            erasedOn: entry.erasedOn))
    }

    /// The page-number change in the selected page's preview. A number placed by hand is shown over
    /// the preview instead (`manualNumber`); the preview only has what goes with it: the old number
    /// or the remains of a cut-off one removed, and the page moved as for the program's own place. Its place is left out, so moving it doesn't make a new preview.
    private var previewNumbering: PageNumberDrawing? {
        guard var drawing = shownNumbering, drawing.manual else { return shownNumbering }
        guard drawing.automaticPlace != nil || !drawing.whiteOuts.isEmpty else { return nil }
        drawing.outerX = 0
        drawing.baselineY = 0
        return drawing
    }

    /// The number placed by hand on the selected page or, while reviewing, offered for placing or
    /// added by the program, which can be moved.
    private var manualNumber: ManualNumber? {
        guard selection.count == 1, let id = selection.first else { return nil }
        let onMove: ((PageNumberPlacement) -> Void)? = showPageNumbers ? { numberAction([id], .place($0)) } : nil
        if let drawing = shownNumbering, drawing.manual {
            return ManualNumber(drawing: drawing, state: .placed, onMove: onMove)
        }
        guard showPageNumbers, let row = numbers.row(id) else { return nil }
        if row.canMoveNumber, let drawing = row.layout.drawing {
            return ManualNumber(drawing: drawing, state: .automatic,
                                isInPreview: previews.preview?.drawnNumbering == drawing, onMove: onMove)
        }
        guard let guess = row.layout.guess else { return nil }
        return ManualNumber(drawing: guess, state: .guess, onMove: onMove)
    }

    /// Whether the preview still has the number as it was before it was moved, put back or changed.
    private var hidesPreviewNumber: Bool {
        guard let drawn = previews.preview?.drawnNumbering, let manualNumber else { return false }
        return drawn != manualNumber.drawing
    }

    /// The page-number change shown on the selected page: while reviewing page numbers, the
    /// proposed one; otherwise the approved one, which is what the export will draw.
    private var shownNumbering: PageNumberDrawing? {
        guard selection.count == 1, let id = selection.first else { return nil }
        if showPageNumbers { return numbers.row(id)?.layout.drawing }
        return numbers.approvedDrawings(in: document.project)[id]
    }

    private func addScans(_ urls: [URL]) {
        var added: [(SourceFile, Int)] = []
        var problems: [String] = []
        for url in urls {
            if document.project.sources.contains(where: { $0.lastKnownPath == url.path }) {
                problems.append("\(url.lastPathComponent) is already in the packet.")
                continue
            }
            do {
                let count = try ScanPDF(url: url).pageCount
                added.append((SourceFile(url: url, pageCount: count), count))
            } catch {
                problems.append("\(url.lastPathComponent): \(error)")
            }
        }
        if !problems.isEmpty { message = problems.joined(separator: "\n") }
        guard !added.isEmpty else { return }
        var newPages: [PacketPageEntry] = []
        document.changeUnlessOnlyLooking(added.count == 1 ? "Add Scan" : "Add Scans", undoManager: undoManager) { project in
            for (source, count) in added {
                project.sources.append(source)
                let pages = (1..<count + 1).map { PacketPageEntry(sourceID: source.id, page: $0) }
                project.pages += pages
                newPages += pages
            }
        }
        if let first = newPages.first { selection = [first.id] }
        RecentScans.shared.noteAdded(added.map { URL(fileURLWithPath: $0.0.lastKnownPath) })
    }

    private func removePages(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        document.change(ids.count == 1 ? "Remove Page" : "Remove Pages", undoManager: undoManager) { project in
            project.pages.removeAll { ids.contains($0.id) }
            let used = Set(project.pages.map(\.sourceID))
            project.sources.removeAll { !used.contains($0.id) }
        }
    }

    private func setMode(_ ids: Set<UUID>, _ mode: StraightenMode) {
        document.change("Change Straightening", undoManager: undoManager) { project in
            for i in project.pages.indices where ids.contains(project.pages[i].id) {
                project.pages[i].mode = mode
            }
        }
    }

    private func setRemoveEdges(_ ids: Set<UUID>, _ on: Bool) {
        document.change(on ? "Remove Edge Marks" : "Keep Edge Marks", undoManager: undoManager) { project in
            for i in project.pages.indices where ids.contains(project.pages[i].id) {
                project.pages[i].removeEdges = on
            }
        }
    }

    private func erase(_ stroke: EraserStroke, on id: UUID, image fingerprint: String) {
        document.change("Erase", undoManager: undoManager) { project in
            guard let i = project.pages.firstIndex(where: { $0.id == id }) else { return }
            project.pages[i].erasures.append(stroke)
            project.pages[i].erasedOn = fingerprint
        }
    }

    /// Applies a page's erasures to the image it has now, though they were made on another.
    private func applyErasures(of id: UUID, to fingerprint: String) {
        document.change("Apply Erasures", undoManager: undoManager) { project in
            guard let i = project.pages.firstIndex(where: { $0.id == id }) else { return }
            project.pages[i].erasedOn = fingerprint
        }
    }

    /// Brings back everything erased by hand on the selected page.
    private func restoreErased() {
        guard let id = selectedEntry?.id else { return }
        document.change("Restore Erased", undoManager: undoManager) { project in
            guard let i = project.pages.firstIndex(where: { $0.id == id }) else { return }
            project.pages[i].erasures = []
            project.pages[i].erasedOn = nil
        }
    }

    private func numberAction(_ ids: Set<UUID>, _ action: PageNumberAction) {
        guard !ids.isEmpty else { return }
        let name = switch action {
        case .setNumber: "Set Page Number"
        case .accept: ids.count == 1 ? "Accept Page Number" : "Accept Page Numbers"
        case .leaveUnnumbered: "Leave Unnumbered"
        case .startSong: "Start Song"
        case .continueSong: "Continue Song"
        case .leaveAsIs(let on): on ? "Leave Page As It Is" : "Allow Page Changes"
        case .automatic: "Use Automatic Number"
        case .place(let place): place == nil ? "Undo Placement" : "Place Page Number"
        }
        document.change(name, undoManager: undoManager) { project in
            for i in project.pages.indices where ids.contains(project.pages[i].id) {
                var edit = project.pages[i].numbering ?? PageNumberEdit()
                switch action {
                case .setNumber(let value): edit.number = .number(value)
                case .accept:
                    guard let row = numbers.row(project.pages[i].id) else { continue }
                    edit.number = row.reviewed.number.map { .number($0) } ?? .none
                case .leaveUnnumbered: edit.number = .none
                case .startSong: edit.songStart = true
                case .continueSong: edit.songStart = false
                case .leaveAsIs(let on): edit.leaveAsIs = on
                case .automatic: edit = PageNumberEdit()
                case .place(let place): edit.placement = place
                }
                project.pages[i].numbering = edit.isEmpty ? nil : edit
            }
        }
    }

    /// Applies the title being typed, if any. Unchanged text is only applied with `accept` (Return),
    /// which confirms a title read from the scan; no text goes back to that one.
    private func commitSongTitle(accept: Bool) {
        guard let page = titleDraft.page, let song = numbers.row(page)?.reviewed.song else { return }
        let title = numbers.title(ofSong: song)
        let typed = titleDraft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty {
            if let title, !title.isSuggestion { setSongTitle(song, nil) }
        } else if typed != title?.text || (accept && title?.isSuggestion == true) {
            setSongTitle(song, typed)
        }
    }

    /// Sets a song's title, on its first page only, so it stays with the song when songs are split.
    private func setSongTitle(_ song: Int, _ title: String?) {
        let pages = numbers.pages(ofSong: song)
        guard let first = pages.first else { return }
        let ids = Set(pages)
        document.change("Change Song Title", undoManager: undoManager) { project in
            for i in project.pages.indices where ids.contains(project.pages[i].id) {
                project.pages[i].songTitle = project.pages[i].id == first ? title : nil
            }
        }
    }

    /// Saves the current proposal as approved. Pages are changed only as approved.
    private func approvePageNumbers() {
        let proposal = numbers.proposal
        document.change("Approve Page Numbers", undoManager: undoManager) { project in
            project.approvedPageNumbers = ApprovedPageNumbers(date: .now, pages: proposal)
        }
    }

    private func setJPEGQuality(_ quality: Int) {
        document.change("Change JPEG Quality", undoManager: undoManager) { project in
            project.jpegQuality = quality
        }
    }

    private func moveGroup(_ index: Int, _ offset: Int) {
        var groups = PageGroup.groups(of: document.project)
        let target = index + offset
        guard groups.indices.contains(index), groups.indices.contains(target) else { return }
        groups.swapAt(index, target)
        document.change("Move Scan", undoManager: undoManager) { project in
            project.pages = groups.flatMap { $0.pages.map(\.entry) }
        }
    }

    /// Moves pages to just before the page `before`, or to the end of the packet. Pages keep
    /// their analysis and edits; only their order changes.
    private func movePages(_ ids: [UUID], before: UUID?) {
        let moving = Set(ids)
        guard !moving.isEmpty else { return }
        document.change(ids.count == 1 ? "Move Page" : "Move Pages", undoManager: undoManager) { project in
            var moved: [PacketPageEntry] = []
            project.pages.removeAll { entry in
                guard moving.contains(entry.id) else { return false }
                moved.append(entry)
                return true
            }
            let index = before.flatMap { id in project.pages.firstIndex { $0.id == id } } ?? project.pages.endIndex
            project.pages.insert(contentsOf: moved, at: index)
        }
    }

    private func relocate(_ source: SourceFile, to url: URL) {
        do {
            let count = try ScanPDF(url: url).pageCount
            let needed = document.project.pages.filter { $0.sourceID == source.id }.map(\.page).max() ?? 0
            guard count >= needed else {
                message = "\(url.lastPathComponent) has \(count) pages, but the packet uses page \(needed) of \(source.name)."
                return
            }
            var updated = SourceFile(url: url, pageCount: count)
            updated.id = source.id
            document.change("Locate Scan", undoManager: undoManager) { project in
                if let i = project.sources.firstIndex(where: { $0.id == source.id }) { project.sources[i] = updated }
            }
        } catch {
            message = "\(url.lastPathComponent): \(error)"
        }
    }

    // MARK: Go to Page

    /// The View menu's Go to Page action; nil while the packet is empty. The id names the document, so
    /// that the dialog opens in the front window when several projects are open.
    private var goToPageAction: MenuAction? {
        guard !document.project.pages.isEmpty else { return nil }
        return MenuAction(id: ObjectIdentifier(document)) { showGoTo(.packet) }
    }

    /// The View menu's Go to Scan Page action; nil unless one page of a known scan is selected.
    private var goToScanPageAction: MenuAction? {
        guard let id = selectedSourceID else { return nil }
        return MenuAction(id: [AnyHashable(ObjectIdentifier(document)), AnyHashable(id)]) { showGoTo(.scan(id)) }
    }

    /// The scan of the selected page, when exactly one page is selected and its scan is known.
    private var selectedSourceID: UUID? {
        guard selection.count == 1, let id = selection.first,
              let entry = document.project.pages.first(where: { $0.id == id }),
              document.project.source(entry.sourceID) != nil
        else { return nil }
        return entry.sourceID
    }

    private func showGoTo(_ target: GoToTarget) {
        guard !document.project.pages.isEmpty else { return }
        goToText = ""
        goTo = target
    }

    private var goToTitle: String {
        goTo == .packet ? "Go to Page" : "Go to Scan Page"
    }

    private var goToMessage: String {
        switch goTo {
        case .scan(let sourceID):
            guard let source = document.project.source(sourceID) else { return "" }
            return "Enter a page of “\(source.name)”, from 1 to \(source.pageCount)."
        case .packet, nil:
            return "Enter a page number from 1 to \(document.project.pages.count)."
        }
    }

    /// Selects the page typed in the Go to Page dialog, or explains why it can't.
    private func goToPage() {
        guard let target = goTo else { return }
        goTo = nil
        let text = goToText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        guard let number = Int(text) else {
            report("“\(text)” isn't a page number.")
            return
        }
        let pages = document.project.pages
        switch target {
        case .packet:
            guard pages.indices.contains(number - 1) else {
                report("There's no page \(number). The packet has pages 1 to \(pages.count).")
                return
            }
            selection = [pages[number - 1].id]
        case .scan(let sourceID):
            guard let source = document.project.source(sourceID) else { return }
            guard (1...max(source.pageCount, 1)).contains(number) else {
                report("“\(source.name)” has pages 1 to \(source.pageCount).")
                return
            }
            guard let entry = pages.first(where: { $0.sourceID == sourceID && $0.page == number }) else {
                report("Page \(number) of “\(source.name)” isn't in the packet.")
                return
            }
            selection = [entry.id]
        }
    }

    /// Notes `text` to show in an alert once the Go to Page dialog has closed.
    private func report(_ text: String) {
        goToProblem = text
    }

    private func showGoToProblem() {
        guard let problem = goToProblem else { return }
        goToProblem = nil
        message = problem
    }

    /// The File menu's Export PDF action; nil while the packet is empty or an export (or its warning
    /// or result) is showing. The id names the document, so that switching between project windows
    /// changes the action and the menu never exports the other window's packet.
    private var exportAction: MenuAction? {
        guard !document.project.pages.isEmpty, !exporter.isRunning, exportWarning == nil,
              !exportSheetBinding.wrappedValue
        else { return nil }
        return MenuAction(id: ObjectIdentifier(document)) { exportPDF() }
    }

    /// Exports both versions, first warning if page-number changes would be left out (not approved)
    /// or the printing version needs a check. Only approved changes are ever made.
    private func exportPDF() {
        // ⌘E leaves the title field in focus, so apply what is typed there first.
        commitSongTitle(accept: false)
        let project = document.project
        numbers.update(project: project, session: session)
        // The printing version depends on every page's number. Reading goes on if it was stopped.
        guard numbers.pending == 0, numbers.rows.map(\.id) == project.pages.map(\.id) else {
            if session.progress == nil { session.sync(with: project) }
            message = "The page numbers are still being read, and the printing version depends on them. Export again when the progress bar at the top of the window is gone."
            return
        }
        var warnings: [String] = []
        let unapproved = numbers.unapprovedChangeCount(in: project)
        if unapproved > 0 {
            warnings.append("\(unapproved) proposed page-number change\(unapproved == 1 ? " isn't" : "s aren't") approved and won't be made. Approve them first in Review to include them.")
        }
        let heldBack = project.pages.indices.filter {
            project.pages[$0].holdsBackErasures(on: session.pageStates[project.pages[$0].id]?.fingerprint)
        }.map { String($0 + 1) }
        if !heldBack.isEmpty {
            warnings.append("The scan of packet page\(heldBack.count == 1 ? "" : "s") \(heldBack.joined(separator: ", ")) has changed since you erased there by hand, so nothing will be erased there. Select the page to apply or discard its erasures.")
        }
        warnings += numbers.printWarnings()
        if !warnings.isEmpty {
            exportWarning = warnings.joined(separator: "\n\n")
            return
        }
        startExport()
    }

    private func startExport() {
        let base = document.configuration?.fileURL?.deletingPathExtension().lastPathComponent
            ?? document.project.sources.first.map { ($0.name as NSString).deletingPathExtension } ?? "Packet"
        exporter.export(project: document.project, sourceURLs: session.sourceURLs,
                        numbering: numbers.approvedDrawings(in: document.project),
                        printLayout: numbers.printLayout, coverTitles: numbers.coverTitles, suggestedName: base)
    }

    private var exportSheetBinding: Binding<Bool> {
        Binding(get: {
            if case .idle = exporter.state { return false }
            return true
        }, set: { if !$0 { exporter.dismiss() } })
    }
}

/// What the Go to Page dialog's number refers to: a page of the packet, or a page of one scan.
private enum GoToTarget: Equatable {
    case packet
    case scan(UUID)
}

/// The Go to Page dialog: a page number field, focused when it opens. Return goes, Escape cancels.
private struct GoToPageSheet: View {
    let title: String
    let message: String
    @Binding var text: String
    var onGo: () -> Void
    var onCancel: () -> Void
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text(message).foregroundStyle(.secondary)
            TextField("Page number", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Go", action: onGo)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
        .defaultFocus($isFieldFocused, true)
        .onAppear { isFieldFocused = true }
    }
}

private struct MissingSourceBanner: View {
    let source: SourceFile
    var locate: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text("Can't find “\(source.name)”. It was at \(source.lastKnownPath).")
                .lineLimit(2)
            Spacer()
            Button("Locate…", action: locate)
        }
        .padding(10)
        .background(.yellow.opacity(0.12))
    }
}

/// Shown above a page whose erasures were made on another image of it, e.g. an earlier scan.
private struct HeldBackErasuresBanner: View {
    var onApply: () -> Void
    var onDiscard: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text("This page's scan has changed since you erased on it, so nothing is erased. Your erasures may no longer be in the right places.")
                .lineLimit(2)
            Spacer()
            Button("Apply Anyway", action: onApply)
            Button("Discard Erasures", action: onDiscard)
        }
        .padding(10)
        .background(.yellow.opacity(0.12))
    }
}

/// The window's alerts: messages, and what to check before exporting.
private struct Alerts: ViewModifier {
    @Binding var message: String?
    @Binding var exportWarning: String?
    let onExport: () -> Void

    func body(content: Content) -> some View {
        content
            .alert("Score Prep", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") { message = nil }
            } message: {
                Text(message ?? "")
            }
            .alert("Export Anyway?",
                   isPresented: Binding(get: { exportWarning != nil }, set: { if !$0 { exportWarning = nil } })) {
                Button("Export") { exportWarning = nil; onExport() }
                Button("Cancel", role: .cancel) { exportWarning = nil }
            } message: {
                Text(exportWarning ?? "")
            }
    }
}

/// Progress and result of an export.
private struct ExportSheet: View {
    let exporter: ExportModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch exporter.state {
            case .idle:
                EmptyView()
            case .running(let done, let total):
                Text("Exporting…").font(.headline)
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                Text("\(done) of \(total) pages").monospacedDigit().foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { exporter.cancel() }
                }
            case .finished(let urls, let result):
                Text("Export Complete").font(.headline)
                Text(summary(result))
                ForEach(urls, id: \.self) { Label($0.lastPathComponent, systemImage: "doc.richtext") }
                ForEach(result.warnings, id: \.self) { Text($0).foregroundStyle(.secondary) }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                    Spacer()
                    Button("Done") { exporter.dismiss() }.keyboardShortcut(.defaultAction)
                }
            case .failed(let error):
                Text("Export Failed").font(.headline)
                Text(error)
                HStack {
                    Spacer()
                    Button("OK") { exporter.dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func summary(_ result: PDFStraightenResult) -> String {
        let count = { (s: PDFPageStatus) in result.pages.filter { $0.status == s }.count }
        var parts = ["\(count(.straightened)) straightened"]
        for (status, label) in [(PDFPageStatus.rotatedOnly, "rotated only"), (.unchanged, "unchanged"),
                                (.skipped, "not straightened"), (.unsupported, "copied as is"), (.failed, "failed")]
        where count(status) > 0 {
            parts.append("\(count(status)) \(label)")
        }
        let numbered = result.pages.count(where: { $0.numberDrawn != nil })
        let numbers = numbered > 0 ? " Page numbers changed on \(numbered) page\(numbered == 1 ? "" : "s")." : ""
        let held = result.pages.count(where: { $0.erasuresHeldBack == true })
        let erasures = held > 0 ? " Nothing was erased by hand on \(held) page\(held == 1 ? "" : "s") whose scan has changed." : ""
        return "\(result.pages.count) pages: \(parts.joined(separator: ", ")).\(numbers)\(erasures) Took \(Int(result.seconds.rounded())) s."
    }
}
