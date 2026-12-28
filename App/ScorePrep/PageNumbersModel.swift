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
    /// What would be drawn and whited out, or why the proposed change can't be made.
    var layout = PageNumberLayoutResult()
    /// Why the page's numbers couldn't be read, if they couldn't. Nothing is then done to the page.
    var readError: String?

    /// What will be done to the page: the review's change, unless it can't be made or the page's
    /// number turns out to be printed (unread) where it would be added.
    var change: PageNumberChange {
        !hasProblem && layout.printedUnread == nil ? reviewed.change : .none
    }

    /// The new number goes where a person put it (Feature I).
    var isPlacedByHand: Bool { layout.drawing?.manual == true }

    /// The program draws a number on the page by itself, which can be dragged elsewhere.
    var canMoveNumber: Bool { change != .none && change != .removeLetter && layout.drawing?.manual == false }

    /// The page's numbers couldn't be read, or its change can't be made.
    var hasProblem: Bool { readError != nil || layout.problem != nil }

    /// What is wrong with the page, in a few words, if anything.
    @MainActor var problemTitle: String? {
        readError != nil ? "Couldn't read page numbers" : layout.problem?.title
    }
    /// How the number was decided: "Printed, not read" when the number was worked out and a
    /// number-sized mark sits where it would be added.
    @MainActor var statusTitle: String {
        layout.printedUnread != nil && reviewed.source == .automatic ? "Printed, not read" : reviewed.statusTitle
    }

    /// Needs a person: nobody decided its number, or its change can't be made.
    var needsAttention: Bool { reviewed.needsAttention || hasProblem }

    /// What will be done to the page, e.g. "Add number" or "Left as is (would add number)".
    @MainActor var changeDescription: String {
        if let readError { return "Couldn't read page numbers: \(readError)" }
        if layout.printedUnread != nil, !reviewed.leftAsIs { return "No change (number printed, not read)" }
        if isPlacedByHand {
            return switch reviewed.change {
            case .move: "Move number where you put it"
            case .replace: "Replace number, new one where you put it"
            default: "Add number where you put it"
            }
        }
        guard let problem = layout.problem else { return reviewed.changeDescription }
        return "\(problem.title): \(reviewed.change.title.lowercased()) not done"
    }

    /// The icon for what will be done to the page: outlined until the change is approved, then solid.
    @MainActor func changeSystemImage(isApproved: Bool) -> String {
        if reviewed.leftAsIs { return "hand.raised.fill" }
        return hasProblem ? "exclamationmark.triangle.fill" : change.systemImage(isApproved: isApproved)
    }
}

/// A song in the review: its pages in order.
nonisolated struct SongGroup: Identifiable, Sendable {
    /// The song's index, or nil for a run of pages in no song.
    var song: Int?
    var rows: [PageNumberRow]
    /// Packet pages the whole group spans (also when only some of its rows are shown).
    var first: Int
    var last: Int
    /// The pages the printing version adds before the song (Feature C).
    var added: [PrintLayout.Page] = []
    let id: UUID

    init(song: Int?, rows: [PageNumberRow]) {
        id = rows[0].id
        self.song = song
        self.rows = rows
        first = rows.first!.number
        last = rows.last!.number
    }

    /// The section's title, with the song's own title if it is known.
    func title(_ songTitle: String?) -> String {
        guard let song else {
            return first == last ? "Not in a Song · page \(first)" : "Not in a Song · pages \(first)–\(last)"
        }
        let name = songTitle.map { "Song \(song + 1): \($0)" } ?? "Song \(song + 1)"
        return first == last ? "\(name) · page \(first)" : "\(name) · pages \(first)–\(last)"
    }
}

