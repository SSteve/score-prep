import Foundation
import Testing
@testable import ScorePrepCore

/// Where added page numbers go, what is whited out, and when nothing may be drawn (B2).
@Suite struct PageNumberLayoutTests {
    // A 1000 × 1400 page with staves from x 100 to 900, the first staff's top line at y 200.
    static let width = 1000, height = 1400
    static let staff = StaffFit(offsets: [200, 220, 240, 260, 280], slope: 0, curvature: 0, xRef: 500,
                                xMin: 100, xMax: 900, rms: 0.3, pointCount: 100)
    static let geometry = PageGeometry(width: width, height: height, staffUnit: 20, firstStaff: staff,
                                       musicLeft: 100, musicRight: 900)

    /// Ink at `boxes` (pixels), as the scan's ink mask would have it.
    static func grid(_ boxes: [PixelRect]) -> InkGrid {
        var mask = BitMask(width: width, height: height)
        for b in boxes {
            for y in Int(b.y)..<Int(b.maxY) { for x in Int(b.x)..<Int(b.maxX) { mask.bits[y * width + x] = 1 } }
        }
        return InkGrid(ink: mask)
    }

    static func mark(_ r: PixelRect, value: Int?, text: String? = nil, fonts: [String: Double] = [:]) -> LayoutMark {
        LayoutMark(mark: MarginMark(x: Int(r.x), y: Int(r.y), width: Int(r.width), height: Int(r.height),
                                    band: .top, componentCount: 1),
                   value: value, text: text ?? value.map(String.init) ?? "",
                   style: fonts.isEmpty ? nil : MarkStyle(fontScores: fonts, ink: 60))
    }

    /// A page whose printed number is at `box` (pixels), plus other marks and ink.
    static func input(printed box: PixelRect?, value: Int = 0, marks: [LayoutMark] = [], ink: [PixelRect] = [],
                      fonts: [String: Double] = [:]) -> PageLayoutInput {
        var all = marks
        if let box { all.append(mark(box, value: value, fonts: fonts)) }
        return PageLayoutInput(geometry: geometry, marks: all, topInk: grid(ink + (box.map { [$0] } ?? []) + all.map { PixelRect($0.mark) }))
    }

    static func reviewed(_ page: Int, number: Int?, printed box: PixelRect?, value: Int = 0, suffix: String = "",
                         change: PageNumberChange) -> ReviewedPage {
        let printed = box.map {
            PageNumberCandidate(value: value, suffix: suffix, x: $0.midX / Double(width), y: $0.midY / Double(height))
        }
        return ReviewedPage(page: page, song: 0, printed: printed, number: number, status: .found, source: .automatic,
                            change: change)
    }

    // The song's printed 3, in the right corner: 30 px digits, outer edge 16 px inside the staves'
    // end, baseline 60 px above the first staff.
    static let ref = PixelRect(x: 860, y: 110, width: 24, height: 30)
    static let boldWins = ["TimesNewRomanPS-BoldMT": 0.8, "TimesNewRomanPSMT": 0.6]

    @Test func addedNumberIsPlacedLikeTheSongsOwn() throws {
        let pages = [Self.reviewed(1, number: 3, printed: Self.ref, value: 3, change: .none),
                     Self.reviewed(2, number: 4, printed: nil, change: .add)]
        let inputs = [Self.input(printed: Self.ref, value: 3, fonts: Self.boldWins), Self.input(printed: nil)]
        let r = PageNumberLayout.plan(pages, inputs: inputs)
        #expect(r[0].drawing == nil && r[0].problem == nil)
        let d = try #require(r[1].drawing)
        #expect(d.text == "4" && d.side == .left)
        #expect(d.digitHeight == 30)
        #expect(abs(d.outerX - 116) < 0.01)      // mirrored: 16 px inside the staves' left end
        #expect(abs(d.baselineY - 140) < 0.01)   // 60 px above the first staff
        #expect(d.font == "TimesNewRomanPS-BoldMT")
        #expect(d.ink == 60)
        #expect(d.whiteOuts.isEmpty)
    }

