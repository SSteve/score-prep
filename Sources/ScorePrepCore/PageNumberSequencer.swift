import Foundation

/// A number read in a page's margin: a possible page number.
public struct PageNumberCandidate: Sendable, Codable, Equatable {
    public var value: Int
    /// A letter written after the number ("A" in "9A"), upper case; "" if none.
    public var suffix: String
    /// Centre of the mark as a fraction of the page's width and height (origin at the top left).
    public var x: Double
    public var y: Double
    public var confidence: Double

    public init(value: Int, suffix: String = "", x: Double, y: Double, confidence: Double = 1) {
        self.value = value; self.suffix = suffix; self.x = x; self.y = y; self.confidence = confidence
    }

    /// Where on the page the mark is, e.g. "top right", for reports.
    public var position: String {
        let v = y < 0.5 ? "top" : "bottom"
        let h = x < 0.3 ? "left" : (x > 0.7 ? "right" : "centre")
        return "\(v) \(h)"
    }

    public var label: String { "\(value)\(suffix)" }
}

/// One page as the sequencer sees it.
public struct PageNumberInput: Sendable, Codable, Equatable {
    public var page: Int
    /// Number of staves found; 0 for text-only pages.
    public var staffCount: Int
    public var candidates: [PageNumberCandidate]

    public init(page: Int, staffCount: Int, candidates: [PageNumberCandidate]) {
        self.page = page; self.staffCount = staffCount; self.candidates = candidates
    }
}

/// What the sequencer decided for one page.
public struct PageNumberAssignment: Sendable, Codable, Equatable {
    public enum Status: String, Sendable, Codable {
        /// The printed number was found and is kept.
        case found
        /// No readable number; worked out from the song's other pages.
        case inferred
        /// The page gets a new number (an inserted repeat, or a page after one).
        case renumbered
        /// No readable number after a song's last numbered page: guessed to continue that song.
        /// Weaker than `inferred`; worth checking.
        case guessed
        /// A song's title page: needs no number.
        case titlePage
        /// No staves (text page); left alone.
        case noMusic
        /// Not part of any song found; needs a person to decide.
        case unknown
    }

    public var page: Int
    /// Index of the song (0-based) the page belongs to, if any.
    public var song: Int?
    /// The number printed on the page, if one was found.
    public var printed: PageNumberCandidate?
    /// The number the page should carry; nil for title pages and pages not in a song.
    public var number: Int?
    public var status: Status
}

/// A run of pages numbered as one piece.
public struct SongRange: Sendable, Codable, Equatable {
    public var index: Int
    /// First and last page of the song, including its title page.
    public var firstPage: Int
    public var lastPage: Int
    public var titlePage: Int?
}

public struct PageNumberPlan: Sendable, Codable, Equatable {
    public var pages: [PageNumberAssignment]
    public var songs: [SongRange]
}

/// Picks each page's printed number from its candidates and groups pages into songs.
///
/// Page numbers go up by one from page to page within a song; bar numbers and other stray
/// numbers don't. Dynamic programming chooses at most one candidate per page so that the
/// chosen numbers form such runs, allowing a gap of up to two pages whose numbers couldn't
/// be read, and inserted repeat pages (a lettered number such as "9A", or a number at or
/// below the previous one right after a lettered page). A candidate that links to nothing is
/// dropped.
public enum PageNumberSequencer {
    public struct Parameters: Sendable {
        /// Most pages whose numbers can be missing between two linked pages.
        public var maxGap = 2
        /// Score of linking to the next page number (k pages on): `link − gapPenalty·(k−1)`.
        public var link = 3.0
        public var gapPenalty = 1.2
        /// Score of linking an inserted repeat page.
        public var repeatLink = 2.0
        /// Subtracted from every chosen candidate, so a candidate needs links to be kept.
        public var unlinkedPenalty = 2.5
        /// Taken off a link between a number at the top and one at the bottom.
        public var bandChangePenalty = 1.0
        /// Most pages before a song's first number that it can claim (its title page and
        /// unnumbered first pages). A longer stretch of unnumbered pages is left for a person.
        public var maxClaimedPages = 2
        /// Taken off a 2 or 3 in the outer top corner with no link (a short song's only number).
        public var standalonePenalty = 1.5
        /// Most unnumbered music pages after a song's last number that are guessed to continue it.
        public var maxTrailingPages = 3
        /// Taken off a link over unreadable pages that must include an inserted repeat.
        public var unreadRepeatPenalty = 0.8
        /// How far back an inserted repeat may go.
        public var maxRepeatBack = 12
        public init() {}
    }

