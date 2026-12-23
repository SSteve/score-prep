import Foundation

public struct StraightenOptions: Sendable, Equatable {
    /// Only rotate; never apply the residual warp.
    public var rotateOnly = false
    /// Pages tilted more than this are left unchanged and flagged.
    public var maxRotationDegrees = 10.0
    /// If the residual warp would move any traced part of a staff by more than this many
    /// staff spaces, fall back to rotation only. Strongly splayed pages need ~1.5.
    public var maxWarpStaffSpaces = 3.0
    /// Staves whose fit residual exceeds this (pixels) are ignored as unreliable.
    public var maxStaffRMS = 1.5
    /// Re-analyze the straightened page and refine the correction. Staves that could not be
    /// traced on the original (bowed staves with dense beaming) are usually found once the
    /// page is nearly level. Both corrections are combined, so the scan is resampled once.
    public var refine = true

    public init() {}
}

public enum PageAction: String, Sendable, Codable {
    case straightened
    case rotatedOnly = "rotated-only"
    case unchanged
}

/// What was done to a page, and why.
public struct PageReport: Sendable, Codable, Equatable {
    public var action: PageAction
    public var reason: String?
    public var metrics: StaffMetrics?
    public var staffCount: Int
    /// Measured tilt of the staff lines before correction (degrees, positive = descending to the right).
    public var tiltDegrees: Double
    /// Largest vertical shift applied by the residual warp, in pixels.
    public var maxWarpPixels: Double
    /// Worst per-staff fit residual, in pixels.
    public var maxFitRMS: Double
    /// Number of correction passes combined (1, or 2 when refinement was used).
    public var passes: Int = 1
    /// Whole pixels the result was moved right and down so that ink near the edges (page
    /// numbers in the corners) isn't pushed off the page by the rotation; nil if not moved.
    public var inkOffsetX: Int?
    public var inkOffsetY: Int?

    public var summary: String {
        var s: String
        switch action {
        case .straightened:
            s = String(format: "straightened: tilt %+.2f°, warp up to %.1f px, %d staves",
                       tiltDegrees, maxWarpPixels, staffCount)
        case .rotatedOnly:
            s = String(format: "rotated only: tilt %+.2f°, %d staves", tiltDegrees, staffCount)
        case .unchanged:
            s = "unchanged"
        }
        if inkOffsetX != nil || inkOffsetY != nil {
            s += String(format: ", moved %+d, %+d px to keep ink on the page", inkOffsetX ?? 0, inkOffsetY ?? 0)
        }
        if let reason { s += " (\(reason))" }
        return s
    }
}

/// A vertical band of output rows in which one staff's warp applies unchanged.
public struct WarpBand: Sendable, Equatable {
    public var top: Double
    public var bottom: Double
    /// Vertical displacement per output column: source y = output y + shift[x] − snap(y).
    public var shift: [Float]
    /// Output rows on which this staff's line centers land (whole numbers), top to bottom.
    public var lineRows: [Double] = []
    /// Per-line snap offsets: how far each line was moved to land on its whole row.
    public var lineSnaps: [Double] = []

    /// Snap offset at output row `y`: interpolated between the lines, constant outside them.
    func snap(at y: Double) -> Double {
        guard let firstRow = lineRows.first, let lastRow = lineRows.last else { return 0 }
        if y <= firstRow { return lineSnaps.first! }
        if y >= lastRow { return lineSnaps.last! }
        for i in 1..<lineRows.count where y <= lineRows[i] {
            let t = (y - lineRows[i - 1]) / max(lineRows[i] - lineRows[i - 1], 1e-6)
            return lineSnaps[i - 1] * (1 - t) + lineSnaps[i] * t
        }
        return lineSnaps.last!
    }
    var topSnap: Double { lineSnaps.first ?? 0 }
    var bottomSnap: Double { lineSnaps.last ?? 0 }
}

/// The geometric correction for a page: a rotation about the page center followed by
/// a smooth vertical warp in the rotated frame, then a move by whole pixels.
public struct Correction: Sendable, Equatable {
    public var width: Int
    public var height: Int
    /// Tilt of the source lines (radians). The output is the source rotated by −rotation.
    public var rotation: Double
    /// Bands sorted top to bottom. Empty means rotation only.
    public var bands: [WarpBand]
    /// Whole pixels the result is moved right and down after rotating and warping. Whole
    /// pixels, so staff lines stay on whole rows.
    public var offsetX = 0
    public var offsetY = 0

