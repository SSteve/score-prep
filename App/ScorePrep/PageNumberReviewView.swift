import ScorePrepCore
import SwiftUI

/// Edits to page numbers, applied to the pages given.
nonisolated enum PageNumberAction: Sendable {
    case setNumber(Int)
    /// Keeps the number the page has now (also a guess, or none), as decided by a person.
    case accept
    case leaveUnnumbered
    case startSong
    case continueSong
    /// true: never change the page itself; it keeps its number for the song.
    case leaveAsIs(Bool)
    /// Puts the added number here (Feature I); nil: back to where the program puts it.
    case place(PageNumberPlacement?)
    case automatic
}

/// The proposed page numbers, song by song, with what would change on each page. Nothing is
/// changed until Steve approves the proposal.
struct PageNumberReviewView: View {
    let model: PageNumbersModel
    let approval: PageNumbersModel.Approval
    /// Pages whose change is approved exactly as it is now proposed.
    var approvedPages: Set<UUID> = []
    /// Edge marks to be removed (Feature E), by page; such pages count as changes too.
    var edgeMarks: [UUID: Int] = [:]
    @Binding var selection: Set<UUID>
    var onAction: (Set<UUID>, PageNumberAction) -> Void
    var onApprove: () -> Void

    @AppStorage(Filter.storageKey) private var filter = Filter.all
    @State private var confirmingApproval = false

    enum Filter: String, CaseIterable {
        case all, changes, check
        static let storageKey = "pageNumberFilter"
        var title: String {
            switch self {
            case .all: "All Pages"
            case .changes: "Changes"
            case .check: "To Check"
            }
        }