    @Test func replacedNumberTakesTheOldOnesPlace() throws {
        let old = PixelRect(x: 850, y: 100, width: 30, height: 28)
        let pages = [Self.reviewed(1, number: 5, printed: old, value: 3, change: .replace)]
        let d = try #require(PageNumberLayout.plan(pages, inputs: [Self.input(printed: old, value: 3)])[0].drawing)
        #expect(d.text == "5" && d.side == .right)
        #expect(d.outerX == old.maxX && d.baselineY == old.maxY && d.digitHeight == old.height)
        #expect(d.whiteOuts == [old])
    }

    @Test func handWrittenLetterIsWhitedOutWithTheNumber() throws {
        let digits = PixelRect(x: 850, y: 110, width: 24, height: 21)
        let letter = PixelRect(x: 880, y: 98, width: 28, height: 48)
        let pages = [Self.reviewed(1, number: 13, printed: digits, value: 11, suffix: "A", change: .replace)]
        let input = Self.input(printed: digits, value: 11, marks: [Self.mark(letter, value: nil, text: "A")])
        let d = try #require(PageNumberLayout.plan(pages, inputs: [input])[0].drawing)
        #expect(d.whiteOuts == [digits.union(letter)])
    }

    @Test func removingALetterWhitesOutOnlyTheLetter() throws {
        let digits = PixelRect(x: 850, y: 110, width: 24, height: 21)
        let letter = PixelRect(x: 878, y: 98, width: 28, height: 48)
        let pages = [Self.reviewed(1, number: 9, printed: digits, value: 9, suffix: "A", change: .removeLetter)]
        let input = Self.input(printed: digits, value: 9, marks: [Self.mark(letter, value: nil, text: "A")])
        let d = try #require(PageNumberLayout.plan(pages, inputs: [input])[0].drawing)
        #expect(d.text.isEmpty)
        #expect(d.whiteOuts == [letter])
        // A letter whose mark overlaps the digits: only the part right of them.
        let close = PixelRect(x: 870, y: 98, width: 28, height: 48)
        let input2 = Self.input(printed: digits, value: 9, marks: [Self.mark(close, value: nil, text: "A")])
        let d2 = try #require(PageNumberLayout.plan(pages, inputs: [input2])[0].drawing)
        #expect(d2.whiteOuts == [PixelRect(x: 875, y: 98, width: 23, height: 48)])
    }

    @Test func removingALetterReadWithTheDigits() throws {
        // "9A" read as one mark (the candidate), the digits on their own, and the letter.
        let whole = PixelRect(x: 850, y: 98, width: 56, height: 48)
        let digits = PixelRect(x: 850, y: 110, width: 24, height: 21)
        let letter = PixelRect(x: 878, y: 98, width: 28, height: 48)
        let pages = [Self.reviewed(1, number: 9, printed: whole, value: 9, suffix: "A", change: .removeLetter)]
        let marks = [Self.mark(digits, value: 9), Self.mark(letter, value: nil, text: "A")]
        let d = try #require(PageNumberLayout.plan(pages, inputs: [Self.input(printed: whole, value: 9, marks: marks)])[0].drawing)
        #expect(d.whiteOuts == [letter] && d.outerX == digits.maxX)
        // Without the digits' own mark: they end where the letter begins.
        let input2 = Self.input(printed: whole, value: 9, marks: [Self.mark(letter, value: nil, text: "A")])
        let d2 = try #require(PageNumberLayout.plan(pages, inputs: [input2])[0].drawing)
        #expect(d2.whiteOuts == [letter] && d2.outerX == letter.x - 1)
    }

    @Test func movedNumberGoesToTheOuterCorner() throws {
        // 3 printed in the left (inner) corner of an odd page.
        let old = PixelRect(x: 116, y: 110, width: 24, height: 30)
        let pages = [Self.reviewed(1, number: 3, printed: old, value: 3, change: .move)]
        let d = try #require(PageNumberLayout.plan(pages, inputs: [Self.input(printed: old, value: 3)])[0].drawing)
        #expect(d.side == .right && abs(d.outerX - 884) < 0.01)
        #expect(d.whiteOuts == [old])
    }

