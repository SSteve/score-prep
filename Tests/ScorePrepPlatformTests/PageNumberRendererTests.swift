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
}
#endif
