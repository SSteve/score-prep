import Foundation

/// A person's correction to one page's number, saved with the project. Edits are applied on top
/// of the sequencer's plan, so the automatic part can be redone (better reading, more pages)
/// without losing them.
public struct PageNumberEdit: Sendable, Codable, Equatable, Hashable {
    public enum Number: Sendable, Codable, Equatable, Hashable {
        /// Use the sequencer's number.
        case automatic
        /// The page carries this number. The song's following pages are numbered on from it.
        case number(Int)
        /// The page gets no number (a title page, or a page to leave alone).
        case none
    }

    public var number: Number = .automatic
    /// true: a song starts on this page. false: no song starts here (the page continues the song
    /// before it). nil: as the sequencer decided.
    public var songStart: Bool?
    /// true: the page itself is never changed (nothing added, whited out or moved), though it keeps
    /// its number for the song, e.g. when the number is printed but wasn't found.
    public var leaveAsIs: Bool
    /// Where a person put the page's new number (Feature I); nil: where the layout puts it.
    /// Only used while the page needs a number added, moved or replaced.
    public var placement: PageNumberPlacement?

    public init(number: Number = .automatic, songStart: Bool? = nil, leaveAsIs: Bool = false,
                placement: PageNumberPlacement? = nil) {
        self.number = number
        self.songStart = songStart
        self.leaveAsIs = leaveAsIs
        self.placement = placement
    }

    public var isEmpty: Bool { number == .automatic && songStart == nil && !leaveAsIs && placement == nil }

    private enum CodingKeys: String, CodingKey { case number, songStart, leaveAsIs, placement }

    // Projects saved before `leaveAsIs` or `placement` existed have no such keys.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = try c.decode(Number.self, forKey: .number)
        songStart = try c.decodeIfPresent(Bool.self, forKey: .songStart)
        leaveAsIs = try c.decodeIfPresent(Bool.self, forKey: .leaveAsIs) ?? false
        placement = try c.decodeIfPresent(PageNumberPlacement.self, forKey: .placement)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(number, forKey: .number)
        try c.encodeIfPresent(songStart, forKey: .songStart)
        if leaveAsIs { try c.encode(true, forKey: .leaveAsIs) }
        try c.encodeIfPresent(placement, forKey: .placement)
    }
}

/// Where a person put a page number, in the original page's pixels (before straightening), so it
/// stays with the music whatever the page's straightening. Anchored as in `PageNumberDrawing`.
public struct PageNumberPlacement: Sendable, Codable, Equatable, Hashable {
    /// Which end of the number `outerX` is: its left end for `.left`, its right end for `.right`.
    public var side: PageNumberDrawing.Side
    public var outerX: Double
    public var baselineY: Double

    public init(side: PageNumberDrawing.Side, outerX: Double, baselineY: Double) {
        self.side = side; self.outerX = outerX; self.baselineY = baselineY
    }

    /// Where `drawing` puts its number.
    public init(_ drawing: PageNumberDrawing) {
        self.init(side: drawing.side, outerX: drawing.outerX, baselineY: drawing.baselineY)
    }
}

/// What the page-number step would do to a page. Nothing is done until the changes are approved.
public enum PageNumberChange: String, Sendable, Codable, CaseIterable {
    /// Leave the page as it is.
    case none
    /// Add a number in the outer top corner (none printed, cut off, or only at the bottom).
    case add
    /// White out the printed number and write a new one in the outer top corner.
    case replace
    /// The printed number is right but not in the outer top corner: white it out there and write
    /// it in the outer corner.
    case move
    /// The printed number is right and in place; white out the hand-written letter after it.
    case removeLetter
}

/// One page after review: the sequencer's decision with a person's edits applied.
public struct ReviewedPage: Sendable, Equatable {
    public enum Source: String, Sendable, Codable {
        /// As the sequencer decided.
        case automatic
        /// Set by a person on this page.
        case edited
        /// Numbered on from an edited page earlier in the song.
        case followsEdit
    }