    @Test func nothingIsDrawnOverInk() {
        let refPage = Self.reviewed(1, number: 3, printed: Self.ref, value: 3, change: .none)
        let add = Self.reviewed(2, number: 4, printed: nil, change: .add)
        // A word where the 4 would go (left corner, x ≈ 116–135, y 110–140).
        let word = PixelRect(x: 105, y: 115, width: 60, height: 20)
        let r = PageNumberLayout.plan([refPage, add], inputs: [Self.input(printed: Self.ref, value: 3),
                                                               Self.input(printed: nil, ink: [word])])
        #expect(r[1].drawing == nil && r[1].problem == .blocked)
        #expect(r[1].blockedDrawing?.text == "4")
    }

    @Test func numberSizedMarkNearbyIsProbablyTheUnreadNumber() {
        let refPage = Self.reviewed(1, number: 3, printed: Self.ref, value: 3, change: .none)
        let add = Self.reviewed(2, number: 4, printed: nil, change: .add)
        // An unread mark the size of a digit, a little left of where the 4 would go.
        let unread = Self.mark(PixelRect(x: 40, y: 108, width: 20, height: 30), value: nil)
        let r = PageNumberLayout.plan([refPage, add], inputs: [Self.input(printed: Self.ref, value: 3),
                                                               Self.input(printed: nil, marks: [unread])])
        // Not a problem: the page keeps its printed number, and nothing is drawn.
        #expect(r[1].problem == nil && r[1].drawing == nil)
        #expect(r[1].printedUnread == PixelRect(x: 40, y: 108, width: 20, height: 30))
    }

    @Test func numberCanBeAddedAnywayBesideAnUnreadOne() throws {
        let refPage = Self.reviewed(1, number: 3, printed: Self.ref, value: 3, change: .none)
        var add = Self.reviewed(2, number: 4, printed: nil, change: .add)
        let unread = Self.mark(PixelRect(x: 40, y: 108, width: 20, height: 30), value: nil)
        let inputs = [Self.input(printed: Self.ref, value: 3), Self.input(printed: nil, marks: [unread])]
        // Offered, but not as a guess, which would be shown on the page by itself.
        let offered = PageNumberLayout.plan([refPage, add], inputs: inputs)[1]
        #expect(offered.drawing == nil && offered.guess == nil)
        let anyway = try #require(offered.anyway)
        #expect(anyway.text == "4" && anyway.digitHeight == 30 && anyway.manual)
        // Taking the offer adds exactly that number, and whites out nothing.
        add.placement = PageNumberPlacement(anyway)
        let taken = PageNumberLayout.plan([refPage, add], inputs: inputs)[1]
        #expect(taken.drawing == anyway && taken.drawing?.whiteOuts == [])
        #expect(taken.printedUnread == nil && taken.anyway == nil)
    }

    @Test func numberSizedMarkNearAReplacementIsStillAProblem() {
        // A wrong 9 printed in the outer corner, to be replaced by 4, and another unread mark
        // the size of a number beside it: which one is the page's number isn't clear.
        let refPage = Self.reviewed(1, number: 3, printed: Self.ref, value: 3, change: .none)
        let old = PixelRect(x: 116, y: 110, width: 18, height: 30)
        let replace = Self.reviewed(2, number: 4, printed: old, value: 9, change: .replace)
        let unread = Self.mark(PixelRect(x: 40, y: 108, width: 20, height: 30), value: nil)
        let r = PageNumberLayout.plan([refPage, replace], inputs: [Self.input(printed: Self.ref, value: 3),
                                                                   Self.input(printed: old, value: 9, marks: [unread])])
        #expect(r[1].problem == .probablyPrinted && r[1].printedUnread == nil)
    }

    // A crowded mark: an unread printed 4 just right of a hand-written word in the left corner,
    // where the 4 would be added (x ≈ 116–135, y 110–140).
    static let word = PixelRect(x: 150, y: 100, width: 140, height: 40)
    static let crowdedFour = PixelRect(x: 116, y: 110, width: 18, height: 30)

    static func addFour(crowded: [LayoutMark], change: PageNumberChange = .add) -> PageNumberLayoutResult {
        let refPage = reviewed(1, number: 3, printed: ref, value: 3, change: .none)
        let page = reviewed(2, number: 4, printed: nil, change: change)
        var input = input(printed: nil, ink: [word] + crowded.map { PixelRect($0.mark) })
        input.crowded = crowded
        return PageNumberLayout.plan([refPage, page], inputs: [Self.input(printed: ref, value: 3), input])[1]
    }

