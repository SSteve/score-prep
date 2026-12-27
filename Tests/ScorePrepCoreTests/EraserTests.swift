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

    @Test func marksSaveAndLoadCompactly() throws {
        let mark = EraserStroke(runs: [PixelRun(y: 3, x0: 1, x1: 5), PixelRun(y: 4, x0: 2, x1: 3)])
        let data = try JSONEncoder().encode(mark)
        #expect(String(decoding: data, as: UTF8.self).contains("3 1 5;4 2 3"))
        #expect(try JSONDecoder().decode(EraserStroke.self, from: data) == mark)
        // Saved before marks could be erased.
        let old = Data(#"{"points":[{"x":1,"y":2}],"radius":3}"#.utf8)
        #expect(try JSONDecoder().decode(EraserStroke.self, from: old) == EraserStroke(points: [PagePoint(x: 1, y: 2)], radius: 3))
    }
}

@Suite struct MarkPickerTests {
    static func fill(_ r: inout Raster, _ xs: Range<Int>, _ ys: Range<Int>, _ v: UInt8 = 0) {
        for y in ys { for x in xs { r.data[y * r.width + x] = v } }
    }

    /// Paper with an L-shaped mark (soft edge below its foot) and a separate dot.
    static func page() -> Raster {
        var r = Raster(width: 300, height: 200, channels: 1, fill: 240)
        fill(&r, 50..<54, 20..<60)
        fill(&r, 50..<90, 56..<60)
        fill(&r, 50..<90, 60..<61, 210)
        fill(&r, 100..<104, 56..<60)
        return r
    }

    @Test func erasesTheWholeMarkAndNothingElse() throws {
        var r = Self.page()
        let picker = MarkPicker(r, fits: [])
        let mark = try #require(picker.mark(at: PagePoint(x: 52, y: 25)))
        #expect(Eraser.whiteOut([mark], in: &r))
        var expected = Raster(width: 300, height: 200, channels: 1, fill: 240)
        Self.fill(&expected, 100..<104, 56..<60)
        #expect(r == expected)
    }

    @Test func findsOnlyWhatIsNear() {
        let picker = MarkPicker(Self.page(), fits: [])
        #expect(picker.mark(at: PagePoint(x: 200, y: 150), tolerance: 5) == nil)
        #expect(picker.mark(at: PagePoint(x: 46, y: 30)) == nil)
        #expect(picker.mark(at: PagePoint(x: 46, y: 30), tolerance: 6) != nil)
        #expect(picker.mark(at: PagePoint(x: -5, y: 1e30), tolerance: 6) == nil)
    }

    @Test func findsFaintMarks() throws {
        var r = Raster(width: 300, height: 200, channels: 1, fill: 240)
        Self.fill(&r, 20..<24, 20..<24, 0)
        Self.fill(&r, 50..<90, 100..<103, 205)
        let mark = try #require(MarkPicker(r, fits: []).mark(at: PagePoint(x: 60, y: 101)))
        #expect(mark.contains(PagePoint(x: 88, y: 101)))
    }

    /// Cutting a mark with the brush first leaves its other part alone.
    @Test func stopsAtWhatIsErased() throws {
        let picker = MarkPicker(Self.page(), fits: [])
        let cut = EraserStroke(points: [PagePoint(x: 70, y: 50), PagePoint(x: 70, y: 66)], radius: 3)
        let mark = try #require(picker.mark(at: PagePoint(x: 52, y: 25), erased: [cut]))
        #expect(mark.contains(PagePoint(x: 60, y: 58)))
        #expect(!mark.contains(PagePoint(x: 80, y: 58)))
        #expect(picker.mark(at: PagePoint(x: 70, y: 58), erased: [cut]) == nil)
    }

    /// A line crossing a staff, whose lines go on past the traced part, is erased only up to it.
    @Test(arguments: [0.0, 0.02]) func stopsAtTheStaff(slope: Double) throws {
        var r = Raster(width: 600, height: 300, channels: 1, fill: 240)
        func line(_ i: Int, _ x: Int) -> Int { Int((130 + 14 * Double(i) + slope * Double(x - 300)).rounded()) }
        for i in 0..<5 { for x in 50..<550 { Self.fill(&r, x..<x + 1, line(i, x)..<line(i, x) + 2) } }
        for x in [300, 540] { Self.fill(&r, x..<x + 4, 40..<260) }
        let fit = StaffFit(offsets: (0..<5).map { 130.5 + 14 * Double($0) }, slope: slope, curvature: 0, xRef: 300,
                           xMin: 100, xMax: 500, rms: 0, pointCount: 100)
        let picker = MarkPicker(r, fits: [fit])
        #expect(picker.mark(at: PagePoint(x: 301, y: 158)) == nil, "on the staff")
        for x in [300, 540] {
            let mark = try #require(picker.mark(at: PagePoint(x: Double(x) + 1, y: 60)))
            var after = r
            Eraser.whiteOut([mark], in: &after)
            #expect(after.data[60 * 600 + x] == 240)
            #expect(after.data[250 * 600 + x] == 0, "the part below the staff is another mark")
            for i in 0..<5 { for c in 50..<550 { #expect(after.data[line(i, c) * 600 + c] == 0) } }
        }
    }

    @Test func aSweepCollectsEveryMarkItTouches() throws {
        var r = Self.page()
        let ink = MarkPicker(r, fits: []).remaining(after: [])
        let sweep = MarkSweep(ink, from: PagePoint(x: 40, y: 58), tolerance: 2)
        #expect(sweep.stroke == nil, "starts on paper")
        // One long move passes over both marks.
        #expect(sweep.move(to: PagePoint(x: 150, y: 58)))
        #expect(!sweep.move(to: PagePoint(x: 40, y: 58)), "nothing is collected twice")
        Eraser.whiteOut([try #require(sweep.stroke)], in: &r)
        #expect(r == Raster(width: 300, height: 200, channels: 1, fill: 240))
    }

    /// A dot beside an erased mark is still found, but nothing where the mark was, nor on a staff.
    @Test func knowsWhereInkIsLeft() throws {
        let picker = MarkPicker(Self.page(), fits: [])
        let mark = try #require(picker.mark(at: PagePoint(x: 52, y: 25)))
        let ink = picker.remaining(after: [mark])
        #expect(!ink.hasInk(at: PagePoint(x: 80, y: 58), radius: 5))
        #expect(ink.hasInk(at: PagePoint(x: 97, y: 58), radius: 5))
        #expect(!ink.hasInk(at: PagePoint(x: 1e30, y: -1e30), radius: 5))
        #expect(picker.remaining(after: []).hasInk(at: PagePoint(x: 80, y: 58), radius: 0))
    }

    /// Compression noise around an erased mark goes too, but not a neighbor's soft edge.
    @Test func cleansTheNoiseAroundAMark() throws {
        var r = Self.page()
        Self.fill(&r, 60..<61, 65..<66, 225)
        Self.fill(&r, 99..<100, 56..<60, 220)
        let mark = try #require(MarkPicker(r, fits: []).mark(at: PagePoint(x: 52, y: 25)))
        Eraser.whiteOut([mark], in: &r)
        #expect(r.data[65 * 300 + 60] == 240)
        #expect(r.data[57 * 300 + 99] == 220)
    }
}
