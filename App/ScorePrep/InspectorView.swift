import ScorePrepCore
import ScorePrepPlatform
import SwiftUI

/// Details of the selected page(s) and their straightening settings.
struct InspectorView: View {
    let project: ProjectFile
    let selection: Set<UUID>
    let session: PacketSession
    /// The preview of the selected page, if it's loaded.
    let preview: PagePreview?
    var onSetMode: (Set<UUID>, StraightenMode) -> Void
    var onSetRemoveEdges: (Set<UUID>, Bool) -> Void
    var onSetJPEGQuality: (Int) -> Void
    /// Opens the Go to Page dialog for packet pages, or for pages of one scan.
    var onGoToPage: () -> Void
    var onGoToScanPage: (UUID) -> Void
    /// The page-number review (Feature B), and edits to it.
    let numbers: PageNumbersModel
    /// The song title being typed, and applying it; `accept` also confirms one read from the scan.
    let titleDraft: SongTitleDraft
    var onCommitSongTitle: (_ accept: Bool) -> Void
    var onNumberAction: (Set<UUID>, PageNumberAction) -> Void
    /// Whether the changes are being reviewed, so a number waiting to be placed is on the page.
    var isReviewing = false

    /// The slider's value while it's being dragged; committed (one undo step) when released.
    @State private var draftQuality: Double?

    /// The JPEG quality field's text while it's being edited.
    @State private var qualityText = ""
    @FocusState private var isEditingQuality: Bool

    /// The page number field's text while it's being edited.
    @State private var numberText = ""
    /// The page whose number is being typed, so the text goes to it even if the selection changes.
    @State private var numberPage: UUID?
    @FocusState private var isEditingNumber: Bool

    static let qualityRange = 10...100

    var body: some View {
        let selected = project.pages.enumerated().filter { selection.contains($0.element.id) }
        Form {
            if selected.count == 1, let (index, entry) = selected.first {
                pageSection(number: index + 1, entry: entry)
                pageNumberSection(entry: entry)
                if let song = numbers.row(entry.id)?.reviewed.song, let first = numbers.pages(ofSong: song).first {
                    SongSection(song: song, firstPage: first, title: numbers.title(ofSong: song), draft: titleDraft,
                                onCommit: onCommitSongTitle)
                        .id(first)
                }
                straighteningSection(entry: entry, state: session.pageStates[entry.id])
                edgesSection([entry])
            } else if selected.count > 1 {
                Section("\(selected.count) Pages Selected") {
                    modePicker(Set(selected.map(\.element.id)), modes: Set(selected.map(\.element.mode)))
                }
                edgesSection(selected.map(\.element))
            } else {
                Text("Select a page to see its details.")
                    .foregroundStyle(.secondary)
            }
            exportSection(showPage: selected.count == 1)
        }
        .formStyle(.grouped)
    }