    /// Vertical displacement for output row `y`, written into `row` (count == width).
    func displacement(forRow y: Double, into row: inout [Float]) {
        guard let first = bands.first, let last = bands.last else {
            for i in row.indices { row[i] = 0 }
            return
        }
        func fill(_ band: WarpBand, snap: Double) {
            let s = Float(snap)
            for x in row.indices { row[x] = band.shift[x] - s }
        }
        if y <= first.top { fill(first, snap: first.topSnap); return }
        if y >= last.bottom { fill(last, snap: last.bottomSnap); return }
        for (i, band) in bands.enumerated() {
            if y <= band.bottom {
                if y >= band.top { fill(band, snap: band.snap(at: y)); return }
                // Between the previous band and this one: blend linearly.
                let prev = bands[i - 1]
                let t = (y - prev.bottom) / max(band.top - prev.bottom, 1e-6)
                let snap = Float(prev.bottomSnap * (1 - t) + band.topSnap * t)
                let tf = Float(t)
                for x in row.indices { row[x] = prev.shift[x] * (1 - tf) + band.shift[x] * tf - snap }
                return
            }
        }
        fill(last, snap: last.bottomSnap)
    }
}

extension Correction {
    /// Vertical displacement at an arbitrary output point (x may be fractional).
    func verticalShift(x: Double, y: Double) -> Double {
        guard let first = bands.first, let last = bands.last else { return 0 }
        func shift(_ band: WarpBand) -> Double {
            let xc = min(max(x, 0), Double(width - 1))
            let i = Int(xc), f = xc - Double(i)
            let a = Double(band.shift[i]), b = Double(band.shift[min(i + 1, width - 1)])
            return a + (b - a) * f
        }
        if y <= first.top { return shift(first) - first.topSnap }
        if y >= last.bottom { return shift(last) - last.bottomSnap }
        // Binary search for the first band whose bottom is at or below y.
        var lo = 0, hi = bands.count - 1
        while lo < hi { let mid = (lo + hi) / 2; if bands[mid].bottom < y { lo = mid + 1 } else { hi = mid } }
        let band = bands[lo]
        if y >= band.top { return shift(band) - band.snap(at: y) }
        let prev = bands[lo - 1]
        let t = (y - prev.bottom) / max(band.top - prev.bottom, 1e-6)
        return shift(prev) * (1 - t) + shift(band) * t - (prev.bottomSnap * (1 - t) + band.topSnap * t)
    }

    /// Maps an output point to the corresponding point of this correction's input.
    func sourcePoint(x: Double, y: Double) -> (x: Double, y: Double) {
        let x = x - Double(offsetX), y = y - Double(offsetY)
        let cx = Double(width) / 2, cy = Double(height) / 2
        let qx = x - cx, qy = y + verticalShift(x: x, y: y) - cy
        let c = cos(rotation), s = sin(rotation)
        return (c * qx - s * qy + cx, s * qx + c * qy + cy)
    }
}

public enum Straightener {
    /// Analyses `image` and returns the corrected image with a report.
    public static func straighten(_ image: Raster, options: StraightenOptions = .init())
        -> (image: Raster, report: PageReport, analysis: PageAnalysis)
    {
        let (corrections, report, analysis) = corrections(for: image, options: options)
        return (corrections.isEmpty ? image : apply(corrections, to: image), report, analysis)
    }