    /// How much a candidate looks like a page number, from where it is on the page.
    static func positionScore(_ c: PageNumberCandidate) -> Double {
        let odd = c.value % 2 == 1
        let outer = odd ? c.x > 0.7 : c.x < 0.3
        let inner = odd ? c.x < 0.3 : c.x > 0.7
        let centre = !outer && !inner
        var s: Double
        if c.y < 0.14 {
            s = outer ? 2 : (inner ? 0.6 : -0.5)
        } else if c.y > 0.88 {
            s = outer ? 1.6 : (centre ? 1.2 : 0.4)
        } else {
            s = -0.5
        }
        if c.confidence < 0.5 { s -= 0.5 }
        return s
    }

    static func sameCorner(_ a: PageNumberCandidate, _ b: PageNumberCandidate) -> Bool {
        (a.y < 0.5) == (b.y < 0.5) && abs(a.x - b.x) < 0.2
    }

    /// Score of page `j`'s candidate `a` linking to page `i`'s candidate `b`, `i − j` pages later.
    static func linkScore(_ a: PageNumberCandidate, _ b: PageNumberCandidate, pages k: Int,
                          _ p: Parameters) -> Double? {
        // A song's numbers stay in one band (top or bottom); switching costs.
        let sameBand = (a.y < 0.5) == (b.y < 0.5)
        if b.suffix.isEmpty, b.value == a.value + k {
            return p.link - p.gapPenalty * Double(k - 1) - (sameBand ? 0 : p.bandChangePenalty)
        }
        // Over unreadable pages, numbers that rise by less than the number of pages: some of the
        // pages between are inserted repeats whose numbers couldn't be read ("11", ?, "12").
        // Only between numbers in the same band, and (checked by the caller) only when `a` is
        // itself linked to the page before: one stray number would otherwise renumber a song.
        if k > 1, b.suffix.isEmpty, b.value > a.value, b.value < a.value + k, sameBand {
            return p.link - p.gapPenalty * Double(k - 1) - p.unreadRepeatPenalty
        }
        guard k == 1, sameBand else { return nil }
        // An inserted repeat: a lettered number at or below the one before, or one more than
        // a lettered one ("16A" after "17", "17A" after "16A").
        if !b.suffix.isEmpty, b.value <= a.value + 1, b.value >= a.value - p.maxRepeatBack { return p.repeatLink }
        // The same number twice running: an inserted copy whose letter couldn't be read.
        // Only in the same corner (the caller also requires `a` to be linked to the page before).
        if b.value == a.value, a.suffix.isEmpty, sameCorner(a, b) { return p.repeatLink }
        // The page after a run of repeats continues from where the song had got to ("18" after "15B").
        if !a.suffix.isEmpty, b.suffix.isEmpty, b.value > a.value, b.value <= a.value + 4 { return p.repeatLink }
        return nil
    }