        /// Whether the list shows `row` with this filter.
        func includes(_ row: PageNumberRow, edgeMarks: [UUID: Int]) -> Bool {
            switch self {
            case .all: true
            case .changes: row.change != .none || row.hasProblem || edgeMarks[row.id] != nil
            case .check: row.needsAttention
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.pending > 0 {
                ProgressView("Reading page numbers… \(model.pending) pages to go")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
        .confirmationDialog(approveTitle, isPresented: $confirmingApproval) {
            Button("Approve") { onApprove() }
        } message: {
            Text(approveMessage)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Review").font(.headline)
                Spacer()
                approvalLabel
            }
            if model.pending == 0 {
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            // The approve button goes on a row of its own only when it wouldn't fit beside the filter.
            ViewThatFits(in: .horizontal) {
                HStack {
                    filterPicker
                    Spacer()
                    approveButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    filterPicker
                    approveButton
                }
            }
        }
        .padding(12)
    }

    private var filterPicker: some View {
        Picker("Show", selection: $filter) {
            ForEach(Filter.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private var approveButton: some View {
        Button(approveButtonTitle) { confirmingApproval = true }
            .disabled(!canApprove)
            .help("Approve the proposed page numbers. Nothing is changed before you do.")
            .fixedSize()
    }

    private var summary: String {
        var parts = ["\(model.songCount) songs", "\(model.changeCount) pages to change"]
        if model.attentionCount > 0 { parts.append("\(model.attentionCount) to check") }
        if !edgeMarks.isEmpty { parts.append("\(edgeMarks.count) with edge marks") }
        let added = model.printLayout.addedCount
        if added > 0 { parts.append("\(added) added for printing") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var approvalLabel: some View {
        switch approval {
        case .notReady:
            EmptyView()
        case .notApproved:
            Label("Not approved", systemImage: "circle.dashed")
                .foregroundStyle(.secondary)
        case .approved(let date):
            Label("Approved \(date.formatted(date: .abbreviated, time: .shortened))", systemImage: "checkmark.seal.fill")
                .foregroundStyle(.green)
        case .changedSinceApproval:
            Label("Changed since approval", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    private var canApprove: Bool {
        switch approval {
        case .notApproved, .changedSinceApproval: true
        case .notReady, .approved: false
        }
    }

    private var approveButtonTitle: String {
        switch model.changeCount {
        case 0: "Approve Page Numbers…"
        case 1: "Approve 1 Change…"
        case let count: "Approve All \(count) Changes…"
        }
    }

    private var approveTitle: String {
        "Approve \(model.changeCount) page-number change\(model.changeCount == 1 ? "" : "s")?"
    }

    private var approveMessage: String {
        var text = "Only approved changes are made to the pages, and only in exported files: the scans themselves are never changed. Any later edit needs approving again."
        if model.attentionCount > 0 {
            text += " \(model.attentionCount) page\(model.attentionCount == 1 ? " is" : "s are") still marked to check; they will be changed as listed, and pages whose change can't be made are left as they are."
        }
        return text
    }

    // MARK: List

    private var list: some View {
        let groups = model.groups.compactMap { group -> SongGroup? in
            let rows = group.rows.filter(include)
            guard !rows.isEmpty || (filter == .changes && !group.added.isEmpty) else { return nil }
            var shown = group
            shown.rows = rows
            return shown
        }
        return ScrollViewReader { proxy in
            List(selection: $selection) {
                ForEach(groups) { group in
                    let songTitle = group.song.flatMap { model.title(ofSong: $0)?.text }
                    Section(group.title(songTitle)) {
                        if filter != .check {
                            ForEach(group.added, id: \.self) { page in
                                AddedPageRow(page: page, title: songTitle).selectionDisabled()
                            }
                        }
                        ForEach(group.rows) { row in
                            ReviewRow(row: row, edgeMarks: edgeMarks[row.id] ?? 0,
                                      isApproved: approvedPages.contains(row.id)).tag(row.id)
                        }
                    }
                }
            }
            .overlay {
                if groups.isEmpty {
                    ContentUnavailableView(filter == .check ? "Nothing to Check" : "No Changes",
                                           systemImage: "checkmark.circle")
                }
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                if !ids.isEmpty { menu(ids) }
            }
            .onChange(of: selection) {
                if selection.count == 1, let id = selection.first { proxy.scrollTo(id) }
            }
        }
    }

    private func include(_ row: PageNumberRow) -> Bool {
        filter.includes(row, edgeMarks: edgeMarks)
    }

    /// The pages the list shows, in its order.
    static func shownPages(_ model: PageNumbersModel, filter: Filter, edgeMarks: [UUID: Int]) -> [UUID] {
        guard model.pending == 0 else { return [] }
        return model.groups.flatMap { $0.rows.filter { filter.includes($0, edgeMarks: edgeMarks) }.map(\.id) }
    }

    @ViewBuilder
    private func menu(_ ids: Set<UUID>) -> some View {
        Button(ids.count == 1 ? "Accept Number" : "Accept Numbers") { onAction(ids, .accept) }
            .disabled(!ids.contains { model.row($0).map { $0.reviewed.source != .edited } ?? false })
        Divider()
        Button("Start a Song Here") { onAction(ids, .startSong) }
        Button("Continue the Previous Song") { onAction(ids, .continueSong) }
        Divider()
        Button("Leave Unnumbered") { onAction(ids, .leaveUnnumbered) }
        Button("Use Automatic Number") { onAction(ids, .automatic) }
        Divider()
        Button("Leave Page As It Is") { onAction(ids, .leaveAsIs(true)) }
        Button("Allow Page Changes") { onAction(ids, .leaveAsIs(false)) }
    }
}

/// A page the printing version adds before a song (Feature C): blank, or a cover with its title.
private struct AddedPageRow: View {
    let page: PrintLayout.Page
    let title: String?

    private var isCover: Bool {
        if case .cover = page { true } else { false }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isCover ? "text.page" : "document")
                .foregroundStyle(.blue)
                .frame(width: 34, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(isCover ? "Cover page: \(title ?? "no title yet")" : "Blank page")
                    .foregroundStyle(isCover && title == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                Text("Added for printing")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 1)
        .accessibilityElement(children: .combine)
    }
}

private struct ReviewRow: View {
    let row: PageNumberRow
    let edgeMarks: Int
    let isApproved: Bool

    /// What the icon means, with whether the change is approved.
    private var changeHelp: String {
        guard row.change != .none else { return row.changeDescription }
        return "\(row.changeDescription) (\(isApproved ? "approved" : "not approved yet"))"
    }

    var body: some View {
        let r = row.reviewed
        HStack(spacing: 10) {
            Text("\(row.number)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text("Printed: \(r.printedDescription)")
                HStack(spacing: 6) {
                    Text(row.problemTitle ?? row.statusTitle)
                        .foregroundStyle(row.needsAttention ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    if edgeMarks > 0 {
                        Label(edgeMarks == 1 ? "1 edge mark" : "\(edgeMarks) edge marks", systemImage: "eraser")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
            }
            Spacer()
            Text(r.number.map(String.init) ?? "—")
                .font(.title3.monospacedDigit().weight(row.change == .none ? .regular : .semibold))
                .foregroundStyle(r.number == nil ? .secondary : .primary)
                .frame(minWidth: 30, alignment: .trailing)
            Image(systemName: row.changeSystemImage(isApproved: isApproved))
                .foregroundStyle(row.hasProblem ? AnyShapeStyle(.orange)
                                 : row.change == .none ? AnyShapeStyle(.tertiary)
                                 : row.isPlacedByHand ? AnyShapeStyle(ManualNumberView.green) : AnyShapeStyle(.blue))
                .frame(width: 18)
                .help(changeHelp)
                .accessibilityLabel(changeHelp)
        }
        .padding(.vertical, 1)
        .accessibilityElement(children: .combine)
    }
}
