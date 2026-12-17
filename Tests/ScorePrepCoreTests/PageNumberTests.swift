import Foundation
import Testing
@testable import ScorePrepCore

/// Finding candidate page-number marks, and choosing page numbers and songs from them.
@Suite struct PageNumberTests {
    @Test func crowdedNumberBesideHandwritingIsOffered() {
        // A page without staves (a digit is ~13–45 px tall): two printed digits in the top-right
        // corner, then a taller hand-written word 8 px to their right, so they aren't isolated.
        let w = 1000, h = 1400
        var ink = BitMask(width: w, height: h)
        func fill(_ x0: Int, _ y0: Int, _ bw: Int, _ bh: Int) {
            for y in y0..<y0 + bh { for x in x0..<x0 + bw { ink[x, y] = true } }
        }
        fill(800, 40, 12, 24); fill(816, 40, 12, 24)        // the digits, 4 px apart
        for i in 0..<4 { fill(836 + 22 * i, 30, 14, 40) }  // the word's letters
        let analysis = PageAnalysis(width: w, height: h, metrics: nil, sweepAngle: 0, staves: [], fits: [])
        let digits = MarginMark(x: 800, y: 40, width: 28, height: 24, band: .top, componentCount: 2)
        #expect(!MarginMarks.find(ink: ink, analysis: analysis).contains(digits))
        #expect(MarginMarks.findCrowded(ink: ink, analysis: analysis).contains(digits))
    }

    @Test func numberAtTheTopEdgeIsOfferedOnlyAsCrowded() {
        // Two digits touching the top edge: `find` leaves them out (they may be cut off), and
        // `findCrowded` offers them so B2 can tell a whole number from a cut one.
        let w = 1000, h = 1400
        var ink = BitMask(width: w, height: h)
        for x0 in [800, 816] { for y in 0..<24 { for x in x0..<x0 + 12 { ink[x, y] = true } } }
        let analysis = PageAnalysis(width: w, height: h, metrics: nil, sweepAngle: 0, staves: [], fits: [])
        let digits = MarginMark(x: 800, y: 0, width: 28, height: 24, band: .top, componentCount: 2)
        #expect(MarginMarks.find(ink: ink, analysis: analysis).isEmpty)
        #expect(MarginMarks.findCrowded(ink: ink, analysis: analysis).contains(digits))
    }

    // MARK: - Sequencer

    /// A page whose candidate is in the outer top corner for its number.
    static func page(_ n: Int, _ values: [Int] = [], suffix: String = "", staves: Int = 5) -> PageNumberInput {
        PageNumberInput(page: n, staffCount: staves, candidates: values.map {
            PageNumberCandidate(value: $0, suffix: suffix, x: $0 % 2 == 1 ? 0.9 : 0.1, y: 0.03)
        })
    }

    static func numbers(_ plan: PageNumberPlan) -> [Int?] { plan.pages.map(\.number) }
    static func statuses(_ plan: PageNumberPlan) -> [PageNumberAssignment.Status] { plan.pages.map(\.status) }

    @Test func runOfNumbersIsOneSong() {
        let plan = PageNumberSequencer.plan((1...5).map { Self.page($0, [$0 + 1]) })
        #expect(plan.songs.count == 1)
        #expect(Self.numbers(plan) == [2, 3, 4, 5, 6])
        #expect(Self.statuses(plan).allSatisfy { $0 == .found })
    }

    @Test func missingNumbersAreInferred() {
        // Pages 2 and 4 of a song have no readable number; one gap of two pages as well.
        let pages = [Self.page(1, [2]), Self.page(2), Self.page(3, [4]), Self.page(4), Self.page(5),
                     Self.page(6, [7]), Self.page(7, [8])]
        let plan = PageNumberSequencer.plan(pages)
        #expect(Self.numbers(plan) == [2, 3, 4, 5, 6, 7, 8])
        #expect(plan.pages[1].status == .inferred && plan.pages[4].status == .inferred)
    }

    @Test func barNumbersAreIgnored() {
        // Each page also has a bar number (jumping by 9) in the top left.
        let pages = (1...6).map { n -> PageNumberInput in
            var p = Self.page(n, [n + 1])
            p.candidates.append(PageNumberCandidate(value: 9 * n + 1, x: 0.12, y: 0.08))
            return p
        }
        let plan = PageNumberSequencer.plan(pages)
        #expect(Self.numbers(plan) == [2, 3, 4, 5, 6, 7])
    }

    @Test func titlePagesStartSongs() {
        // Song 1: title page then 2–4. Song 2: title page then 2–3. Then a text page.
        let pages = [Self.page(1), Self.page(2, [2]), Self.page(3, [3]), Self.page(4, [4]),
                     Self.page(5), Self.page(6, [2]), Self.page(7, [3]), Self.page(8, staves: 0)]
        let plan = PageNumberSequencer.plan(pages)
        #expect(plan.songs.count == 2)
        #expect(plan.songs.map(\.titlePage) == [1, 5])
        #expect(Self.statuses(plan) == [.titlePage, .found, .found, .found, .titlePage, .found, .found, .noMusic])
    }

