import ScorePrepPlatform
import SwiftUI

/// A run of consecutive packet pages from the same scan, shown under one header in the sidebar.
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

/// One row of the sidebar: a scan's header or a page.
///
/// The list is flat, with headers as rows, rather than one `Section` per scan: with sections,
/// `onMove` left the rows in their old order, and rebuilding a section to fix that made the
/// list jump or go blank. One flat `ForEach` with one `onMove` reorders reliably.
///
/// Every row is `rowHeight` tall, headers included. After a change the list re-estimates the
/// rows it isn't showing at its minimum row height; if that differs from their real height, the
/// list jumps (dozens of rows after moving one page).
private enum SidebarItem: Identifiable {
    case header(group: PageGroup, index: Int, count: Int)
    case page(number: Int, entry: PacketPageEntry)

    /// The height of every sidebar row (a page row's thumbnail plus padding).
    static let rowHeight: CGFloat = 64

    enum ID: Hashable {
        case header(UUID)
        case page(UUID)
    }

    var id: ID {
        switch self {
        case .header(let group, _, _): .header(group.id)
        case .page(_, let entry): .page(entry.id)
        }
    }

    var pageID: UUID? {
        if case .page(_, let entry) = self { entry.id } else { nil }
    }

    static func items(of project: ProjectFile) -> [SidebarItem] {
        let groups = PageGroup.groups(of: project)
        var items: [SidebarItem] = []
        for (index, group) in groups.enumerated() {
            items.append(.header(group: group, index: index, count: groups.count))
            items += group.pages.map { .page(number: $0.number, entry: $0.entry) }
        }
        return items
    }
}

/// The packet's pages in order, grouped by scan, with thumbnails and status badges. Pages can be
/// dragged to reorder them, also into another scan's run.
struct PageListView: View {
    let project: ProjectFile
    let session: PacketSession
    @Binding var selection: Set<UUID>
    var onRemove: (Set<UUID>) -> Void
    var onSetMode: (Set<UUID>, StraightenMode) -> Void
    var onSetRemoveEdges: (Set<UUID>, Bool) -> Void
    var onMoveGroup: (_ groupIndex: Int, _ offset: Int) -> Void
    /// Moves pages by dragging: the pages, and the page they go before (nil: the end).
    var onMovePages: (_ ids: [UUID], _ before: UUID?) -> Void

    var body: some View {
        let items = SidebarItem.items(of: project)
        ScrollViewReader { proxy in
            List(selection: $selection) {
                ForEach(items) { item in
                    switch item {
                    case .header(let group, let index, let count):
                        ScanHeader(name: group.source?.name ?? "Missing scan", pageCount: group.pages.count)
                            .moveDisabled(true)
                            .selectionDisabled()
                            .contextMenu {
                                Button("Move Up") { onMoveGroup(index, -1) }
                                    .disabled(index == 0)
                                Button("Move Down") { onMoveGroup(index, 1) }
                                    .disabled(index == count - 1)
                            }
                    case .page(let number, let entry):
                        PageRow(number: number, entry: entry, state: session.pageStates[entry.id])
                            .tag(entry.id)
                    }
                }
                // Drag pages to reorder them, e.g. when two pages were scanned in the wrong order.
                .onMove { offsets, destination in
                    let moving = offsets.compactMap { items[$0].pageID }
                    // The first page at or after the drop point that isn't moving; nil: the end.
                    let before = items[destination...].lazy.compactMap(\.pageID).first { !moving.contains($0) }
                    onMovePages(moving, before)
                }
            }
            .environment(\.defaultMinListRowHeight, SidebarItem.rowHeight)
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
                    Toggle("Remove Edge Marks", isOn: Binding(
                        get: { project.pages.filter { ids.contains($0.id) }.allSatisfy(\.removeEdges) },
                        set: { onSetRemoveEdges(ids, $0) }
                    ))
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
                if selection.count == 1, let id = selection.first { proxy.scrollTo(SidebarItem.ID.page(id)) }
            }
        }
    }

    private func commonMode(_ ids: Set<UUID>) -> StraightenMode? {
        let modes = Set(project.pages.filter { ids.contains($0.id) }.map(\.mode))
        return modes.count == 1 ? modes.first : nil
    }
}

/// A scan's name above its run of pages. As tall as a page row (see `SidebarItem.rowHeight`).
private struct ScanHeader: View {
    let name: String
    let pageCount: Int

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.on.doc")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(pageCount == 1 ? "1 page" : "\(pageCount) pages")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .help(name)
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
        case .waiting: return "Waiting to be analyzed"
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