    /// Analyses `image` and works out its corrections without applying them, so other changes
    /// (page numbers) can be made to the page first. Empty when the page is left as it is.
    /// `apply(corrections, to: image)` gives what `straighten` returns.
    ///
    /// `edgeInk` is the ink to keep on the page when the result is moved (`inkOffset`); by
    /// default the image's own. A page-number change passes the page as it will be: old numbers
    /// whited out, the new number's box filled.
    ///
    /// `analysis` is `PageAnalyzer.analyze(image)` if the caller already has it (the edge-artifact
    /// search needs it first).
    public static func corrections(for image: Raster, options: StraightenOptions = .init(), edgeInk: BitMask? = nil,
                                   analysis known: PageAnalysis? = nil)
        -> (corrections: [Correction], report: PageReport, analysis: PageAnalysis)
    {
        let analysis = known ?? PageAnalyzer.analyze(image)
        let (correction, report) = plan(analysis, options: options)
        guard let correction else { return ([], report, analysis) }
        // Last: move the result so ink near the edges stays on the page.
        func finished(_ corrections: [Correction], _ report: PageReport)
            -> (corrections: [Correction], report: PageReport, analysis: PageAnalysis)
        {
            let offset = inkOffset(corrections, ink: edgeInk ?? Binarizer.inkMask(image))
            guard offset != (0, 0) else { return (corrections, report, analysis) }
            var corrections = corrections, report = report
            corrections[corrections.count - 1].offsetX = offset.x
            corrections[corrections.count - 1].offsetY = offset.y
            report.inkOffsetX = offset.x == 0 ? nil : offset.x
            report.inkOffsetY = offset.y == 0 ? nil : offset.y
            return (corrections, report, analysis)
        }
        guard options.refine, !options.rotateOnly, report.action == .straightened else {
            return finished([correction], report)
        }

        // Second pass on a gray preview of the first result.
        let preview = apply([correction], to: image.grayscale())
        let second = PageAnalyzer.analyze(preview)
        var refineOptions = options
        refineOptions.refine = false
        let (refinement, report2) = plan(second, options: refineOptions)
        // The refinement is a small residual correction. A staff the second pass misses keeps
        // its first-pass correction and takes its neighbors' residual, so it need not find
        // every staff, just enough to be trustworthy.
        guard let refinement, report2.action == .straightened,
              2 * report2.staffCount >= report.staffCount
        else {
            return finished([correction], report)
        }
        var combined = report
        combined.passes = 2
        combined.staffCount = max(report.staffCount, report2.staffCount)
        combined.tiltDegrees = report.tiltDegrees + report2.tiltDegrees
        combined.maxWarpPixels = max(report.maxWarpPixels, report2.maxWarpPixels)
        combined.maxFitRMS = report2.maxFitRMS
        return finished([correction, refinement], combined)
    }