    @Test func songMayClaimAnUnnumberedFirstPage() {
        // The Te Deum (sp25-1): title page, an unnumbered p. 4, then 5, 6, ...
        let pages = [Self.page(1, [15]), Self.page(2, [16]), Self.page(3), Self.page(4),
                     Self.page(5, [5]), Self.page(6, [6]), Self.page(7, [7])]
        let plan = PageNumberSequencer.plan(pages)
        #expect(plan.pages[2].status == .titlePage)
        #expect(plan.pages[3].status == .inferred && plan.pages[3].number == 4)
    }

    @Test func shortSongWithOneNumber() {
        // fa23-2: two 2-page songs, each a title page and a page numbered 2.
        let pages = [Self.page(1), Self.page(2, [2]), Self.page(3), Self.page(4, [2])]
        let plan = PageNumberSequencer.plan(pages)
        #expect(Self.statuses(plan) == [.titlePage, .found, .titlePage, .found])
        #expect(plan.songs.count == 2)
    }

    @Test func insertedRepeatsAreRenumbered() {
        // Steve's example (fa25 pp. 115–134): 9, 9A, 10, 11, 11A, 12, ..., 15B, 18, ... 22.
        let printed: [(Int, String)] = [
            (8, ""), (9, ""), (9, "A"), (10, ""), (11, ""), (11, "A"), (12, ""), (13, ""), (14, ""), (15, ""),
            (15, "A"), (16, ""), (17, ""), (16, "A"), (17, "A"), (15, "B"), (18, ""), (19, ""), (20, ""),
            (21, ""), (22, ""),
        ]
        let pages = printed.enumerated().map { i, p in Self.page(i + 1, [p.0], suffix: p.1) }
        let plan = PageNumberSequencer.plan(pages)
        #expect(plan.songs.count == 1)
        #expect(Self.numbers(plan) == (8...28).map { $0 })
        #expect(plan.pages[1].status == .found)
        #expect(plan.pages[2].status == .renumbered)
    }

    @Test func unreadRepeatStillRenumbers() {
        // "11A" unreadable: 10, 11, ?, 12, 13 — the unread page is an inserted repeat.
        let pages = [Self.page(1, [10]), Self.page(2, [11]), Self.page(3), Self.page(4, [12]), Self.page(5, [13])]
        let plan = PageNumberSequencer.plan(pages)
        #expect(plan.songs.count == 1)
        #expect(Self.numbers(plan) == [10, 11, 12, 13, 14])
        #expect(plan.pages[2].status == .renumbered)
    }

    @Test func strayNumberDoesNotStartRenumbering() {
        // A stray "4" at the bottom of a song's first page, then 5 (top) two pages on: not a repeat.
        var first = Self.page(1)
        first.candidates = [PageNumberCandidate(value: 4, x: 0.1, y: 0.95)]
        let pages = [first, Self.page(2), Self.page(3, [5]), Self.page(4, [6]), Self.page(5, [7])]
        let plan = PageNumberSequencer.plan(pages)
        #expect(!plan.pages.contains { $0.status == .renumbered })
        #expect(plan.pages[4].number == 7)
    }

    @Test func trailingUnnumberedPagesAreGuessed() {
        let pages = [Self.page(1), Self.page(2, [2]), Self.page(3, [3]), Self.page(4), Self.page(5),
                     Self.page(6, staves: 0)]
        let plan = PageNumberSequencer.plan(pages)
        #expect(plan.pages[3].status == .guessed && plan.pages[3].number == 4)
        #expect(plan.pages[4].status == .guessed && plan.pages[4].number == 5)
        #expect(plan.pages[5].status == .noMusic)
    }

    // MARK: - Margin marks

    /// A synthetic page with a digit-sized mark drawn in the top right margin, and another
    /// mark touching a word-sized blob (not isolated).
    @Test func findsIsolatedMarkInMargin() throws {
        let sp = SyntheticPage()
        var image = sp.render(.init()).grayscale()
        func box(_ x0: Int, _ y0: Int, _ w: Int, _ h: Int) {
            for y in y0..<y0 + h {
                for x in x0..<x0 + w where x == x0 || x == x0 + w - 1 || y == y0 || y == y0 + h - 1
                    || x == x0 + 1 || x == x0 + w - 2 {
                    image.data[y * image.width + x] = 0
                }
            }
        }
        box(980, 12, 12, 20)          // a "0" in the top right corner
        box(100, 12, 12, 20)          // a "0" next to ...
        for y in 14..<30 { for x in 116..<200 { image.data[y * image.width + x] = 0 } }   // ... a block of ink
        let analysis = PageAnalyzer.analyze(image)
        let marks = MarginMarks.find(ink: Binarizer.inkMask(image), analysis: analysis)
        let top = marks.filter { $0.band == .top }
        #expect(top.contains { abs($0.x - 980) <= 1 && abs($0.y - 12) <= 1 && $0.height == 20 })
        #expect(!top.contains { abs($0.x - 100) <= 2 })
    }

    @Test func splitsTallLetterFromDigits() {
        let parts = MarginMarks.splitByHeight([(0, 10, 8, 29), (10, 10, 18, 29), (21, 0, 40, 40)])
        #expect(parts.count == 2)
        #expect(parts[0].x0 == 0 && parts[0].x1 == 18 && parts[0].n == 2)
        #expect(parts[1].x0 == 21)
    }
}
