import Foundation
import Testing
@testable import ScorePrepCore

/// Distorted synthetic pages, straightened, then re-measured.
@Suite struct StraightenerTests {
    static let page = SyntheticPage()
    static let expectedStaves = page.staffTops.count

    @Test func metricsOnCleanPage() throws {
        let image = Self.page.render(.init())
        let m = try #require(StaffMetrics.measure(Binarizer.inkMask(image)))
        #expect(abs(m.staffSpace - 14) <= 1)
        #expect(m.lineThickness >= 1 && m.lineThickness <= 3)
    }

    @Test func detectsAllStaves() {
        let image = Self.page.render(.init(rotationDegrees: 0.8))
        let a = PageAnalyzer.analyze(image)
        #expect(a.fits.count == Self.expectedStaves)
        #expect(a.fits.allSatisfy { $0.offsets.count == 5 })
        #expect(abs(a.maxStaffAngleDegrees - 0.8) < 0.05)
    }

    @Test(arguments: [
        SyntheticPage.Distortion(rotationDegrees: -0.7),
        SyntheticPage.Distortion(rotationDegrees: 0.45),
        SyntheticPage.Distortion(rotationDegrees: 2.5),
        SyntheticPage.Distortion(rotationDegrees: -6),
        SyntheticPage.Distortion(rotationDegrees: -0.6, splayDegrees: 0.5),
        SyntheticPage.Distortion(rotationDegrees: 0.5, bowPixels: 4),
        SyntheticPage.Distortion(rotationDegrees: -0.8, splayDegrees: -0.4, bowPixels: -3),
    ])
    func straightensDistortedPage(_ distortion: SyntheticPage.Distortion) throws {
        let image = Self.page.render(distortion)
        let result = Straightener.straighten(image)
        #expect(result.report.action == .straightened)
        #expect(abs(result.report.tiltDegrees - distortion.rotationDegrees) < 0.3)

        let after = PageAnalyzer.analyze(result.image)
        #expect(after.fits.count == Self.expectedStaves)
        #expect(after.maxStaffAngleDegrees < 0.05, "residual angle \(after.maxStaffAngleDegrees)°")
        #expect(after.maxVerticalExcursion < 0.75, "residual excursion \(after.maxVerticalExcursion) px")
    }

    @Test func combinedCorrectionsMatchSequentialApplication() throws {
        let image = Self.page.render(.init(rotationDegrees: 1.2, bowPixels: 4)).grayscale()
        let (c1, _) = Straightener.plan(PageAnalyzer.analyze(image))
        let first = try #require(c1)
        let once = Straightener.apply(first, to: image)
        let (c2, _) = Straightener.plan(PageAnalyzer.analyze(once))
        let second = try #require(c2)
        let sequential = Straightener.apply(second, to: once)
        let combined = Straightener.apply([first, second], to: image)
        // Sequential application blurs twice, so allow small per-pixel differences on average.
        var total = 0
        for (a, b) in zip(sequential.data, combined.data) { total += abs(Int(a) - Int(b)) }
        let meanDiff = Double(total) / Double(combined.data.count)
        #expect(meanDiff < 2.0, "mean difference \(meanDiff)")
    }

    @Test func refinementPassIsUsed() {
        let image = Self.page.render(.init(rotationDegrees: -0.8, splayDegrees: 0.5, bowPixels: 5))
        let result = Straightener.straighten(image)
        #expect(result.report.passes == 2)
        var once = StraightenOptions()
        once.refine = false
        #expect(Straightener.straighten(image, options: once).report.passes == 1)
    }

    @Test func rotateOnlyLeavesSplay() {
        let image = Self.page.render(.init(rotationDegrees: 0.6, splayDegrees: 0.6))
        var options = StraightenOptions()
        options.rotateOnly = true
        let result = Straightener.straighten(image, options: options)
        #expect(result.report.action == .rotatedOnly)
        let after = PageAnalyzer.analyze(result.image)
        // Splay remains: top and bottom staves still tilt in opposite directions.
        #expect(after.maxStaffAngleDegrees > 0.2)
    }

    @Test func blankPageIsUnchanged() {
        let image = Raster(width: 800, height: 1000, channels: 3)
        let result = Straightener.straighten(image)
        #expect(result.report.action == .unchanged)
        #expect(result.image == image)
    }

    @Test func textOnlyPageIsUnchanged() {
        // Rows of glyph-like strokes, no staves.
        var image = Raster(width: 900, height: 1100, channels: 1)
        for row in 0..<30 {
            let y0 = 60 + row * 32
            for gx in stride(from: 60, to: 840, by: 11) where (gx / 11 + row) % 6 != 0 {
                for y in y0..<(y0 + 14) { for x in gx..<(gx + 2) { image.data[y * 900 + x] = 0 } }
                if (gx + row) % 3 == 0 { for x in gx..<(gx + 8) { image.data[(y0 + 7) * 900 + x] = 0 } }
            }
        }
        let result = Straightener.straighten(image)
        #expect(result.report.action == .unchanged)
        #expect(result.image == image)
    }
}