/// The proposed page numbers for the packet (Feature B): what was found on the pages, with
/// Steve's edits applied, and whether he has approved the result. Recomputed when the project
/// or the pages' analysis changes.
@Observable
final class PageNumbersModel {
    private(set) var rows: [PageNumberRow] = []
    private(set) var groups: [SongGroup] = []
    /// The pages of the printing version (Feature C).
    private(set) var printLayout = PrintLayout()
    /// Titles read from the scans, for songs without one.
    let titles = SongTitlesModel()
    /// The packet index and scan page of each song's first page, by song.
    private var songStarts: [Int: (index: Int, page: SongTitlesModel.Page?)] = [:]
    /// Pages whose numbers haven't been read yet; the proposal waits for them.
    private(set) var pending = 0
    private var rowIndex: [UUID: Int] = [:]
    /// `approvedDrawings` for the approval it was worked out for, until the rows change: the
    /// preview asks for it whenever the window redraws.
    @ObservationIgnored private var approvedCache: (approval: ApprovedPageNumbers, drawings: [UUID: PageNumberDrawing])?

    func row(_ id: UUID) -> PageNumberRow? { rowIndex[id].map { rows[$0] } }

    /// The name of the row's song: its title, or e.g. "Song 3", or "Not in a song".
    func songName(_ row: PageNumberRow) -> String {
        row.reviewed.song.map { title(ofSong: $0)?.text ?? "Song \($0 + 1)" } ?? "Not in a song"
    }

    /// A song's title: as typed or confirmed, otherwise as read from its first page.
    func title(ofSong song: Int) -> (text: String, isSuggestion: Bool)? {
        guard let start = songStarts[song] else { return nil }
        if let typed = rows[start.index...].prefix(while: { $0.reviewed.song == song }).lazy.compactMap(\.entry.songTitle).first {
            return (typed, false)
        }
        return start.page.flatMap(titles.suggestion).map { ($0, true) }
    }

    /// The pages of `song`, first page first.
    func pages(ofSong song: Int) -> [UUID] { rows.filter { $0.reviewed.song == song }.map(\.id) }

    /// The titles for the cover pages, by the packet index of the song's first page.
    var coverTitles: [Int: String] {
        var result: [Int: String] = [:]
        for case .cover(let index) in printLayout.pages {
            if let song = rows[index].reviewed.song { result[index] = title(ofSong: song)?.text }
        }
        return result
    }

    /// What to check before exporting the printing version, if anything.
    func printWarnings() -> [String] {
        var warnings: [String] = []
        for problem in printLayout.problems {
            switch problem {
            case .notInSong(let first, let last):
                let pages = first == last ? "Packet page \(first + 1) has" : "Packet pages \(first + 1)–\(last + 1) have"
                warnings.append("\(pages) music but \(first == last ? "is" : "are") in no song, so in the printing version no page is added before \(first == last ? "it" : "them"). In Review, right-click the first page of the song and choose Start a Song Here.")
            case .noNumbers(let song):
                warnings.append("Song \(song + 1) has no page numbers, so in the printing version it starts on the right.")
            case .wrongSide(let song, let page):
                warnings.append("The page numbers of song \(song + 1) skip or repeat, so in the printing version its odd pages are on the left from packet page \(page + 1) on.")
            }
        }
        let unsure = Set(rows.filter { $0.reviewed.needsAttention }.compactMap(\.reviewed.song)).sorted()
        if !unsure.isEmpty {
            warnings.append("Some page numbers are uncertain, so pages may be added in the wrong places in the printing version: song\(unsure.count == 1 ? "" : "s") \(unsure.map { String($0 + 1) }.joined(separator: ", ")).")
        }
        var untitled: [String] = [], unconfirmed: [String] = []
        for case .cover(let index) in printLayout.pages {
            guard let song = rows[index].reviewed.song else { continue }
            switch title(ofSong: song) {
            case nil: untitled.append(String(song + 1))
            case (let text, true)?: unconfirmed.append("“\(text)”")
            case (_, false)?: break
            }
        }
        if !untitled.isEmpty {
            warnings.append("The cover page\(untitled.count == 1 ? "" : "s") of song\(untitled.count == 1 ? "" : "s") \(untitled.joined(separator: ", ")) will be empty. Type a title in the inspector.")
        }
        if !unconfirmed.isEmpty {
            warnings.append("These cover titles were read from the scans and haven't been confirmed: \(unconfirmed.joined(separator: ", ")).")
        }
        return warnings
    }

