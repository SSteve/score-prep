import Foundation
import Observation
import ScorePrepCore
import ScorePrepPlatform

/// One packet page in the page-number review.
nonisolated struct PageNumberRow: Identifiable, Sendable, Equatable {
    var id: UUID { entry.id }
    /// 1-based position in the packet.
    var number: Int
    var entry: PacketPageEntry
    var reviewed: ReviewedPage
    /// Whether a song starts on this page.
    var startsSong = false
}

/// A song in the review: its pages in order.
nonisolated struct SongGroup: Identifiable, Sendable {
    /// The song's index, or nil for a run of pages in no song.
    var song: Int?
    var rows: [PageNumberRow]
    /// Packet pages the whole group spans (also when only some of its rows are shown).
    var first: Int
    var last: Int
    var id: UUID { rows[0].id }

    init(song: Int?, rows: [PageNumberRow]) {
        self.song = song
        self.rows = rows
        first = rows.first!.number
        last = rows.last!.number
    }

    var title: String {
        guard let song else {
            return first == last ? "Not in a Song · page \(first)" : "Not in a Song · pages \(first)–\(last)"
        }
        return first == last ? "Song \(song + 1) · page \(first)" : "Song \(song + 1) · pages \(first)–\(last)"
    }
}

/// The proposed page numbers for the packet (Feature B): what was found on the pages, with
/// Steve's edits applied, and whether he has approved the result. Recomputed when the project
/// or the pages' analysis changes.
@Observable
final class PageNumbersModel {
    private(set) var rows: [PageNumberRow] = []
    private(set) var groups: [SongGroup] = []
    /// Pages whose numbers haven't been read yet; the proposal waits for them.
    private(set) var pending = 0
    private var rowIndex: [UUID: Int] = [:]

    func row(_ id: UUID) -> PageNumberRow? { rowIndex[id].map { rows[$0] } }

    /// The name of the row's song, e.g. "Song 3" (titles come later), or "Not in a song".
    func songTitle(_ row: PageNumberRow) -> String {
        row.reviewed.song.map { "Song \($0 + 1)" } ?? "Not in a song"
    }

    var changeCount: Int { rows.count(where: { $0.reviewed.change != .none }) }
    var attentionCount: Int { rows.count(where: { $0.reviewed.needsAttention }) }
    var songCount: Int { Set(rows.compactMap(\.reviewed.song)).count }

    func update(project: ProjectFile, session: PacketSession) {
        let states = project.pages.map { session.pageStates[$0.id] }
        pending = states.count(where: { $0?.status == .waiting })
        guard pending == 0 else { return }
        let inputs = project.pages.enumerated().map { i, entry -> PageNumberInput in
            let state = states[i]
            guard var scan = state?.numbers else {
                return PageNumberInput(page: i + 1, staffCount: state?.report?.staffCount ?? 0, candidates: [])
            }
            scan.page = i + 1
            return PDFPageNumbers.inputs([scan])[0]
        }
        let plan = PageNumberSequencer.plan(inputs)
        var edits: [Int: PageNumberEdit] = [:]
        for (i, entry) in project.pages.enumerated() { edits[i] = entry.numbering }
        let reviewed = PageNumberReview.review(plan, edits: edits)
        let newRows = project.pages.enumerated().map { i, entry in
            PageNumberRow(number: i + 1, entry: entry, reviewed: reviewed[i],
                          startsSong: reviewed[i].song != nil && (i == 0 || reviewed[i - 1].song != reviewed[i].song))
        }
        guard newRows != rows else { return }
        rows = newRows
        rowIndex = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
        var newGroups: [SongGroup] = []
        for row in rows {
            if let last = newGroups.last, last.song == row.reviewed.song,
               last.rows.last.map({ $0.number + 1 == row.number }) ?? false {
                newGroups[newGroups.count - 1].rows.append(row)
                newGroups[newGroups.count - 1].last = row.number
            } else {
                newGroups.append(SongGroup(song: row.reviewed.song, rows: [row]))
            }
        }
        groups = newGroups
    }

    /// The current proposal, in the form saved when it is approved.
    var proposal: [ApprovedPageNumber] {
        rows.map {
            ApprovedPageNumber(pageID: $0.id, number: $0.reviewed.number, change: $0.reviewed.change,
                               printed: $0.reviewed.printed?.label)
        }
    }

    enum Approval: Equatable {
        /// Still reading pages, or no pages.
        case notReady
        case notApproved
        case approved(Date)
        /// Approved once, but the proposal has changed since.
        case changedSinceApproval(Date)
    }

    func approval(in project: ProjectFile) -> Approval {
        guard pending == 0, !rows.isEmpty else { return .notReady }
        guard let approved = project.approvedPageNumbers else { return .notApproved }
        return approved.pages == proposal ? .approved(approved.date) : .changedSinceApproval(approved.date)
    }
}

extension PageNumberChange {
    var title: String {
        switch self {
        case .none: "No change"
        case .add: "Add number"
        case .replace: "Replace number"
        case .move: "Move to outer corner"
        case .removeLetter: "Remove letter"
        }
    }

    var systemImage: String {
        switch self {
        case .none: "checkmark"
        case .add: "plus.circle.fill"
        case .replace: "arrow.triangle.2.circlepath.circle.fill"
        case .move: "arrow.left.and.right.circle.fill"
        case .removeLetter: "eraser.fill"
        }
    }
}

extension ReviewedPage {
    /// How the number was decided, in a few words.
    var statusTitle: String {
        switch source {
        case .edited: return number == nil ? "Left unnumbered by you" : "Set by you"
        case .followsEdit: return "Follows your number"
        case .automatic: break
        }
        switch status {
        case .found: return "Found"
        case .inferred: return "Worked out (missing or cut off)"
        case .renumbered: return "Renumbered (inserted repeat)"
        case .guessed: return "Guessed — please check"
        case .titlePage: return "Title page"
        case .noMusic: return "No music"
        case .unknown: return "Unknown — please decide"
        }
    }

    /// What will be done to the page, e.g. "Add number" or "Left as is (would add number)".
    var changeDescription: String {
        guard leftAsIs else { return change.title }
        return neededChange == .none ? "Left as is" : "Left as is (would \(neededChange.title.lowercased()))"
    }

    /// The printed number and where it is, e.g. "25A, top centre".
    var printedDescription: String {
        guard let p = printed else { return "None found" }
        return "\(p.label), \(p.position)"
    }
}