    @Test func crowdedMarkReadingAsTheNumberIsThePrintedNumber() {
        let r = Self.addFour(crowded: [Self.mark(Self.crowdedFour, value: 4)])
        #expect(r.problem == nil && r.drawing == nil)
        #expect(r.printedUnread == Self.crowdedFour)
    }

    @Test func crowdedMarksOnlyCountAsTheExactNumber() {
        // Another number: hand-writing can look like any number.
        #expect(Self.addFour(crowded: [Self.mark(Self.crowdedFour, value: 7)]).problem == .blocked)
        // Part of a longer number: the 4 of a 14.
        let fourteen = PixelRect(x: 98, y: 110, width: 36, height: 30)
        let r = Self.addFour(crowded: [Self.mark(Self.crowdedFour, value: 4), Self.mark(fourteen, value: 14)])
        #expect(r.problem == .blocked && r.printedUnread == nil)
    }

    /// Adds a 4 (left corner) to a page whose top edge has `edge` ink, read as `crowded` marks.
    static func addFourAtTheEdge(_ edge: PixelRect, crowded: [LayoutMark] = []) -> PageNumberLayoutResult {
        let refPage = reviewed(1, number: 3, printed: ref, value: 3, change: .none)
        var page = input(printed: nil, ink: [edge])
        page.crowded = crowded
        return PageNumberLayout.plan([refPage, reviewed(2, number: 4, printed: nil, change: .add)],
                                     inputs: [input(printed: ref, value: 3), page])[1]
    }

    @Test func numberCutOffAtTheTopEdgeIsRedrawnWhereItWas() throws {
        // The bottom 12 px of a 4, touching the top edge, near where the 4 would go (x 116).
        let r = Self.addFourAtTheEdge(PixelRect(x: 112, y: 0, width: 24, height: 12))
        #expect(r.problem == nil && r.printedUnread == nil)
        let d = try #require(r.drawing)
        #expect(d.text == "4" && d.side == .left && d.digitHeight == 30)
        #expect(abs(d.outerX - 114) < 0.01)              // in line with the remains
        #expect(abs(d.baselineY - (3.6 + 30)) < 0.01)    // just below the edge, not 60 px lower
        #expect(d.cutOffArea?.contains(PixelRect(x: 112, y: 0, width: 24, height: 12)) == true)
    }

    @Test func bigInkAtTheTopEdgeIsNotACutOffNumber() throws {
        // A 45 px tall note touching the top edge near where the 4 goes: not the remains of a
        // number, so the 4 goes in its usual place (nothing is whited out there).
        let r = Self.addFourAtTheEdge(PixelRect(x: 70, y: 0, width: 80, height: 45))
        let d = try #require(r.drawing)
        #expect(abs(d.baselineY - 140) < 0.01)
    }

    @Test func nearlyWholeNumberAtTheTopEdgeIsThePrintedNumber() {
        let whole = PixelRect(x: 112, y: 0, width: 20, height: 26)   // 87% of the 30 px digit
        let r = Self.addFourAtTheEdge(whole, crowded: [Self.mark(whole, value: 4)])
        #expect(r.problem == nil && r.drawing == nil && r.printedUnread == whole)
    }

    @Test func readableButCutNumberAtTheTopEdgeIsRedrawn() {
        // Vision reads numbers missing a third of their height; those are still redrawn.
        let cut = PixelRect(x: 112, y: 0, width: 20, height: 20)
        let r = Self.addFourAtTheEdge(cut, crowded: [Self.mark(cut, value: 4)])
        #expect(r.problem == nil && r.printedUnread == nil && r.drawing?.text == "4")
    }