    public static func plan(_ pages: [PageNumberInput], parameters p: Parameters = Parameters()) -> PageNumberPlan {
        let n = pages.count
        // best[i][c]: best total score of pages 0...i with page i choosing candidate c.
        // upTo[i]: best total score of pages 0...i whatever page i chooses (or nothing).
        var best = pages.map { [Double](repeating: -.infinity, count: $0.candidates.count) }
        var from = pages.map { [(Int, Int)?](repeating: nil, count: $0.candidates.count) }
        var upTo = [Double](repeating: 0, count: n)
        var upToFrom = [(Int, Int)?](repeating: nil, count: n)   // which (page, candidate) achieves upTo[i]
        for i in 0..<n {
            let fresh = i > 0 ? upTo[i - 1] : 0
            for (ci, c) in pages[i].candidates.enumerated() {
                // A short song (title page plus one or two pages) has just one number to read:
                // a 2 or 3 alone in the outer top corner can stand by itself.
                let standalone = c.value <= 3 && c.suffix.isEmpty && c.confidence >= 0.9 && positionScore(c) >= 2
                let base = positionScore(c) - (standalone ? p.standalonePenalty : p.unlinkedPenalty)
                var score = fresh + base
                var link: (Int, Int)? = nil
                for k in 1...(p.maxGap + 1) where i - k >= 0 {
                    let j = i - k
                    for (cj, a) in pages[j].candidates.enumerated() where best[j][cj] > -.infinity {
                        guard let l = linkScore(a, c, pages: k, p) else { continue }
                        // Links that imply an unread repeat need `a` to be part of a run already.
                        let impliesRepeat = c.suffix.isEmpty && a.suffix.isEmpty && c.value < a.value + k
                        if impliesRepeat, from[j][cj] == nil { continue }
                        // Linking from j skips pages j+1..<i, which then choose nothing.
                        let s = best[j][cj] + l + positionScore(c)
                        if s > score { score = s; link = (j, cj) }
                    }
                }
                best[i][ci] = score
                from[i][ci] = link
            }
            upTo[i] = fresh
            upToFrom[i] = i > 0 ? upToFrom[i - 1] : nil
            for (ci, s) in best[i].enumerated() where s > upTo[i] {
                upTo[i] = s
                upToFrom[i] = (i, ci)
            }
        }

        // Trace back: chains of linked choices.
        var chosen = [Int?](repeating: nil, count: n)
        var linkedToPrevious = [Bool](repeating: false, count: n)
        var cursor = n > 0 ? upToFrom[n - 1] : nil
        while let (i, ci) = cursor {
            chosen[i] = ci
            if let (j, cj) = from[i][ci] {
                linkedToPrevious[i] = true
                cursor = (j, cj)
            } else {
                cursor = i > 0 ? upToFrom[i - 1] : nil
            }
        }

        // Songs: maximal chains of linked pages, merged across longer unreadable gaps when the
        // numbers still continue.
        var chains: [[Int]] = []
        for i in 0..<n where chosen[i] != nil {
            if linkedToPrevious[i], var last = chains.popLast() { last.append(i); chains.append(last) }
            else { chains.append([i]) }
        }
        // A link implying an unread repeat ("7", ?, "8") counts only if the numbering carries on
        // after it; at the end of a run the "8" is more likely a stray number (a bar number).
        chains = chains.flatMap { chain -> [[Int]] in
            guard chain.count >= 2 else { return [chain] }
            let i = chain[chain.count - 1], j = chain[chain.count - 2]
            let a = pages[j].candidates[chosen[j]!], b = pages[i].candidates[chosen[i]!]
            guard i - j > 1, b.suffix.isEmpty, b.value - a.value < i - j else { return [chain] }
            chosen[i] = nil
            return [Array(chain.dropLast())]
        }
        var merged: [[Int]] = []
        for chain in chains {
            if let prev = merged.last, let a = prev.last, let b = chain.first {
                let va = pages[a].candidates[chosen[a]!], vb = pages[b].candidates[chosen[b]!]
                if vb.suffix.isEmpty, vb.value == va.value + (b - a),
                   (a + 1..<b).allSatisfy({ pages[$0].staffCount > 0 }) {
                    merged[merged.count - 1].append(contentsOf: chain)
                    continue
                }
            }
            merged.append(chain)
        }

        var result = pages.map {
            PageNumberAssignment(page: $0.page, song: nil, printed: nil, number: nil,
                                 status: $0.staffCount == 0 ? .noMusic : .unknown)
        }
        for i in 0..<n {
            if let ci = chosen[i] { result[i].printed = pages[i].candidates[ci] }
        }
        var songs: [SongRange] = []
        var previousEnd = -1
        for (s, chain) in merged.enumerated() {
            let first = chain.first!, last = chain.last!
            var song = SongRange(index: s, firstPage: pages[first].page, lastPage: pages[last].page, titlePage: nil)
            // Unclaimed music pages just before the run belong to the song if its numbering leaves
            // room for them: a run starting at 5 can have up to 4 pages before it. The earliest of
            // them is the title page; the others are numbered counting back from the run.
            let firstValue = result[first].printed?.value ?? 1
            var claimed = 0
            while claimed < firstValue - 1, first - claimed - 1 > previousEnd,
                  result[first - claimed - 1].status == .unknown {
                claimed += 1
            }
            // More than a title page and one unnumbered page is left for a person to sort out,
            // unless the pages fit exactly: all the unclaimed pages before a run starting at n,
            // n − 1 of them, are its pages 1 to n − 1.
            let exactFit = claimed == firstValue - 1
                && (first - claimed - 1 == previousEnd || result[first - claimed - 1].status != .unknown)
            if claimed > p.maxClaimedPages && !exactFit { claimed = 0 }
            if claimed > 0 {
                let title = first - claimed
                result[title].status = .titlePage
                result[title].song = s
                song.titlePage = pages[title].page
                song.firstPage = pages[title].page
                for i in title + 1..<first {
                    result[i].song = s
                    result[i].status = .inferred
                    result[i].number = firstValue - (first - i)
                }
            }
            // Numbers through the run: printed, or inferred in gaps; renumbered from the first
            // inserted repeat on.
            // Gaps whose numbers rise by less than their length hold an unread repeat.
            var repeatGap = Set<Int>()
            var previousPrinted: Int? = nil
            for i in first...last {
                guard let c = result[i].printed else { continue }
                if let j = previousPrinted, i - j > 1, let a = result[j].printed, c.suffix.isEmpty,
                   c.value - a.value < i - j {
                    repeatGap.formUnion(j + 1..<i)
                }
                previousPrinted = i
            }
            var current: Int? = nil
            var renumbering = false
            var highest = Int.min
            for i in first...last {
                result[i].song = s
                let printed = result[i].printed
                if repeatGap.contains(i) { renumbering = true }
                if let c = printed {
                    // A repeat needs an original earlier in the song.
                    let isRepeat = highest != .min && (!c.suffix.isEmpty || c.value <= highest)
                    if isRepeat { renumbering = true }
                    if renumbering, let cur = current {
                        current = cur + 1
                        result[i].status = .renumbered
                    } else {
                        current = c.value
                        result[i].status = .found
                    }
                    highest = max(highest, c.value)
                } else {
                    current = (current ?? 0) + 1
                    result[i].status = renumbering ? .renumbered : .inferred
                }
                result[i].number = current
                if result[i].status == .renumbered, let c = printed, c.value == current, c.suffix.isEmpty {
                    result[i].status = .found
                }
            }
            songs.append(song)
            previousEnd = last
        }
        // Unclaimed music pages right after a song (up to the next song, a text page or the end)
        // are guessed to be its last pages, if there are only a few.
        for s in songs.indices {
            guard let end = pages.firstIndex(where: { $0.page == songs[s].lastPage }) else { continue }
            var k = end + 1
            while k < n, result[k].status == .unknown { k += 1 }
            let trailing = k - end - 1
            guard trailing > 0, trailing <= p.maxTrailingPages, let last = result[end].number else { continue }
            for (offset, i) in (end + 1..<k).enumerated() {
                result[i].song = s
                result[i].status = .guessed
                result[i].number = last + offset + 1
            }
            songs[s].lastPage = pages[k - 1].page
        }
        return PageNumberPlan(pages: result, songs: songs)
    }
}