    /// How far to move the result of `corrections` (whole pixels, right and down) so that the
    /// least ink of the original lands off the page; (0, 0) when nothing is lost anyway. Rotating
    /// about the center lifts one top corner and lowers the other, by up to 17 px for 1.2° on a
    /// letter page at 200 dpi, which pushed page numbers printed close to the top edge off the
    /// page (sp26 pp. 17, 19, 21, 27). Each axis is chosen on its own; ties go to the smaller move.
    ///
    /// Only ink near the edges can be lost. Long thin shapes (more than a tenth of the page long,
    /// less than a fiftieth thick) are the scanner's or the paper's edge, or a ruled line, not
    /// content; neither they nor specks count, so they can't outweigh a page number. Shapes are
    /// followed beyond the edge zone, so a staff near the edge (lines joined by barlines) is
    /// whole, not a thin line. Shapes under 30 px of ink are specks. Nor do slivers along an edge and within 1% of the page from it
    /// (four times longer than thick): pieces of the paper's edge, often broken into dashes. A page
    /// number cut by the scanner's edge (sp26 p. 17) is about as tall as wide, so it still counts.
    /// Before these were left out, the paper's edge moved pages by up to 44 px for nothing: a
    /// tilted shadow along the bottom of sp25-2 p. 20, a 70 px piece in a corner of fa25 p. 137,
    /// a dashed line down the left of fa25 p. 9 (a single 10 px dash of it moved the page 25 px).
    static func inkOffset(_ corrections: [Correction], ink: BitMask) -> (x: Int, y: Int) {
        let w = ink.width, h = ink.height
        guard !corrections.isEmpty, w > 8, h > 8 else { return (0, 0) }

        // How far any point near the edges moves: sample the border.
        var maxMove = 0.0
        for i in 0...16 {
            let fx = Double(w - 1) * Double(i) / 16, fy = Double(h - 1) * Double(i) / 16
            for p in [(fx, 0.0), (fx, Double(h - 1)), (0.0, fy), (Double(w - 1), fy)] {
                let q = outputPoint(corrections, x: p.0, y: p.1)
                maxMove = max(maxMove, abs(q.x - p.0), abs(q.y - p.1))
            }
        }
        guard maxMove >= 0.5 else { return (0, 0) }
        let zone = min(Int(maxMove.rounded(.up)) + 2, min(w, h) / 4)
        func inZone(_ x: Int, _ y: Int) -> Bool {
            x < zone || y < zone || x >= w - zone || y >= h - zone
        }

        // Ink shapes reaching into the zone, followed in full; keep those that are content.
        var keep = [Bool](repeating: false, count: w * h)
        var seen = [Bool](repeating: false, count: w * h)
        var stack: [Int] = [], members: [Int] = []
        let speck = 30
        for y0 in 0..<h {
            for x0 in 0..<w where inZone(x0, y0) {
                let start = y0 * w + x0
                guard ink.bits[start] != 0, !seen[start] else { continue }
                seen[start] = true
                stack = [start]
                members.removeAll(keepingCapacity: true)
                var minX = x0, maxX = x0, minY = y0, maxY = y0, count = 0
                while let i = stack.popLast() {
                    count += 1
                    let x = i % w, y = i / w
                    if inZone(x, y) { members.append(i) }
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                    for ny in max(y - 1, 0)...min(y + 1, h - 1) {
                        for nx in max(x - 1, 0)...min(x + 1, w - 1) {
                            let j = ny * w + nx
                            if ink.bits[j] != 0, !seen[j] { seen[j] = true; stack.append(j) }
                        }
                    }
                }
                let long = maxX - minX + 1, tall = maxY - minY + 1
                let thinLine = (10 * long > w && 50 * tall < h) || (10 * tall > h && 50 * long < w)
                // A sliver along an edge and close to it: a piece of the paper's edge.
                let nearX = max(4, w / 100), nearY = max(4, h / 100)
                let sliver = ((minY < nearY || maxY >= h - nearY) && long >= 4 * tall)
                    || ((minX < nearX || maxX >= w - nearX) && tall >= 4 * long)
                if count >= speck, !thinLine, !sliver {
                    for i in members { keep[i] = true }
                }
            }
        }

        // Where each 2 × 2 cell of content ink lands.
        var xs: [Double] = [], ys: [Double] = []
        let cell = 2
        for cy in stride(from: 0, to: h, by: cell) {
            for cx in stride(from: 0, to: w, by: cell) where inZone(cx, cy) || inZone(min(cx + cell - 1, w - 1), min(cy + cell - 1, h - 1)) {
                var any = false
                for y in cy..<min(cy + cell, h) { for x in cx..<min(cx + cell, w) where keep[y * w + x] { any = true } }
                guard any else { continue }
                let q = outputPoint(corrections, x: Double(cx) + Double(cell - 1) / 2, y: Double(cy) + Double(cell - 1) / 2)
                xs.append(q.x)
                ys.append(q.y)
            }
        }

        /// The move along one axis that loses the fewest cells off either end, if it saves at
        /// least `minSaved` cells (about 32 px of ink; a digit at 200 dpi has ~150).
        let minSaved = 8
        func best(_ positions: [Double], length: Int) -> Int {
            func lost(_ d: Int) -> Int {
                positions.reduce(0) { n, p in
                    let q = p + Double(d)
                    return n + (q < -0.5 || q > Double(length) - 0.5 ? 1 : 0)
                }
            }
            let lostUnmoved = lost(0)
            var bestMove = 0, bestLost = lostUnmoved
            guard bestLost > 0 else { return 0 }
            for m in 1...zone {
                for d in [m, -m] {
                    let n = lost(d)
                    if n < bestLost { bestLost = n; bestMove = d }
                }
            }
            // Not worth moving the page for a few dots.
            if lostUnmoved - bestLost < minSaved { return 0 }
            return bestMove
        }
        return (best(xs, length: w), best(ys, length: h))
    }