    @Test func barNumbersAboveTheStaffDontBlock() throws {
        let refPage = Self.reviewed(1, number: 3, printed: Self.ref, value: 3, change: .none)
        let add = Self.reviewed(2, number: 4, printed: nil, change: .add)
        // A bar number just above the first staff's start, below and right of the new number.
        let bar = Self.mark(PixelRect(x: 150, y: 168, width: 24, height: 22), value: 25)
        let r = PageNumberLayout.plan([refPage, add], inputs: [Self.input(printed: Self.ref, value: 3),
                                                               Self.input(printed: nil, marks: [bar])])
        #expect(r[1].problem == nil)
        #expect(try #require(r[1].drawing).text == "4")
    }

    @Test func numberCloseAboveTheStaffIsNotBlockedByIt() throws {
        // The song's numbers sit only 20 px (one staff space) above the staff (sp26 p. 4).
        let close = PixelRect(x: 860, y: 150, width: 24, height: 30)
        let pages = [Self.reviewed(1, number: 3, printed: close, value: 3, change: .none),
                     Self.reviewed(2, number: 4, printed: nil, change: .add)]
        let r = PageNumberLayout.plan(pages, inputs: [Self.input(printed: close, value: 3), Self.input(printed: nil)])
        let d = try #require(r[1].drawing)
        #expect(abs(d.baselineY - 180) < 0.01)
    }

    @Test func numbersNearTheTopEdgeStayAsHighAsTheSongsOwn() throws {
        // Printed numbers 15 px from the top edge, half their height: added ones go there too.
        let high = PixelRect(x: 860, y: 15, width: 24, height: 30)
        let pages = [Self.reviewed(1, number: 3, printed: high, value: 3, change: .none),
                     Self.reviewed(2, number: 4, printed: nil, change: .add)]
        let r = PageNumberLayout.plan(pages, inputs: [Self.input(printed: high, value: 3), Self.input(printed: nil)])
        #expect(abs(try #require(r[1].drawing).baselineY - 45) < 0.01)
    }

    @Test func oldNumberMustBeFound() {
        // The review says replace, but no mark matches the printed number.
        let old = PixelRect(x: 850, y: 100, width: 30, height: 28)
        let pages = [Self.reviewed(1, number: 5, printed: old, value: 3, change: .replace)]
        let r = PageNumberLayout.plan(pages, inputs: [Self.input(printed: nil)])
        #expect(r[0].drawing == nil && r[0].problem == .oldNumberNotFound)
    }

    @Test func withoutAnInkGridNothingIsDrawn() {
        var input = Self.input(printed: nil)
        input.topInk = nil
        let r = PageNumberLayout.plan([Self.reviewed(1, number: 4, printed: nil, change: .add)], inputs: [input])
        #expect(r[0].problem == .blocked)
    }

    @Test func edgeRemainsAreSmallInkAtTheTopEdgeWhollyInsideTheArea() {
        let small = PixelRect(x: 112, y: 0, width: 24, height: 12)     // remains of a cut-off digit
        let big = PixelRect(x: 300, y: 0, width: 80, height: 45)       // a note reaching the edge
        let runningOut = PixelRect(x: 480, y: 0, width: 60, height: 10) // starts outside the area
        let below = PixelRect(x: 700, y: 5, width: 20, height: 20)     // doesn't touch the edge
        let g = Self.grid([small, big, runningOut, below])
        // A 30 px digit, one digit long: up to 36 px tall and 48.6 px wide (plus two cells).
        let limit = PageNumberDrawing.remainsLimit(digitHeight: 30, digits: 1)
        #expect(g.edgeRemains(in: PixelRect(x: 56, y: 0, width: 200, height: 180), limit: limit) == [small])
        #expect(g.edgeRemains(in: PixelRect(x: 250, y: 0, width: 200, height: 180), limit: limit).isEmpty)
        #expect(g.edgeRemains(in: PixelRect(x: 500, y: 0, width: 100, height: 180), limit: limit).isEmpty)
        #expect(g.edgeRemains(in: PixelRect(x: 650, y: 0, width: 200, height: 180), limit: limit).isEmpty)
    }

