import Foundation
import Testing
@testable import ScorePrepCore

@Suite struct EraserTests {
    /// Gray paper with a black horizontal line, rows 50–52.
    static func page(paper: UInt8 = 240, channels: Int = 1) -> Raster {
        var r = Raster(width: 200, height: 100, channels: channels, fill: paper)
        for y in 50..<53 { for x in 0..<200 { for c in 0..<channels { r.data[(y * 200 + x) * channels + c] = 0 } } }
        return r
    }

    @Test(arguments: [1, 3]) func erasesOnlyUnderTheStroke(channels: Int) {
        let before = Self.page(channels: channels)
        var after = before
        let stroke = EraserStroke(points: [PagePoint(x: 60, y: 51), PagePoint(x: 120, y: 51)], radius: 6)
        #expect(Eraser.whiteOut([stroke], in: &after))
        for y in 0..<100 {
            for x in 0..<200 {
                let i = (y * 200 + x) * channels
                if y >= 50, y < 53, x >= 60, x < 120 { #expect(after.data[i] == 240) }
                if x < 53 || x > 127 || y < 44 || y > 58 { #expect(after.data[i] == before.data[i]) }
            }
        }
    }

    @Test func aClickErasesADot() {
        var r = Self.page()
        #expect(Eraser.whiteOut([EraserStroke(points: [PagePoint(x: 100, y: 51)], radius: 5)], in: &r))
        #expect(r.data[51 * 200 + 100] == 240)
        #expect(r.data[51 * 200 + 110] == 0)
    }

    @Test func insideAShadowThePagesPaperIsUsed() {
        var r = Raster(width: 200, height: 100, channels: 1, fill: 240)
        for y in 0..<60 { for x in 0..<60 { r.data[y * 200 + x] = 90 } }
        Eraser.whiteOut([EraserStroke(points: [PagePoint(x: 30, y: 30)], radius: 10)], in: &r)
        #expect(r.data[30 * 200 + 30] == 240)
    }

    @Test func strokesOffThePageAreHarmless() {
        let before = Self.page()
        var r = before
        let off = EraserStroke(points: [PagePoint(x: -500, y: -500), PagePoint(x: -400, y: 1e30)], radius: 5)
        #expect(!Eraser.whiteOut([off, EraserStroke(points: [], radius: 5)], in: &r))
        #expect(r == before)
        // Partly off: the part on the page is erased.
        #expect(Eraser.whiteOut([EraserStroke(points: [PagePoint(x: -20, y: 51), PagePoint(x: 20, y: 51)], radius: 5)], in: &r))
        #expect(r.data[51 * 200] == 240)
    }

    @Test func clicksSelectFromTheTopDown() {
        func across(_ y: Double) -> EraserStroke {
            EraserStroke(points: [PagePoint(x: 10, y: y), PagePoint(x: 90, y: y)], radius: 10)
        }
        // 0, 2 and 3 cover (50, 50); 1 is elsewhere.
        let strokes = [across(50), across(200), across(55), EraserStroke(points: [PagePoint(x: 50, y: 50)], radius: 5)]
        let p = PagePoint(x: 50, y: 50)
        #expect(Eraser.stroke(at: p, in: strokes) == 3)
        #expect(Eraser.stroke(at: p, in: strokes, selected: 3) == 2)
        #expect(Eraser.stroke(at: p, in: strokes, selected: 2) == 0)
        #expect(Eraser.stroke(at: p, in: strokes, selected: 0) == 3, "back to the top")
        #expect(Eraser.stroke(at: p, in: strokes, selected: 1) == 3, "the selected one isn't here")
        #expect(Eraser.stroke(at: PagePoint(x: 50, y: 200), in: strokes, selected: 1) == 1)
        #expect(Eraser.stroke(at: PagePoint(x: 50, y: 100), in: strokes) == nil)
        #expect(Eraser.stroke(at: PagePoint(x: 50, y: 187), in: strokes) == nil)
        #expect(Eraser.stroke(at: PagePoint(x: 50, y: 187), in: strokes, tolerance: 4) == 1)
    }

    @Test func savesAndLoads() throws {
        let stroke = EraserStroke(points: [PagePoint(x: 1.5, y: 2), PagePoint(x: 3, y: 4)], radius: 12)
        let data = try JSONEncoder().encode([stroke])
        #expect(try JSONDecoder().decode([EraserStroke].self, from: data) == [stroke])
    }
}