    /// Where a point of the original image ends up after `corrections` (the inverse of the
    /// resampling map, found by fixed-point iteration; the map is close to the identity).
    public static func outputPoint(_ corrections: [Correction], x: Double, y: Double) -> (x: Double, y: Double) {
        guard !corrections.isEmpty else { return (x, y) }
        var p = (x: x, y: y)
        for _ in 0..<20 {
            let s = originalPoint(corrections, x: p.x, y: p.y)
            let dx = x - s.x, dy = y - s.y
            p = (p.x + dx, p.y + dy)
            if abs(dx) < 0.01 && abs(dy) < 0.01 { break }
        }
        return p
    }

    /// The point of the original image that ends up at (x, y) after `corrections`.
    public static func originalPoint(_ corrections: [Correction], x: Double, y: Double) -> (x: Double, y: Double) {
        var q = (x: x, y: y)
        for c in corrections.reversed() { q = c.sourcePoint(x: q.x, y: q.y) }
        return q
    }

    /// Works out the correction for an analyzed page, or nil if the page should be left alone.
    public static func plan(_ analysis: PageAnalysis, options: StraightenOptions = .init())
        -> (Correction?, PageReport)
    {
        var report = PageReport(action: .unchanged, reason: nil, metrics: analysis.metrics,
                                staffCount: 0, tiltDegrees: 0, maxWarpPixels: 0, maxFitRMS: 0)
        guard let metrics = analysis.metrics else {
            report.reason = "no staff lines found"
            return (nil, report)
        }
        let usable = zip(analysis.staves, analysis.fits).filter { $0.1.rms <= options.maxStaffRMS }
        report.staffCount = usable.count
        report.maxFitRMS = analysis.fits.map(\.rms).max() ?? 0
        guard !usable.isEmpty else {
            report.reason = analysis.staves.isEmpty ? "no staves found" : "staff fits unreliable"
            return (nil, report)
        }

        let w = analysis.width, h = analysis.height
        let cx = Double(w) / 2, cy = Double(h) / 2

        // Global rotation: median staff angle at the page center.
        let angles = usable.map { $0.1.angle(at: cx) }.sorted()
        let theta = angles[angles.count / 2]
        report.tiltDegrees = theta * 180 / .pi
        guard abs(report.tiltDegrees) <= options.maxRotationDegrees else {
            report.reason = String(format: "tilt %.1f° exceeds limit", report.tiltDegrees)
            return (nil, report)
        }

        var correction = Correction(width: w, height: h, rotation: theta, bands: [])
        report.action = .rotatedOnly
        if options.rotateOnly {
            report.reason = "rotate-only requested"
            return (correction, report)
        }

        // Re-fit every staff in the rotated (leveled) frame.
        let cosT = cos(theta), sinT = sin(theta)
        func toRotated(_ p: LinePoint) -> LinePoint {
            let dx = p.x - cx, dy = p.y - cy
            return LinePoint(x: cosT * dx + sinT * dy + cx, y: -sinT * dx + cosT * dy + cy)
        }
        let d = Double(metrics.staffSpace)
        var staffBands: [WarpBand] = []
        var maxWarp = 0.0
        for (staff, _) in usable {
            let rotatedLines = staff.lines.map { $0.map(toRotated) }
            guard let fit = StaffFit.fit(lines: rotatedLines, xRef: cx) else { continue }
            let xAnchor = min(max(cx, fit.xMin), fit.xMax)
            let f0 = fit.shape(at: xAnchor)
            var shift = [Float](repeating: 0, count: w)
            for x in 0..<w {
                let g = fit.extendedShape(at: Double(x), limit: d / 2) - f0
                shift[x] = Float(g)
                if Double(x) >= fit.xMin && Double(x) <= fit.xMax { maxWarp = max(maxWarp, abs(g)) }
            }
            // Land every line center exactly on a pixel row: a line between two rows would be
            // spread over both at half strength, and thin, faint lines would fade.
            let targets = fit.offsets.map { $0 + f0 }
            let rows = targets.map { $0.rounded() }
            staffBands.append(WarpBand(top: targets.first! - d,
                                       bottom: targets.last! + d,
                                       shift: shift,
                                       lineRows: rows,
                                       lineSnaps: zip(rows, targets).map { $0 - $1 }))
        }
        report.maxWarpPixels = maxWarp
        if maxWarp > options.maxWarpStaffSpaces * d {
            report.reason = String(format: "warp of %.1f px looks implausible", maxWarp)
            return (correction, report)
        }
        if staffBands.isEmpty { return (correction, report) }

        // Sort bands and split any overlap between neighbors at the midpoint.
        staffBands.sort { $0.top < $1.top }
        for i in 1..<max(staffBands.count, 1) where staffBands[i - 1].bottom > staffBands[i].top {
            let mid = (staffBands[i - 1].bottom + staffBands[i].top) / 2
            staffBands[i - 1].bottom = mid
            staffBands[i].top = mid
        }
        correction.bands = staffBands
        report.action = .straightened
        return (correction, report)
    }