    @Test func inkGridIgnoresSpecksAndExceptions() {
        var mask = BitMask(width: 100, height: 100)
        mask.bits[10 * 100 + 10] = 1   // a speck of dust
        for y in 20..<30 { for x in 50..<60 { mask.bits[y * 100 + x] = 1 } }
        let g = InkGrid(ink: mask, fraction: 0.5)
        #expect(!g.hasInk(in: PixelRect(x: 0, y: 0, width: 30, height: 15)))
        #expect(g.hasInk(in: PixelRect(x: 45, y: 15, width: 10, height: 10)))
        #expect(!g.hasInk(in: PixelRect(x: 45, y: 15, width: 10, height: 10), except: [PixelRect(x: 48, y: 18, width: 14, height: 14)]))
        // Below the grid nothing is known, so it counts as ink.
        #expect(g.hasInk(in: PixelRect(x: 0, y: 60, width: 10, height: 10)))
    }

    // MARK: - Placed by hand (Feature I)

    /// A song whose page 4 has handwriting where the number goes.
    static func blocked(placement: PageNumberPlacement? = nil, change: PageNumberChange = .add) -> [PageNumberLayoutResult] {
        var second = reviewed(2, number: 4, printed: nil, change: change)
        second.placement = placement
        let writing = PixelRect(x: 100, y: 105, width: 300, height: 40)
        return PageNumberLayout.plan([reviewed(1, number: 3, printed: ref, value: 3, change: .none), second],
                                     inputs: [input(printed: ref, value: 3, fonts: boldWins), input(printed: nil, ink: [writing])])
    }

    @Test func blockedNumberIsOfferedButNotDrawn() throws {
        let r = Self.blocked()[1]
        #expect(r.problem == .blocked && r.drawing == nil)
        let guess = try #require(r.guess)
        #expect(guess.manual && guess.text == "4")
        #expect(abs(guess.outerX - 116) < 0.01 && abs(guess.baselineY - 140) < 0.01)
    }

    @Test func placedNumberIsDrawnWhereItWasPutEvenOverInk() throws {
        // On the handwriting, and right-aligned though 4 is a left-hand page.
        let place = PageNumberPlacement(side: .right, outerX: 250, baselineY: 130)
        let r = Self.blocked(placement: place)[1]
        #expect(r.problem == nil && r.guess == nil)
        let d = try #require(r.drawing)
        #expect(d.manual && PageNumberPlacement(d) == place)
        // The look of the song's numbers; nothing whited out.
        #expect(d.text == "4" && d.digitHeight == 30 && d.font == "TimesNewRomanPS-BoldMT" && d.ink == 60)
        #expect(d.whiteOuts.isEmpty && d.cutOffArea == nil)
        // Not for a page that needs no number.
        #expect(Self.blocked(placement: place, change: .none)[1].drawing == nil)
    }

    @Test func placedNumberIsDrawnBesideAnUnreadOne() throws {
        let place = PageNumberPlacement(side: .left, outerX: 300, baselineY: 60)
        var p = Self.reviewed(1, number: 4, printed: nil, change: .add)
        let unread = Self.mark(PixelRect(x: 105, y: 100, width: 36, height: 38), value: nil)
        #expect(PageNumberLayout.plan([p], inputs: [Self.input(printed: nil, marks: [unread])])[0].printedUnread != nil)
        p.placement = place
        let r = PageNumberLayout.plan([p], inputs: [Self.input(printed: nil, marks: [unread])])[0]
        #expect(r.printedUnread == nil && r.drawing.map(PageNumberPlacement.init) == place)
    }

    /// A number the program adds by itself can be moved; what it removes stays removed.
    @Test func movingAnAutomaticNumberKeepsTheCutOffRemainsRemoved() throws {
        var edge = Self.input(printed: nil, ink: [PixelRect(x: 112, y: 0, width: 24, height: 12)])
        edge.crowded = []
        let inputs = [Self.input(printed: Self.ref, value: 3), edge]
        let refPage = Self.reviewed(1, number: 3, printed: Self.ref, value: 3, change: .none)
        var add = Self.reviewed(2, number: 4, printed: nil, change: .add)
        let automatic = try #require(PageNumberLayout.plan([refPage, add], inputs: inputs)[1].drawing)
        #expect(!automatic.manual && automatic.cutOffArea != nil)
        add.placement = PageNumberPlacement(side: .left, outerX: 300, baselineY: 70)
        let moved = try #require(PageNumberLayout.plan([refPage, add], inputs: inputs)[1].drawing)
        #expect(moved.manual && PageNumberPlacement(moved) == add.placement)
        #expect(moved.cutOffArea == automatic.cutOffArea)
        #expect(moved.automaticPlace == PageNumberPlacement(automatic) && automatic.automaticPlace == nil)
        // It is part of what is approved, and survives saving.
        #expect(try JSONDecoder().decode(PageNumberDrawing.self, from: JSONEncoder().encode(moved)) == moved)
        #expect(moved.text == "4" && moved.digitHeight == automatic.digitHeight && moved.font == automatic.font)
    }

