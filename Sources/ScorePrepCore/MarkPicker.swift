/// Finds the whole mark at a point on the original page, to erase it with one press (Feature J, J2):
/// the ink connected to that point, stopping at the staves.
public final class MarkPicker: Sendable {
    /// Levels darker than the paper that count as ink when nothing darker is at the point: faint
    /// lines the ink threshold misses.
    static let faintContrast = 25
    /// Levels darker than the paper that count as a mark's soft edge.
    static let fringeContrast = 12

    let width: Int
    let height: Int
    private let gray: [UInt8]
    private let inkLevel: Int
    private let faintLevel: Int
    private let fringeLevel: Int
    /// 1 where a staff is: never part of a mark.
    private let staff: [UInt8]
    /// How far a mark's soft edge reaches, in pixels.
    private let fringe: Int

    /// `image` is the original page, with whatever is removed automatically already gone, and `fits`
    /// its staves.
    public init(_ image: Raster, fits: [StaffFit]) {
        let g = image.grayscale()
        width = g.width
        height = g.height
        gray = g.data
        let paper = EdgeArtifacts.medianGray(g)
        // As `Binarizer.inkMask`.
        inkLevel = min(max(Int(Binarizer.otsuThreshold(g)), paper - 55), 215)
        faintLevel = max(inkLevel, paper - Self.faintContrast)
        fringeLevel = max(faintLevel, paper - Self.fringeContrast)
        fringe = max(2, Int((EdgeArtifacts.assumedDPI(width: g.width, height: g.height) * 0.015).rounded()))
        staff = Self.staffMask(g, fits: fits, inkLevel: inkLevel)
    }

    /// The mark at `point`, or the nearest within `tolerance` pixels, as a stroke that erases it;
    /// nil if there is only paper or a staff. What `erased` covers is no longer there, so a mark can
    /// be cut from its neighbor with the brush first.
    public func mark(at point: PagePoint, tolerance: Double = 0, erased: [EraserStroke] = []) -> EraserStroke? {
        let sweep = MarkSweep(remaining(after: erased), from: point, tolerance: tolerance)
        return sweep.stroke
    }

    /// The page's ink outside the staves that `erased` leaves.
    public func remaining(after erased: [EraserStroke]) -> RemainingInk {
        var blocked = staff
        for stroke in erased { Eraser.cover(stroke, width: width, height: height) { blocked[$0] = 1 } }
        return RemainingInk(picker: self, blocked: blocked)
    }

    /// The mark at `point`, whose pixels `ink` then no longer has.
    fileprivate func take(at point: PagePoint, tolerance: Double, faint: Bool, from ink: inout RemainingInk) -> [PixelRun]? {
        guard point.x >= 0, point.y >= 0, point.x < Double(width), point.y < Double(height) else { return nil }
        let px = Int(point.x), py = Int(point.y), level = faint ? faintLevel : inkLevel
        guard staff[py * width + px] == 0,
              let seed = nearest(px, py, tolerance: tolerance, level: level, blocked: ink.blocked) else { return nil }
        let runs = flood(from: seed, level: level, blocked: ink.blocked)
        for run in runs { for x in run.x0..<run.x1 { ink.blocked[run.y * width + x] = 1 } }
        return runs
    }

    /// Whether there is ink within `radius` of `point` that isn't `blocked`.
    fileprivate func hasInk(at point: PagePoint, radius: Double, blocked: [UInt8]) -> Bool {
        guard point.x >= -1000, point.y >= -1000, point.x < Double(width) + 1000, point.y < Double(height) + 1000 else { return false }
        let reach = min(max(radius, 0), 1000)
        let x0 = max(0, Int(point.x - reach)), x1 = min(width - 1, Int(point.x + reach))
        let y0 = max(0, Int(point.y - reach)), y1 = min(height - 1, Int(point.y + reach))
        guard x0 <= x1, y0 <= y1 else { return false }
        for y in y0...y1 {
            for x in x0...x1 where blocked[y * width + x] == 0 && Int(gray[y * width + x]) <= inkLevel {
                // The distance to the pixel's nearest part.
                let dx = max(Double(x) - point.x, 0, point.x - Double(x + 1))
                let dy = max(Double(y) - point.y, 0, point.y - Double(y + 1))
                if dx * dx + dy * dy <= reach * reach { return true }
            }
        }
        return false
    }

    private func nearest(_ px: Int, _ py: Int, tolerance: Double, level: Int, blocked: [UInt8]) -> Int? {
        let reach = Int(min(max(tolerance, 0), 100).rounded(.up))
        var best: (index: Int, d: Int)?
        for y in max(0, py - reach)...min(height - 1, py + reach) {
            for x in max(0, px - reach)...min(width - 1, px + reach) {
                let i = y * width + x, d = (x - px) * (x - px) + (y - py) * (y - py)
                guard Double(d) <= tolerance * tolerance, blocked[i] == 0, Int(gray[i]) <= level else { continue }
                if best.map({ d < $0.d }) ?? true { best = (i, d) }
            }
        }
        return best?.index
    }