    /// Resamples `image` through `correction` (bilinear, white outside the source).
    public static func apply(_ correction: Correction, to image: Raster) -> Raster {
        apply([correction], to: image)
    }

    /// Resamples `image` through a chain of corrections in one step: `corrections[0]` applies to
    /// the original image, `corrections[1]` to its result, and so on.
    public static func apply(_ corrections: [Correction], to image: Raster) -> Raster {
        guard let correction = corrections.last else { return image }
        let earlier = Array(corrections.dropLast().reversed())
        let w = image.width, h = image.height, ch = image.channels
        precondition(corrections.allSatisfy { $0.width == w && $0.height == h })
        var out = [UInt8](repeating: 255, count: w * h * ch)
        let cx = Double(w) / 2, cy = Double(h) / 2
        let cosT = cos(correction.rotation), sinT = sin(correction.rotation)
        let chunk = 32
        let chunks = (h + chunk - 1) / chunk

        image.data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                // Each chunk writes a disjoint range of rows, so sharing the buffers is safe.
                let srcRef = UncheckedSendable(src)
                let dstRef = UncheckedSendable(dst.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: chunks) { c in
                    let src = srcRef.value, dstBase = dstRef.value
                    var shift = [Float](repeating: 0, count: w)
                    let y0 = c * chunk, y1 = min(h, y0 + chunk)
                    let ox = correction.offsetX, oy = correction.offsetY
                    for y in y0..<y1 {
                        // Output → before the move → leveled frame (vertical warp) → source (rotation).
                        let ry = y - oy
                        correction.displacement(forRow: Double(ry), into: &shift)
                        for x in 0..<w {
                            let rx = x - ox
                            let qx = Double(rx) - cx
                            let qy = Double(ry) + Double(shift[min(max(rx, 0), w - 1)]) - cy
                            var sx = cosT * qx - sinT * qy + cx
                            var sy = sinT * qx + cosT * qy + cy
                            for c in earlier { (sx, sy) = c.sourcePoint(x: sx, y: sy) }
                            let o = (y * w + x) * ch
                            sampleBilinear(src, w, h, ch, sx, sy, dstBase + o)
                        }
                    }
                }
            }
        }
        return Raster(width: w, height: h, channels: ch, data: out)
    }

    @inline(__always)
    static func sampleBilinear(_ src: UnsafeBufferPointer<UInt8>, _ w: Int, _ h: Int, _ ch: Int,
                               _ x: Double, _ y: Double, _ dst: UnsafeMutablePointer<UInt8>) {
        let fx = x.rounded(.down), fy = y.rounded(.down)
        let x0 = Int(fx), y0 = Int(fy)
        if x0 < -1 || y0 < -1 || x0 >= w || y0 >= h { return } // stays white
        let ax = x - fx, ay = y - fy
        let w00 = (1 - ax) * (1 - ay), w10 = ax * (1 - ay), w01 = (1 - ax) * ay, w11 = ax * ay
        for k in 0..<ch {
            @inline(__always) func px(_ xi: Int, _ yi: Int) -> Double {
                (xi < 0 || yi < 0 || xi >= w || yi >= h) ? 255 : Double(src[(yi * w + xi) * ch + k])
            }
            let v = px(x0, y0) * w00 + px(x0 + 1, y0) * w10 + px(x0, y0 + 1) * w01 + px(x0 + 1, y0 + 1) * w11
            dst[k] = UInt8(max(0, min(255, v.rounded())))
        }
    }
}

/// Wraps a value (here, raw buffer pointers) for use across concurrent workers
/// that touch disjoint memory.
struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
