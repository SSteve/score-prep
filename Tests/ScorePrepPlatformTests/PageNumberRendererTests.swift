#if canImport(CoreText) && canImport(CoreGraphics)
import Foundation
import Testing
import ScorePrepCore
@testable import ScorePrepPlatform

/// Making page-number changes on a page image (B2).
@Suite struct PageNumberRendererTests {
    /// A light gray page (paper 245) with a dark block where an old number is.
    static func page() -> Raster {
        var r = Raster(width: 400, height: 300, channels: 1, fill: 245)
        for y in 40..<70 { for x in 300..<330 { r.data[y * 400 + x] = 30 } }
        return r
    }

    static let drawing = PageNumberDrawing(
        text: "7", font: "TimesNewRomanPSMT", digitHeight: 30, side: .left, outerX: 40, baselineY: 70, ink: 40,
        whiteOuts: [PixelRect(x: 300, y: 40, width: 30, height: 30)])

    @Test func whitesOutAndDraws() {
        let before = Self.page()
        let after = PageNumberRenderer.render(before, corrections: [], numbering: Self.drawing)
        // The old number is gone, filled with the paper's gray rather than pure white.
        let old = (40..<70).flatMap { y in (300..<330).map { after.data[y * 400 + $0] } }
        #expect(old.allSatisfy { $0 == 245 })
        // The new number is drawn in its box, about as dark as asked.
        let box = (40..<70).flatMap { y in (40..<70).map { after.data[y * 400 + $0] } }
        #expect(box.min()! <= 60)
        #expect(box.filter { $0 < 128 }.count > 40)
        // Nothing else changes.
        for y in 0..<300 {
            for x in 0..<400 where !(x >= 290 && x < 340 && y >= 30 && y < 80) && !(x >= 35 && x < 80 && y >= 35 && y < 75) {
                #expect(after.data[y * 400 + x] == before.data[y * 400 + x])
                if after.data[y * 400 + x] != before.data[y * 400 + x] { return }
            }
        }
    }

    /// The stages the app shows on their own (← removed, → added) make up the exported page.
    @Test func stagesMatchTheExportedPage() {
        let before = Self.page()
        let stages = PageNumberRenderer.renderStages(before, corrections: [], numbering: Self.drawing)
        #expect(stages.page == PageNumberRenderer.render(before, corrections: [], numbering: Self.drawing))
        #expect(stages.numberingChanged)
        // Cleaned: the old number whited out, the new one not drawn yet.
        let old = (40..<70).flatMap { y in (300..<330).map { stages.cleaned.data[y * 400 + $0] } }
        #expect(old.allSatisfy { $0 == 245 })
        let box = (40..<70).flatMap { y in (40..<70).map { stages.cleaned.data[y * 400 + $0] } }
        #expect(box.allSatisfy { $0 == 245 })
    }

    @Test func withoutChangesThePageIsUntouched() {
        let before = Self.page()
        #expect(PageNumberRenderer.render(before, corrections: [], numbering: nil) == before)
    }

    @Test func numberIsSizedByItsDigitHeight() throws {
        let placed = try #require(PageNumberRenderer.placement(Self.drawing, corrections: []))
        #expect(placed.box.height == 30)
        #expect(placed.box.x == 40 && placed.box.maxY == 70)
        let wide = PageNumberDrawing(text: "17", font: "TimesNewRomanPSMT", digitHeight: 30, side: .right,
                                     outerX: 380, baselineY: 70, ink: 40, whiteOuts: [])
        let p2 = try #require(PageNumberRenderer.placement(wide, corrections: []))
        #expect(abs(p2.box.maxX - 380) < 0.01)
        #expect(p2.box.width > placed.box.width)
    }

    @Test func cutOffRemainsAtTheTopEdgeAreRemoved() {
        var page = Raster(width: 400, height: 300, channels: 1, fill: 245)
        // The bottom of a number cut off by the scanner, touching the top edge.
        for y in 0..<6 { for x in 200..<215 { page.data[y * 400 + x] = 40 } }
        // Music lower down, reaching into the area: left alone.
        for y in 60..<64 { for x in 100..<400 { page.data[y * 400 + x] = 40 } }
        var d = Self.drawing
        d.whiteOuts = []
        d.cutOffArea = PixelRect(x: 150, y: 0, width: 100, height: 80)
        PageNumberRenderer.whiteOut(d, in: &page)
        #expect((0..<6).allSatisfy { y in (200..<215).allSatisfy { page.data[y * 400 + $0] == 245 } })
        #expect(page.data[61 * 400 + 200] == 40)
    }