    /// A number to move or replace can be placed by hand too, whether the program can do it or not.
    /// The old number is whited out then, but not while the new one is only offered.
    @Test(arguments: [PageNumberChange.move, .replace], [true, false])
    func movedAndReplacedNumbersCanBePlaced(change: PageNumberChange, isBlocked: Bool) throws {
        // The old number is in the right corner; an even page's goes on the left.
        let old = PixelRect(x: 860, y: 110, width: 24, height: 30)
        let value = change == .move ? 4 : 7
        let writing = isBlocked ? [PixelRect(x: 100, y: 105, width: 300, height: 40)] : []
        let inputs = [Self.input(printed: Self.ref, value: 3), Self.input(printed: old, value: value, ink: writing)]
        let refPage = Self.reviewed(1, number: 3, printed: Self.ref, value: 3, change: .none)
        var page = Self.reviewed(2, number: 4, printed: old, value: value, change: change)
        let before = PageNumberLayout.plan([refPage, page], inputs: inputs)[1]
        if isBlocked {
            #expect(before.problem != nil && before.drawing == nil)
            let guess = try #require(before.guess)
            #expect(guess.text == "4" && guess.side == .left && guess.whiteOuts.isEmpty)
        } else {
            #expect(before.drawing?.whiteOuts.isEmpty == false)
        }
        page.placement = PageNumberPlacement(side: .left, outerX: 420, baselineY: 70)
        let after = PageNumberLayout.plan([refPage, page], inputs: inputs)[1]
        #expect(after.problem == nil && after.guess == nil)
        let d = try #require(after.drawing)
        #expect(d.manual && d.text == "4" && PageNumberPlacement(d) == page.placement)
        #expect(d.whiteOuts.contains { $0.contains(old) })
        #expect(d.automaticPlace == before.drawing.map(PageNumberPlacement.init))
    }

    /// Without the old number's mark it can't be whited out, so placing would leave two numbers.
    @Test func numberIsNotPlacedWhenTheOldOneIsntFound() {
        var page = Self.reviewed(1, number: 4, printed: Self.ref, value: 4, change: .move)
        page.placement = PageNumberPlacement(side: .left, outerX: 420, baselineY: 70)
        let r = PageNumberLayout.plan([page], inputs: [Self.input(printed: nil)])[0]
        #expect(r.problem == .oldNumberNotFound && r.drawing == nil && r.guess == nil)
    }

    @Test func guessIsKeptOnThePage() throws {
        let off = PageNumberDrawing(text: "12", font: "Helvetica", digitHeight: 30, side: .left, outerX: -20, baselineY: 10,
                                    ink: 40, whiteOuts: [])
        let box = try #require(PageNumberLayout.bestGuess(off, on: Self.geometry)?.approximateBox)
        #expect(box.x >= 0 && box.y >= 0)
        #expect(PageNumberLayout.bestGuess(off, on: PageGeometry(width: 0, height: 0)) == nil)
    }

    @Test func drawingsApprovedBeforeManualPlacingStillLoad() throws {
        let d = PageNumberDrawing(text: "4", font: "Helvetica", digitHeight: 30, side: .left, outerX: 9, baselineY: 40,
                                  ink: 40, whiteOuts: [Self.ref], cutOffArea: Self.ref)
        let data = try JSONEncoder().encode(d)
        #expect(!String(decoding: data, as: UTF8.self).contains("manual"))
        #expect(try JSONDecoder().decode(PageNumberDrawing.self, from: data) == d)
        var m = d
        m.manual = true
        #expect(try JSONDecoder().decode(PageNumberDrawing.self, from: JSONEncoder().encode(m)) == m)
    }
}