    private func pageSection(number: Int, entry: PacketPageEntry) -> some View {
        let state = session.pageStates[entry.id]
        let source = project.source(entry.sourceID)
        return Section {
            LabeledContent("Scan", value: source?.name ?? "Missing")
            LabeledContent("Scan page", value: source.map { "\(entry.page) of \($0.pageCount)" } ?? "\(entry.page)")
                // The whole row opens Go to Scan Page.
                .contentShape(Rectangle())
                .onTapGesture { if source != nil { onGoToScanPage(entry.sourceID) } }
                .help("Go to a page of this scan (⌥⌘G)")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: "Go to Scan Page") { onGoToScanPage(entry.sourceID) }
            if let image = state?.image {
                LabeledContent("Image", value: "\(image.width) × \(image.height) px")
                LabeledContent("Resolution", value: "\(Int(image.dpi.rounded())) dpi")
                LabeledContent("Format", value: image.formatDescription)
            }
        } header: {
            Button("Page \(number) of \(project.pages.count)", action: onGoToPage)
                .buttonStyle(.plain)
                .help("Go to a page (⌘G)")
        }
    }

    @ViewBuilder
    private func pageNumberSection(entry: PacketPageEntry) -> some View {
        Section("Page Number") {
            if let row = numbers.row(entry.id) {
                let r = row.reviewed
                LabeledContent("Printed", value: r.printedDescription)
                // Typed numbers are applied on Return or when the field loses focus.
                TextField("Number", text: Binding(
                    get: { isEditingNumber && numberPage == entry.id ? numberText : (r.number.map(String.init) ?? "") },
                    set: { numberText = $0 }
                ), prompt: Text("None"))
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .focused($isEditingNumber)
                // Return also accepts the number shown, so a guess can be confirmed as it is.
                .onSubmit { commitNumber(accept: true) }
                // Selecting another page ends the edit: the typed number goes to the page it was typed for.
                .onChange(of: entry.id) {
                    guard isEditingNumber else { return }
                    commitNumber()
                    numberPage = nil
                    isEditingNumber = false
                }
                .onChange(of: isEditingNumber) { _, editing in
                    if editing {
                        numberPage = entry.id
                        numberText = r.number.map(String.init) ?? ""
                    } else {
                        commitNumber()
                        numberPage = nil
                    }
                }
                // Off: the page keeps its number for the song, but nothing is drawn on it.
                Toggle(isOn: Binding(
                    get: { !r.leftAsIs },
                    set: { onNumberAction([entry.id], .leaveAsIs(!$0)) }
                )) {
                    Text("Change")
                    Text(row.changeDescription)
                }
                .disabled(r.neededChange == .none && !r.leftAsIs)
                .help("Turn off to leave this page as it is: it keeps its number, but nothing is added, whited out or moved.")
                placementRow(row)
                LabeledContent("Decided by", value: r.statusTitle)
                Toggle("Starts a song", isOn: Binding(
                    get: { row.startsSong },
                    set: { onNumberAction([entry.id], $0 ? .startSong : .continueSong) }
                ))
                HStack {
                    Button("Leave Unnumbered") { onNumberAction([entry.id], .leaveUnnumbered) }
                        .disabled(r.number == nil)
                    Spacer()
                    Button("Use Automatic") { onNumberAction([entry.id], .automatic) }
                        .disabled(entry.numbering == nil)
                }
            } else if numbers.pending > 0 {
                Text("Reading page numbers…").foregroundStyle(.secondary)
            } else {
                Text("Not read.").foregroundStyle(.secondary)
            }
        }
    }

    /// For a number whose place a person decides (Feature I): keeping the guess, adding a number where
    /// one seems to be printed, or undoing a place.
    @ViewBuilder
    private func placementRow(_ row: PageNumberRow) -> some View {
        if let guess = row.layout.guess {
            if isReviewing {
                LabeledContent {
                    Button("Keep Here") { onNumberAction([row.id], .place(PageNumberPlacement(guess))) }
                        .help("Use the place where the number is shown, without moving it.")
                } label: {
                    Text("Place")
                    Text(row.reviewed.change == .add ? "Drag the green number into place. It isn't added until you do."
                         : "Drag the green number into place. The old number stays until you do.")
                }
            } else {
                LabeledContent("Place") { Text("Turn on Review (⌘R) to place it by hand.") }
            }
        } else if let anyway = row.layout.anyway {
            // The page's own number seems to be printed, but a person can see that it isn't, or not well.
            if isReviewing {
                LabeledContent {
                    Button("Add Number Anyway") { onNumberAction([row.id], .place(PageNumberPlacement(anyway))) }
                        .help("Add the number in green, to drag into place. Erase what is left of the old one with the eraser (⌘B).")
                } label: {
                    Text("Place")
                    Text("If the printed number is missing or damaged.")
                }
            } else {
                LabeledContent("Place") { Text("Turn on Review (⌘R) to add a number anyway.") }
            }
        } else if row.isPlacedByHand {
            LabeledContent("Place") {
                Button("Undo Placement") { onNumberAction([row.id], .place(nil)) }
                    .help("Go back to where the program puts the number, if it can.")
            }
        } else if isReviewing, row.canMoveNumber {
            LabeledContent("Place") { Text("Drag the number on the page to move it.") }
        }
    }

    /// Applies the typed page number. Empty leaves the page unnumbered; anything else that isn't a
    /// positive number puts the current value back. With `accept` (Return), an unchanged number is
    /// kept as decided by a person, unless it already was.
    private func commitNumber(accept: Bool = false) {
        guard let id = numberPage, let row = numbers.row(id) else { return }
        let current = row.reviewed.number
        let decided = row.reviewed.source == .edited
        let text = numberText.trimmingCharacters(in: .whitespaces)
        if text.isEmpty {
            if current != nil || (accept && !decided) { onNumberAction([id], .leaveUnnumbered) }
        } else if let value = Int(text), value > 0 {
            if value != current || (accept && !decided) { onNumberAction([id], .setNumber(value)) }
        } else {
            numberText = current.map(String.init) ?? ""
        }
    }

    @ViewBuilder
    private func straighteningSection(entry: PacketPageEntry, state: PageState?) -> some View {
        Section("Straightening") {
            modePicker([entry.id], modes: [entry.mode])
            LabeledContent("Result", value: (state?.status ?? .waiting).title)
            if let reason = state?.reason {
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let report = state?.report, report.action != .unchanged {
                LabeledContent("Tilt", value: String(format: "%+.2f°", report.tiltDegrees))
                if report.action == .straightened {
                    LabeledContent("Largest warp", value: String(format: "%.1f px", report.maxWarpPixels))
                }
                LabeledContent("Staves", value: "\(report.staffCount)")
            }
        }
        if let before = state?.before, before.staffCount > 0 {
            Section {
                measurementRow("Before", before)
                if let after = preview?.afterMeasurement {
                    measurementRow("After", after)
                }
            } header: {
                Text("Worst Staff Angle and Bend")
            } footer: {
                Text("Target after straightening: under 0.1° and 1 px.")
            }
        }
    }

    /// The edge-mark switch (Feature E) for `entries`, and for one page what was found.
    @ViewBuilder
    private func edgesSection(_ entries: [PacketPageEntry]) -> some View {
        let on = entries.filter(\.removeEdges).count
        Section {
            Toggle("Remove edge marks", isOn: Binding(
                get: { on == entries.count },
                set: { onSetRemoveEdges(Set(entries.map(\.id)), $0) }
            ))
            if entries.count > 1, on > 0, on < entries.count {
                Text("On for \(on) of \(entries.count) pages.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if entries.count == 1, entries[0].removeEdges, let preview {
                LabeledContent("Found", value: edgeCount(preview.edgeMarks))
            }
        } header: {
            Text("Edges")
        } footer: {
            Text("Copy edges and scanner shadows along the page's edges are whited out. Hold ← in Review to see them.")
        }
    }

    private func edgeCount(_ n: Int?) -> String {
        guard let n else { return "Not checked" }
        return n == 0 ? "None" : n == 1 ? "1 mark" : "\(n) marks"
    }

    private func exportSection(showPage: Bool) -> some View {
        let quality = draftQuality ?? Double(project.jpegQuality)
        return Section {
            // Typed text is applied on Return or when the field loses focus, not per keystroke.
            TextField("JPEG quality", text: Binding(
                get: { isEditingQuality ? qualityText : "\(Int(quality))" },
                set: { qualityText = $0 }
            ))
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .focused($isEditingQuality)
            .onSubmit(commitQualityText)
            .onChange(of: isEditingQuality) { _, editing in
                if editing { qualityText = "\(project.jpegQuality)" } else { commitQualityText() }
            }
            Slider(value: Binding(get: { quality }, set: { draftQuality = $0 }), in: Double(Self.qualityRange.lowerBound)...Double(Self.qualityRange.upperBound), step: 5) {
                Text("JPEG quality")
            } minimumValueLabel: {
                Text("Smaller")
            } maximumValueLabel: {
                Text("Better")
            } onEditingChanged: { editing in
                guard !editing, let draft = draftQuality else { return }
                draftQuality = nil
                if Int(draft) != project.jpegQuality { onSetJPEGQuality(Int(draft)) }
            }
            .labelsHidden()
            if showPage, let preview, preview.isJPEG {
                LabeledContent("This page", value: pageSize(preview))
            }
        } header: {
            Text("Export")
        } footer: {
            Text("For straightened color and grayscale pages in this packet. Black-and-white pages are lossless, and unchanged pages are copied as they are. 50 looks the same as the scan.")
        }
    }

    /// Applies the typed quality, limited to the allowed range; anything that isn't a number
    /// puts the current value back.
    private func commitQualityText() {
        guard let value = Int(qualityText.trimmingCharacters(in: .whitespaces)) else {
            qualityText = "\(project.jpegQuality)"
            return
        }
        let clamped = min(max(value, Self.qualityRange.lowerBound), Self.qualityRange.upperBound)
        qualityText = "\(clamped)"
        if clamped != project.jpegQuality { onSetJPEGQuality(clamped) }
    }

    private func pageSize(_ preview: PagePreview) -> String {
        let kb = { (bytes: Int) in "\(Int((Double(bytes) / 1024).rounded())) KB" }
        guard let after = preview.afterBytes else { return "\(kb(preview.beforeBytes)), unchanged" }
        return "\(kb(preview.beforeBytes)) → \(kb(after))"
    }

    private func measurementRow(_ label: String, _ m: PageMeasurement) -> some View {
        LabeledContent(label, value: String(format: "%.3f°, %.2f px", m.maxStaffAngleDegrees, m.maxVerticalExcursionPixels))
    }

    private func modePicker(_ ids: Set<UUID>, modes: Set<StraightenMode>) -> some View {
        Picker("Mode", selection: Binding(
            get: { modes.count == 1 ? modes.first : nil },
            set: { if let mode = $0 { onSetMode(ids, mode) } }
        )) {
            if modes.count > 1 {
                Text("Mixed").tag(StraightenMode?.none)
            }
            ForEach(StraightenMode.allCases, id: \.self) { mode in
                Text(mode.title).tag(Optional(mode))
            }
        }
    }
}

/// The title of the selected page's song, printed on its cover page (Feature C).
private struct SongSection: View {
    let song: Int
    let firstPage: UUID
    let title: (text: String, isSuggestion: Bool)?
    let draft: SongTitleDraft
    var onCommit: (_ accept: Bool) -> Void

    @FocusState private var isEditing: Bool

    var body: some View {
        Section {
            // Typed text is applied on Return, when the field loses focus or goes away, and on export.
            TextField("Title", text: Binding(
                get: { draft.page == firstPage ? draft.text : title?.text ?? "" },
                set: { if draft.page == firstPage { draft.text = $0 } }
            ), prompt: Text("None"))
            .focused($isEditing)
            // Return also confirms a title read from the scan as it is.
            .onSubmit { onCommit(true) }
            .onChange(of: isEditing) { _, editing in
                if editing { begin() } else { end() }
            }
            if let title, title.isSuggestion {
                LabeledContent("Read from the scan") {
                    Button("Confirm") {
                        begin()
                        onCommit(true)
                        if !isEditing { draft.page = nil }
                    }
                }
            }
        } header: {
            Text("Song \(song + 1)")
        } footer: {
            Text("Printed on the cover page, if the printing version needs one. Leave empty to use the title read from the scan.")
        }
        // Another song's page was selected while typing.
        .onDisappear(perform: end)
    }

    private func begin() {
        guard draft.page != firstPage else { return }
        onCommit(false)   // what was typed for another song, if anything
        draft.text = title?.text ?? ""
        draft.page = firstPage
    }

    private func end() {
        guard draft.page == firstPage else { return }
        onCommit(false)
        draft.page = nil
    }
}

extension PageImageInfo {
    var formatDescription: String {
        let kind = bitsPerComponent == 1 ? "Black and white (1-bit)" : components == 3 ? "Color" : "Grayscale"
        return "\(kind), \(encoding == .jpeg ? "JPEG" : "lossless")"
    }
}