    @Test func bigInkAtTheTopEdgeIsNotTakenForRemains() {
        var page = Raster(width: 400, height: 300, channels: 1, fill: 245)
        // A note 45 px tall touching the top edge, wholly inside the area: not a cut-off number.
        for y in 0..<45 { for x in 170..<240 { page.data[y * 400 + x] = 40 } }
        var d = Self.drawing
        d.whiteOuts = []
        d.cutOffArea = PixelRect(x: 150, y: 0, width: 100, height: 80)
        PageNumberRenderer.whiteOut(d, in: &page)
        #expect(page.data[10 * 400 + 200] == 40)
    }

    @Test func removingALetterLeavesTheDigitsWhole() {
        var page = Raster(width: 400, height: 300, channels: 1, fill: 245)
        // Digits at x 100–124 (21 px high) and a tall hand-written letter from x 126.
        for y in 110..<131 { for x in 100..<125 { page.data[y * 400 + x] = 30 } }
        for y in 98..<146 { for x in 126..<154 { page.data[y * 400 + x] = 30 } }
        let d = PageNumberDrawing(text: "", font: "TimesNewRomanPSMT", digitHeight: 21, side: .right, outerX: 125,
                                  baselineY: 131, ink: 40, whiteOuts: [PixelRect(x: 126, y: 98, width: 28, height: 48)])
        PageNumberRenderer.whiteOut(d, in: &page)
        #expect((110..<131).allSatisfy { y in (100..<125).allSatisfy { page.data[y * 400 + $0] == 30 } })
        #expect((98..<146).allSatisfy { y in (126..<154).allSatisfy { page.data[y * 400 + $0] == 245 } })
    }

    @Test func numberIsKeptOnThePage() throws {
        var d = Self.drawing
        d.baselineY = 10   // a number placed so high that it would start above the page
        #expect(try #require(PageNumberRenderer.placement(d, corrections: [])).box.y < 0)
        let kept = try #require(PageNumberRenderer.placement(d, corrections: [], page: (400, 300)))
        #expect(kept.box.y == 1 && kept.box.height == 30)
    }

    // A synthetic page rotated ±1.2°: rotating it back lifts one top corner by about 11 px.
    static let synthetic = SyntheticPage()

    @Test(arguments: [-1.2, 1.2])
    func newNumberNearTheTopEdgeStaysOnThePage(_ degrees: Double) throws {
        let image = Self.synthetic.render(.init(rotationDegrees: degrees)).grayscale()
        let w = Double(image.width)
        // Numbers redrawn 4 px below the edge, in either corner.
        for (side, outerX) in [(PageNumberDrawing.Side.left, 60.0), (.right, w - 60)] {
            let d = PageNumberDrawing(text: "4", font: "TimesNewRomanPSMT", digitHeight: 22, side: side,
                                      outerX: outerX, baselineY: 26, ink: 40, whiteOuts: [])
            let planned = PageNumberRenderer.corrections(for: image, options: .init(), numbering: d)
            #expect(planned.report.action == .straightened)
            let box = try #require(PageNumberRenderer.placement(d, corrections: planned.corrections)).box
            #expect(box.y >= -1, "number lands at y \(box.y)")
        }
    }

    @Test(arguments: [-1.2, 1.2])
    func oldNumbersBeingWhitedOutDontMoveThePage(_ degrees: Double) {
        var image = Self.synthetic.render(.init(rotationDegrees: degrees)).grayscale()
        // Old numbers 4 px below the top edge in both corners: one of them would be lifted off.
        let w = image.width
        let olds = [PixelRect(x: 60, y: 4, width: 16, height: 22), PixelRect(x: Double(w - 76), y: 4, width: 16, height: 22)]
        for o in olds {
            for y in Int(o.y)..<Int(o.maxY) { for x in Int(o.x)..<Int(o.maxX) { image.data[y * w + x] = 0 } }
        }
        #expect((Straightener.corrections(for: image).report.inkOffsetY ?? 0) > 0)
        // Both whited out, the new number well below the edge.
        let d = PageNumberDrawing(text: "5", font: "TimesNewRomanPSMT", digitHeight: 22, side: .right,
                                  outerX: Double(w) - 120, baselineY: 90, ink: 40, whiteOuts: olds)
        let report = PageNumberRenderer.corrections(for: image, options: .init(), numbering: d).report
        #expect(report.inkOffsetX == nil && report.inkOffsetY == nil)
    }