    var changeCount: Int { rows.count(where: { $0.change != .none }) }
    var attentionCount: Int { rows.count(where: { $0.needsAttention }) }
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
        let layoutInputs = zip(project.pages, states).map { entry, state -> PageLayoutInput in
            guard let scan = state?.numbers else {
                return PageLayoutInput(geometry: PageGeometry(width: 0, height: 0), marks: [])
            }
            return PDFPageNumbers.layoutInputs([scan], removeEdges: { _ in entry.removeEdges })[0]
        }
        let plan = PageNumberSequencer.plan(inputs)
        var edits: [Int: PageNumberEdit] = [:]
        for (i, entry) in project.pages.enumerated() { edits[i] = entry.numbering }
        let reviewed = PageNumberReview.review(plan, edits: edits)
        let layout = PageNumberLayout.plan(reviewed, inputs: layoutInputs)
        let newRows = project.pages.enumerated().map { i, entry in
            // A page whose numbers couldn't be read has nothing to lay out: say why instead.
            let readError = states[i]?.numbersError
            return PageNumberRow(number: i + 1, entry: entry, reviewed: reviewed[i],
                                 startsSong: reviewed[i].song != nil && (i == 0 || reviewed[i - 1].song != reviewed[i].song),
                                 layout: readError == nil ? layout[i] : PageNumberLayoutResult(), readError: readError)
        }
        guard newRows != rows else { return }
        rows = newRows
        approvedCache = nil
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
        printLayout = PrintLayout.plan(reviewed)
        songStarts = [:]
        for (i, row) in rows.enumerated() where row.startsSong {
            guard let song = row.reviewed.song else { continue }
            let url = session.sourceURLs[row.entry.sourceID]
            songStarts[song] = (i, url.map { SongTitlesModel.Page(url: $0, page: row.entry.page) })
        }
        for i in newGroups.indices { newGroups[i].added = printLayout.added(before: newGroups[i].first - 1) }
        groups = newGroups
        titles.read(songStarts.keys.sorted().compactMap { songStarts[$0]?.page })
    }

    /// The current proposal, in the form saved when it is approved: with exactly what will be
    /// drawn, so the export makes the changes that were seen and approved.
    var proposal: [ApprovedPageNumber] {
        rows.map {
            ApprovedPageNumber(pageID: $0.id, number: $0.reviewed.number, change: $0.change,
                               printed: $0.reviewed.printed?.label, drawing: $0.layout.drawing)
        }
    }

    /// The page-number changes to make on export: pages whose proposal is exactly as approved.
    func approvedDrawings(in project: ProjectFile) -> [UUID: PageNumberDrawing] {
        guard pending == 0, let approved = project.approvedPageNumbers else { return [:] }
        if let cache = approvedCache, cache.approval == approved { return cache.drawings }
        let approvedSet = Set(approved.pages)
        var result: [UUID: PageNumberDrawing] = [:]
        for entry in proposal where approvedSet.contains(entry) {
            if let d = entry.drawing { result[entry.pageID] = d }
        }
        approvedCache = (approved, result)
        return result
    }

    /// Proposed changes that haven't been approved as they are now.
    func unapprovedChangeCount(in project: ProjectFile) -> Int {
        let approvedSet = Set(project.approvedPageNumbers?.pages ?? [])
        return proposal.count(where: { $0.drawing != nil && !approvedSet.contains($0) })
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

    /// Outlined for a proposed change, solid for an approved one.
    func systemImage(isApproved: Bool) -> String {
        let outlined = switch self {
        case .none: "checkmark"
        case .add: "plus.circle"
        case .replace: "arrow.triangle.2.circlepath.circle"
        case .move: "arrow.left.and.right.circle"
        case .removeLetter: "eraser"
        }
        return isApproved && self != .none ? outlined + ".fill" : outlined
    }
}

extension PageNumberLayoutResult.Problem {
    var title: String {
        switch self {
        case .probablyPrinted: "Number probably printed but not read"
        case .blocked: "Something is in the way"
        case .oldNumberNotFound: "Old number not found"
        case .noRoom: "No room above the music"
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

    /// The printed number and where it is, e.g. "25A, top center".
    var printedDescription: String {
        guard let p = printed else { return "None found" }
        return "\(p.label), \(p.position)"
    }
}
