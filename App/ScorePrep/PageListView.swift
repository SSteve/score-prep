import ScorePrepPlatform
import SwiftUI

/// A run of consecutive packet pages from the same scan, shown as one sidebar section.
struct PageGroup: Identifiable {
    var id: UUID { pages[0].entry.id }
    var source: SourceFile?
    var pages: [(number: Int, entry: PacketPageEntry)]

    static func groups(of project: ProjectFile) -> [PageGroup] {
        var groups: [PageGroup] = []
        for (i, entry) in project.pages.enumerated() {
            if let last = groups.last, last.pages.last?.entry.sourceID == entry.sourceID {
                groups[groups.count - 1].pages.append((i + 1, entry))
            } else {
                groups.append(PageGroup(source: project.source(entry.sourceID), pages: [(i + 1, entry)]))
            }
        }
        return groups
    }
}

/// The packet's pages in order, grouped by scan, with thumbnails and status badges.
struct PageListView: View {
    let project: ProjectFile
    let session: PacketSession
    @Binding var selection: Set<UUID>
    var onRemove: (Set<UUID>) -> Void
    var onSetMode: (Set<UUID>, StraightenMode) -> Void
    var onMoveGroup: (_ groupIndex: Int, _ offset: Int) -> Void

    var body: some View {
        let groups = PageGroup.groups(of: project)
        ScrollViewReader { proxy in
            List(selection: $selection) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    Section {
                        ForEach(group.pages, id: \.entry.id) { item in
                            PageRow(number: item.number, entry: item.entry, state: session.pageStates[item.entry.id])
                                .tag(item.entry.id)
                        }
                    } header: {
                        Text(group.source?.name ?? "Missing scan")
                            .contextMenu {
                                Button("Move Up") { onMoveGroup(index, -1) }
                                    .disabled(index == 0)
                                Button("Move Down") { onMoveGroup(index, 1) }
                                    .disabled(index == groups.count - 1)
                            }
                    }
                }
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                if !ids.isEmpty {
                    Picker("Straightening", selection: Binding(
                        get: { commonMode(ids) },
                        set: { if let mode = $0 { onSetMode(ids, mode) } }
                    )) {
                        ForEach(StraightenMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(Optional(mode))
                        }
                    }
                    Divider()
                    Button("Remove from Packet", role: .destructive) { onRemove(ids) }
                }
            }
            .onDeleteCommand { onRemove(selection) }
            .overlay {
                if project.pages.isEmpty {
                    Text("No pages").foregroundStyle(.secondary)
                }
            }
            // Keep the selected page in view, e.g. after Go to Page.
            .onChange(of: selection) {
                if selection.count == 1, let id = selection.first { proxy.scrollTo(id) }
            }
        }
    }

    private func commonMode(_ ids: Set<UUID>) -> StraightenMode? {
        let modes = Set(project.pages.filter { ids.contains($0.id) }.map(\.mode))
        return modes.count == 1 ? modes.first : nil
    }
}

private struct PageRow: View {
    let number: Int
    let entry: PacketPageEntry
    let state: PageState?

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let thumbnail = state?.thumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(width: 40, height: 52)
            .border(.separator)

            VStack(alignment: .leading, spacing: 2) {
                Text("Page \(number)")
                Text("Scan page \(entry.page)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            StatusBadge(status: state?.status ?? .waiting, mode: entry.mode)
        }
        .padding(.vertical, 2)
    }
}

struct StatusBadge: View {
    let status: PageState.Status
    let mode: StraightenMode

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .help(Text(status.title))
            .accessibilityLabel(Text(status.title))
    }

    private var symbol: String {
        switch status {
        case .waiting: return "clock"
        case .missingSource: return "exclamationmark.triangle.fill"
        case .done(let s):
            switch s {
            case .straightened: return "checkmark.circle.fill"
            case .rotatedOnly: return "rotate.right.fill"
            case .unchanged: return "equal.circle"
            case .skipped: return "minus.circle"
            case .unsupported: return "questionmark.circle"
            case .failed: return "xmark.octagon.fill"
            }
        }
    }

    private var color: Color {
        switch status {
        case .waiting: return .secondary
        case .missingSource: return .yellow
        case .done(let s):
            switch s {
            case .straightened: return .green
            case .rotatedOnly: return .orange
            case .failed: return .red
            case .unchanged, .skipped, .unsupported: return .secondary
            }
        }
    }
}

extension PageState.Status {
    var title: String {
        switch self {
        case .waiting: return "Waiting to be analysed"
        case .missingSource: return "Scan not found"
        case .done(let s):
            switch s {
            case .straightened: return "Straightened"
            case .rotatedOnly: return "Rotated only"
            case .unchanged: return "Unchanged (no staves found)"
            case .skipped: return "Straightening off"
            case .unsupported: return "Not a scanned page; copied as is"
            case .failed: return "Failed; copied as is"
            }
        }
    }
}

extension StraightenMode {
    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .rotateOnly: return "Rotate Only"
        case .off: return "Off"
        }
    }
}