    /// A number dragged on the straightened page lands where it was dropped, and doesn't move the page.
    @Test func draggedNumberLandsWhereItWasDropped() throws {
        let page = SyntheticPage().render(.init(rotationDegrees: 1.2))
        let size = (width: page.width, height: page.height)
        for side in [PageNumberDrawing.Side.left, .right] {
            var d = PageNumberDrawing(text: "12", font: "TimesNewRomanPSMT", digitHeight: 24, side: side, outerX: 300,
                                      baselineY: 60, ink: 40, whiteOuts: [], manual: true)
            let plain = PageNumberRenderer.corrections(for: page, options: .init(), numbering: nil).corrections
            #expect(!plain.isEmpty)
            let from = try #require(PageNumberRenderer.placement(d, corrections: plain, page: size)?.box)
            let place = try #require(PageNumberRenderer.placement(moving: d, dx: 210, dy: -9, corrections: plain, page: size))
            d.outerX = place.outerX; d.baselineY = place.baselineY
            let to = try #require(PageNumberRenderer.placement(d, corrections: plain, page: size)?.box)
            #expect(abs(to.x - from.x - 210) < 0.1 && abs(to.y - from.y + 9) < 0.1)
            // The page is straightened as if the number weren't there, even at its very edge.
            d.baselineY = 25
            let with = PageNumberRenderer.corrections(for: page, options: .init(), numbering: d).corrections
            #expect(with == plain)
            // Dragged far off the page, it stops at the edge.
            let edge = try #require(PageNumberRenderer.movedBox(d, dx: -9999, dy: -9999, corrections: plain, page: size))
            #expect(edge.x == 1 && edge.y == 1)
        }
    }

    /// The page was moved down to keep the program's number on it, and stays there when the number is moved.
    @Test func pageStaysStillWhenAnAutomaticNumberIsMoved() throws {
        let page = SyntheticPage().render(.init(rotationDegrees: 1.2))
        // On the side that rises.
        let automatic = PageNumberDrawing(text: "5", font: "TimesNewRomanPSMT", digitHeight: 24, side: .right,
                                          outerX: Double(page.width) - 100, baselineY: 27, ink: 40, whiteOuts: [])
        let other = PageNumberDrawing(text: "5", font: "TimesNewRomanPSMT", digitHeight: 24, side: .left,
                                      outerX: 100, baselineY: 27, ink: 40, whiteOuts: [])
        let plain = PageNumberRenderer.corrections(for: page, options: .init(), numbering: nil).corrections
        var movedPages = 0
        for d in [automatic, other] {
            let before = PageNumberRenderer.corrections(for: page, options: .init(), numbering: d).corrections
            if before != plain { movedPages += 1 }
            var moved = d
            moved.manual = true
            moved.automaticPlace = PageNumberPlacement(d)
            moved.outerX = 600; moved.baselineY = 90
            #expect(PageNumberRenderer.corrections(for: page, options: .init(), numbering: moved).corrections == before)
        }
        // One of the top corners rises, so the check above means something.
        #expect(movedPages > 0)
    }

    /// A moved automatic number: the remains of the cut-off one are removed wherever it is, and
    /// the page is straightened the same, so the app can show it over one preview.
    @Test func movedNumberStillRemovesCutOffRemains() throws {
        var page = SyntheticPage().render(.init(rotationDegrees: 0.8))
        let ch = page.channels
        for y in 0..<10 { for x in 200..<215 { for c in 0..<ch { page.data[(y * page.width + x) * ch + c] = 20 } } }
        var d = PageNumberDrawing(text: "4", font: "TimesNewRomanPSMT", digitHeight: 24, side: .left, outerX: 400,
                                  baselineY: 60, ink: 40, whiteOuts: [],
                                  cutOffArea: PixelRect(x: 150, y: 0, width: 120, height: 60), manual: true,
                                  automaticPlace: PageNumberPlacement(side: .left, outerX: 200, baselineY: 27))
        let first = PageNumberRenderer.corrections(for: page, options: .init(), numbering: d).corrections
        let export = PageNumberRenderer.renderStages(page, corrections: first, numbering: d)
        let preview = PageNumberRenderer.renderStages(page, corrections: first, numbering: d, drawsNumber: false)
        #expect(preview.page == preview.cleaned && preview.cleaned == export.cleaned && export.page != export.cleaned)
        var whole = page
        PageNumberRenderer.whiteOut(d, in: &whole)
        #expect(whole.data[(5 * page.width + 207) * ch] > 200)
        d.outerX = 0; d.baselineY = 0
        #expect(PageNumberRenderer.corrections(for: page, options: .init(), numbering: d).corrections == first)
    }
}
#endif