    /// The pixels connected to `seed` at `level` (diagonally too), with their soft edge.
    private func flood(from seed: Int, level: Int, blocked: [UInt8]) -> [PixelRun] {
        var inside = [UInt8](repeating: 0, count: width * height)
        var pixels = [seed]
        inside[seed] = 1
        // Adds the free neighbors of `pixels[range]` that `accepts` takes.
        func grow(_ i: Int, _ accepts: (Int) -> Bool) {
            let x = i % width, y = i / width
            for ny in max(0, y - 1)...min(height - 1, y + 1) {
                for nx in max(0, x - 1)...min(width - 1, x + 1) {
                    let n = ny * width + nx
                    if inside[n] == 0, blocked[n] == 0, accepts(n) { inside[n] = 1; pixels.append(n) }
                }
            }
        }
        var next = 0
        while next < pixels.count { grow(pixels[next]) { Int(gray[$0]) <= level }; next += 1 }
        // The soft edge: grayish pixels around it, then one more all round. Never another mark's ink.
        var start = 0
        for step in 0...fringe {
            let end = pixels.count
            for k in start..<end {
                grow(pixels[k]) { Int(gray[$0]) > level && (step == fringe || Int(gray[$0]) <= fringeLevel) }
            }
            // The last step goes round the whole mark, as earlier ones may have stopped short.
            start = step == fringe - 1 ? 0 : end
        }

        var y0 = height, y1 = 0, x0 = width, x1 = 0
        for i in pixels {
            y0 = min(y0, i / width); y1 = max(y1, i / width + 1)
            x0 = min(x0, i % width); x1 = max(x1, i % width + 1)
        }
        var runs: [PixelRun] = []
        for y in y0..<y1 {
            var x = x0
            while x < x1 {
                guard inside[y * width + x] == 1 else { x += 1; continue }
                let from = x
                while x < x1, inside[y * width + x] == 1 { x += 1 }
                runs.append(PixelRun(y: y, x0: from, x1: x))
            }
        }
        return runs
    }

    /// The staves, from just above the top line to just below the bottom one, also where they go on
    /// past the part that was traced.
    private static func staffMask(_ g: Raster, fits: [StaffFit], inkLevel: Int) -> [UInt8] {
        let w = g.width, h = g.height
        var mask = [UInt8](repeating: 0, count: w * h)
        for fit in fits {
            guard let first = fit.offsets.min(), let last = fit.offsets.max(), fit.offsets.count > 1 else { continue }
            let space = (last - first) / Double(fit.offsets.count - 1)
            // With a line missed, it may be the one above or below.
            let margin = max(2, space * 0.2) + (fit.offsets.count < 5 ? space : 0)
            func y(_ offset: Double, _ x: Int) -> Double { offset + fit.extendedShape(at: Double(x), limit: space / 2) }
            func isStaff(_ x: Int) -> Bool {
                let lines = fit.offsets.filter { offset in
                    let c = Int(y(offset, x).rounded())
                    return (c - 2...c + 2).contains { $0 >= 0 && $0 < h && Int(g.data[$0 * w + x]) <= inkLevel }
                }
                return lines.count * 2 > fit.offsets.count
            }
            func end(from start: Int, step: Int) -> Int {
                var x = start, last = start
                while x >= 0, x < w, Double(abs(x - last)) <= space {
                    if isStaff(x) { last = x }
                    x += step
                }
                return last
            }
            let from = end(from: min(max(Int(fit.xMin), 0), w - 1), step: -1)
            let to = end(from: min(max(Int(fit.xMax), 0), w - 1), step: 1)
            guard from <= to else { continue }
            for x in from...to {
                let top = max(0, Int((y(first, x) - margin).rounded(.down)))
                let bottom = min(h - 1, Int((y(last, x) + margin).rounded(.up)))
                guard top <= bottom else { continue }
                for row in top...bottom { mask[row * w + x] = 1 }
            }
        }
        return mask
    }
}

/// The ink left on a page after some erasing, not counting the staves.
public struct RemainingInk: Sendable {
    fileprivate let picker: MarkPicker
    /// 1 where a staff is or something was erased.
    fileprivate var blocked: [UInt8]

    /// Whether any is within `radius` pixels of `point`: a click there is meant for it, rather than
    /// for what was erased beside it.
    public func hasInk(at point: PagePoint, radius: Double) -> Bool {
        picker.hasInk(at: point, radius: radius, blocked: blocked)
    }
}

/// Collects every mark the pointer touches while the mouse is down, to erase them together.
public final class MarkSweep {
    private var ink: RemainingInk
    private let tolerance: Double
    private var last: PagePoint
    /// Whether the sweep began on a faint mark; only then does it take others as faint, or it would
    /// pick up the scan's noise along the way.
    private var isFaint = false
    private var runs: [PixelRun] = []

    /// Starts at `point`, taking marks within `tolerance` pixels of the pointer. A faint mark is
    /// taken only if `allowsFaint`.
    public init(_ ink: RemainingInk, from point: PagePoint, tolerance: Double, allowsFaint: Bool = true) {
        self.ink = ink
        self.tolerance = tolerance
        last = point
        if !take(at: point), allowsFaint {
            isFaint = true
            if !take(at: point) { isFaint = false }
        }
    }

    /// Everything collected so far, as one stroke; nil if nothing was touched.
    public var stroke: EraserStroke? { runs.isEmpty ? nil : EraserStroke(runs: runs) }

    /// Moves on to `point` in a straight line. Returns whether any mark was added.
    @discardableResult
    public func move(to point: PagePoint) -> Bool {
        let dx = point.x - last.x, dy = point.y - last.y, length = (dx * dx + dy * dy).squareRoot()
        guard length > 0, length < 1e5 else { return false }
        // Close enough together that nothing on the way is missed.
        let steps = Int((length / max(1, tolerance)).rounded(.up))
        var added = false
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            if take(at: PagePoint(x: last.x + t * dx, y: last.y + t * dy)) { added = true }
        }
        last = point
        return added
    }

    private func take(at point: PagePoint) -> Bool {
        guard let new = ink.picker.take(at: point, tolerance: tolerance, faint: isFaint, from: &ink) else { return false }
        runs += new
        return true
    }
}