@Suite struct StaffFitTests {
    @Test func recoversExactParabola() throws {
        let slope = 0.012, curv = 3e-6, xRef = 500.0
        let offsets = [100.0, 114, 128, 142, 156]
        let lines = offsets.map { c in
            stride(from: 50.0, through: 950, by: 30).map { x in
                LinePoint(x: x, y: c + slope * (x - xRef) + curv * (x - xRef) * (x - xRef))
            }
        }
        let fit = try #require(StaffFit.fit(lines: lines, xRef: xRef))
        #expect(abs(fit.slope - slope) < 1e-9)
        #expect(abs(fit.curvature - curv) < 1e-12)
        for (a, b) in zip(fit.offsets, offsets) { #expect(abs(a - b) < 1e-6) }
        #expect(fit.rms < 1e-6)
    }

    @Test func rejectsOutliers() throws {
        var lines = (0..<5).map { i in
            stride(from: 0.0, through: 1000, by: 25).map { LinePoint(x: $0, y: 200 + Double(i) * 14) }
        }
        // A beam fragment wrongly attached to line 2.
        for k in 10..<14 { lines[2][k].y += 6 }
        let fit = try #require(StaffFit.fit(lines: lines, xRef: 500))
        #expect(abs(fit.slope) < 1e-6)
        #expect(fit.verticalExcursion < 0.05)
    }
}

@Suite struct PNMTests {
    @Test func roundTrip() throws {
        var r = Raster(width: 3, height: 2, channels: 3)
        r.data = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17]
        #expect(try PNM.decode(PNM.encode(r)) == r)
        let g = Raster(width: 2, height: 2, channels: 1, data: [0, 64, 128, 255])
        #expect(try PNM.decode(PNM.encode(g)) == g)
    }

    @Test func readsBitmap() throws {
        // 10×2 PBM: row 0 = 1000000001, row 1 = 0110000000 (1 = black).
        let bytes = Array("P4\n10 2\n".utf8) + [0b1000_0000, 0b0100_0000, 0b0110_0000, 0b0000_0000]
        let r = try PNM.decode(bytes)
        #expect(r.channels == 1 && r.width == 10 && r.height == 2)
        #expect(r.data == [0, 255, 255, 255, 255, 255, 255, 255, 255, 0,
                           255, 0, 0, 255, 255, 255, 255, 255, 255, 255])
    }

    // MARK: Ink near the edges (page numbers close to the top, sp26 pp. 17, 19, 21, 27)

    /// `image` with black rectangles (x, y, width, height) painted on it.
    static func painted(_ image: Raster, _ boxes: [(Int, Int, Int, Int)]) -> Raster {
        var image = image.grayscale()
        for (x0, y0, bw, bh) in boxes {
            for y in y0..<y0 + bh { for x in x0..<x0 + bw { image.data[y * image.width + x] = 0 } }
        }
        return image
    }

    /// Ink pixels of `image` within `box`.
    static func ink(_ image: Raster, in box: (Int, Int, Int, Int)) -> Int {
        var n = 0
        for y in max(box.1, 0)..<min(box.1 + box.3, image.height) {
            for x in max(box.0, 0)..<min(box.0 + box.2, image.width) where image.data[y * image.width + x] < 128 { n += 1 }
        }
        return n
    }

    @Test(arguments: [-1.2, 1.2])
    func numbersNearTheTopEdgeStayOnThePage(_ degrees: Double) throws {
        // Number-sized marks 4 px below the top edge, in both corners: rotating about the centre
        // lifts one corner by ~11 px, which would push its mark off the page.
        let w = StraightenerTests.page.width
        let marks = [(60, 4, 16, 22), (w - 76, 4, 16, 22)]
        let image = Self.painted(StraightenerTests.page.render(.init(rotationDegrees: degrees)), marks)
        let (corrections, report, _) = Straightener.corrections(for: image)
        #expect(report.action == .straightened)
        #expect((report.inkOffsetY ?? 0) > 0)
        let result = Straightener.apply(corrections, to: image)
        for mark in marks {
            // Where the mark's centre lands, and all of the mark's ink around it.
            let c = Straightener.outputPoint(corrections, x: Double(mark.0) + 8, y: Double(mark.1) + 11)
            #expect(c.y >= 11 - 1.5, "mark centre lands at y \(c.y)")
            let around = (Int(c.x) - 16, Int(c.y) - 20, 32, 40)
            #expect(Self.ink(result, in: around) >= 16 * 22 * 9 / 10)
        }
        // Still level after the move.
        let after = PageAnalyzer.analyze(result)
        #expect(after.maxStaffAngleDegrees < 0.1)
    }

    @Test func pageWithoutEdgeInkIsNotMoved() {
        let report = Straightener.straighten(StraightenerTests.page.render(.init(rotationDegrees: -1.2))).report
        #expect(report.inkOffsetX == nil && report.inkOffsetY == nil)
    }

    @Test func scannerBorderDoesNotMoveThePage() {
        // A dark band along the whole bottom edge is the scanner's, not the music's.
        let w = StraightenerTests.page.width, h = StraightenerTests.page.height
        let image = Self.painted(StraightenerTests.page.render(.init(rotationDegrees: -1.2)), [(0, h - 6, w, 6)])
        let report = Straightener.straighten(image).report
        #expect(report.inkOffsetY == nil)
    }
}