    public var page: Int
    /// Song index (0-based, in page order) after edits; nil if the page is in no song.
    public var song: Int?
    public var printed: PageNumberCandidate?
    /// The number the page should carry; nil if it gets none.
    public var number: Int?
    /// The sequencer's status for the page (found, inferred, …).
    public var status: PageNumberAssignment.Status
    public var source: Source
    /// What will be done to the page: `.none` when it is left as is.
    public var change: PageNumberChange
    /// What the page's number would need if it weren't left as is.
    public var neededChange: PageNumberChange = .none
    /// A person chose to leave the page as it is (`PageNumberEdit.leaveAsIs`).
    public var leftAsIs = false
    /// Where a person put the new number (`PageNumberEdit.placement`).
    public var placement: PageNumberPlacement?

    /// True when nobody, neither the sequencer nor a person, has decided the page's number.
    public var needsAttention: Bool {
        source == .automatic && (status == .unknown || status == .guessed)
    }
}

public enum PageNumberReview {
    /// Applies `edits` (keyed by index into `plan.pages`) to the plan.
    public static func review(_ plan: PageNumberPlan, edits: [Int: PageNumberEdit] = [:]) -> [ReviewedPage] {
        let auto = plan.pages
        let n = auto.count
        var result = auto.map {
            ReviewedPage(page: $0.page, song: nil, printed: $0.printed, number: $0.number,
                         status: $0.status, source: .automatic, change: .none)
        }

        // Songs: where they start, by the sequencer or by a person.
        var song: Int? = nil
        var songCount = 0
        var userStarted = false
        for i in 0..<n {
            let edit = edits[i]
            let autoStart = auto[i].song != nil && (i == 0 || auto[i - 1].song != auto[i].song)
            let hasNumberEdit = edit.map { if case .number = $0.number { true } else { false } } ?? false
            if edit?.songStart == false, songCount > 0 {
                // Continue the last song, taking in any pages between it and this one.
                let last = songCount - 1
                if song != last {
                    var j = i - 1
                    while j >= 0, result[j].song == nil, auto[j].status != .noMusic {
                        result[j].song = last
                        j -= 1
                    }
                }
                song = last
            } else if edit?.songStart == true || autoStart {
                song = songCount
                songCount += 1
                userStarted = edit?.songStart == true
            } else if auto[i].song == nil {
                // Pages the sequencer left out of songs end a song, unless a person started it
                // (it runs to the next song) or gave the page a number.
                if auto[i].status == .noMusic || !(userStarted || hasNumberEdit) {
                    song = nil
                } else if song == nil {
                    song = songCount
                    songCount += 1
                    userStarted = true
                }
            } else if song == nil {
                song = songCount
                songCount += 1
                userStarted = false
            }
            result[i].song = song
        }

        // Numbers: edits, and the pages that follow an edited number in its song.
        var counter: Int? = nil
        var counterSong: Int? = nil
        for i in 0..<n {
            if result[i].song != counterSong { counter = nil }
            switch edits[i]?.number ?? .automatic {
            case .number(let v):
                result[i].number = v
                result[i].source = .edited
                counter = v
                counterSong = result[i].song
            case .none:
                result[i].number = nil
                result[i].source = .edited
            case .automatic:
                if let c = counter, result[i].song != nil, ![.titlePage, .noMusic].contains(auto[i].status) {
                    counter = c + 1
                    result[i].number = c + 1
                    result[i].source = .followsEdit
                }
            }
        }
        for i in 0..<n {
            if result[i].song == nil, result[i].source == .automatic { result[i].number = nil }
            result[i].neededChange = change(printed: result[i].printed, number: result[i].number)
            result[i].leftAsIs = edits[i]?.leaveAsIs ?? false
            result[i].change = result[i].leftAsIs ? .none : result[i].neededChange
            result[i].placement = edits[i]?.placement
        }
        return result
    }

    /// What has to be done to a page with `printed` on it so it carries `number` in the outer top
    /// corner (right for odd numbers, left for even). Numbers at the bottom are left as they are.
    public static func change(printed: PageNumberCandidate?, number: Int?) -> PageNumberChange {
        guard let number else { return .none }
        guard let p = printed, p.y < 0.5 else { return .add }
        if p.value != number { return .replace }
        if !isOuterCorner(p, for: number) { return .move }
        return p.suffix.isEmpty ? .none : .removeLetter
    }

    /// Whether `c` is in the outer top corner for page number `number`.
    public static func isOuterCorner(_ c: PageNumberCandidate, for number: Int) -> Bool {
        c.y < 0.5 && (number % 2 == 1 ? c.x > 0.7 : c.x < 0.3)
    }
}
