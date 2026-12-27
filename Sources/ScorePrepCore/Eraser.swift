/// A point on a page, in the scan's own pixels.
public struct PagePoint: Sendable, Codable, Equatable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// One stroke of the eraser (Feature J): a round brush drawn along `points`, or a whole mark
/// (`runs`, from `MarkPicker`), on the original page, so it stays on what it erased if the
/// straightening changes.
public struct EraserStroke: Sendable, Codable, Equatable, Hashable {
    public var points: [PagePoint]
    /// Half the brush's width, in pixels.
    public var radius: Double
    /// The pixels of a mark erased whole, row by row; empty for a brush stroke.
    public var runs: [PixelRun] = []

    public init(points: [PagePoint], radius: Double) {
        self.points = points
        self.radius = radius
    }

    /// Erases a whole mark.
    public init(runs: [PixelRun]) {
        points = []
        radius = 0
        self.runs = runs
    }

    private enum CodingKeys: String, CodingKey { case points, radius, runs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        points = try c.decode([PagePoint].self, forKey: .points)
        radius = try c.decode(Double.self, forKey: .radius)
        guard let text = try c.decodeIfPresent(String.self, forKey: .runs) else { return }
        runs = try text.split(separator: ";").map { run in
            let n = run.split(separator: " ").compactMap { Int($0) }
            guard n.count == 3, n[1] < n[2] else {
                throw DecodingError.dataCorruptedError(forKey: .runs, in: c, debugDescription: "Not a run of pixels: \(run)")
            }
            return PixelRun(y: n[0], x0: n[1], x1: n[2])
        }
    }

    /// Runs are saved as text ("y x0 x1;…"): a mark can have hundreds, and the project file is
    /// written with one value per line.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(points, forKey: .points)
        try c.encode(radius, forKey: .radius)
        if !runs.isEmpty {
            try c.encode(runs.map { "\($0.y) \($0.x0) \($0.x1)" }.joined(separator: ";"), forKey: .runs)
        }
    }

    /// The area the stroke covers; nil if it covers nothing.
    public var box: PixelRect? {
        if let first = runs.first {
            var x0 = first.x0, x1 = first.x1, y0 = first.y, y1 = first.y
            for run in runs {
                x0 = min(x0, run.x0); x1 = max(x1, run.x1)
                y0 = min(y0, run.y); y1 = max(y1, run.y)
            }
            return PixelRect(x: Double(x0), y: Double(y0), width: Double(x1 - x0), height: Double(y1 - y0 + 1))
        }
        guard let first = points.first else { return nil }
        var x0 = first.x, x1 = first.x, y0 = first.y, y1 = first.y
        for p in points {
            x0 = min(x0, p.x); x1 = max(x1, p.x)
            y0 = min(y0, p.y); y1 = max(y1, p.y)
        }
        return PixelRect(x: x0 - radius, y: y0 - radius, width: x1 - x0 + 2 * radius, height: y1 - y0 + 2 * radius)
    }

    /// Whether `p` is under the stroke, or within `tolerance` pixels of it.
    public func contains(_ p: PagePoint, tolerance: Double = 0) -> Bool {
        if !runs.isEmpty {
            return runs.contains { run in
                let dx = max(Double(run.x0) - p.x, 0, p.x - Double(run.x1))
                let dy = max(Double(run.y) - p.y, 0, p.y - Double(run.y + 1))
                return dx * dx + dy * dy <= tolerance * tolerance
            }
        }
        let reach = radius + tolerance
        return points.indices.contains { i in
            guard i > 0 || points.count == 1 else { return false }
            let a = points[max(0, i - 1)], b = points[i]
            let dx = b.x - a.x, dy = b.y - a.y, length2 = dx * dx + dy * dy
            let t = length2 > 0 ? min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / length2, 0), 1) : 0
            let ex = p.x - a.x - t * dx, ey = p.y - a.y - t * dy
            return ex * ex + ey * ey <= reach * reach
        }
    }
}

/// Erases by hand: everything under a stroke becomes paper.
public enum Eraser {
    /// How far outside a stroke the paper's color is sampled, in pixels.
    static let ring = 4.0
    /// A stroke's surroundings darker than the page's paper by more than this are a shadow or
    /// ink, not paper; the page's paper is used instead.
    static let maxPaperContrast = 40
    /// JPEG compression leaves faint noise around ink, which shows once the ink is gone. Around a
    /// whole mark, pixels up to this far away and at most this much darker than the paper are
    /// cleaned too, except this close to anything darker (other ink and its soft edge).
    static let noiseReach = 8
    static let noiseContrast = 30
    static let noiseClearance = 2

    /// The stroke a click at `point` selects, as an index into `strokes` (later ones lie on top): the
    /// topmost there or, if `selected` is also there, the next one below it, starting again from the
    /// top after the lowest. Nil if there is none.
    public static func stroke(at point: PagePoint, in strokes: [EraserStroke], tolerance: Double = 0,
                              selected: Int? = nil) -> Int? {
        let hits = strokes.indices.reversed().filter { strokes[$0].contains(point, tolerance: tolerance) }
        guard let selected, let i = hits.firstIndex(of: selected) else { return hits.first }
        return hits[(i + 1) % hits.count]
    }

    /// Fills `strokes`, in order, on `image` (the original page) with the paper color around each.
    /// Returns whether any pixel changed.
    @discardableResult
    public static func whiteOut(_ strokes: [EraserStroke], in image: inout Raster) -> Bool {
        guard !strokes.isEmpty else { return false }
        let pagePaper = EdgeArtifacts.paperColor(of: image)
        var changed = false
        for stroke in strokes where fill(stroke, pagePaper: pagePaper, in: &image) { changed = true }
        return changed
    }

    /// The pixels a stroke covers (`inside`) and those just around it (`around`), in the part of
    /// the page from (`x0`, `y0`), `width` pixels wide.
    private struct Coverage {
        var x0: Int
        var y0: Int
        var width: Int
        var inside: [Bool]
        var around: [Bool]
    }

    /// Calls `body` with the index (row by row) of every pixel under `stroke` on a page of this size.
    static func cover(_ stroke: EraserStroke, width: Int, height: Int, _ body: (Int) -> Void) {
        guard let area = coverage(of: stroke, width: width, height: height) else { return }
        for k in area.inside.indices where area.inside[k] {
            body((area.y0 + k / area.width) * width + area.x0 + k % area.width)
        }
    }

    private static func coverage(of stroke: EraserStroke, width: Int, height: Int) -> Coverage? {
        guard stroke.radius > 0 || !stroke.runs.isEmpty, let box = stroke.box else { return nil }
        let w = Double(width), h = Double(height)
        // Clamped before converting: a stroke may run off the page.
        func column(_ x: Double) -> Int { Int(min(max(x, 0), w)) }
        func row(_ y: Double) -> Int { Int(min(max(y, 0), h)) }
        let x0 = column(box.x - ring), x1 = column((box.maxX + ring).rounded(.up))
        let y0 = row(box.y - ring), y1 = row((box.maxY + ring).rounded(.up))
        guard x0 < x1, y0 < y1 else { return nil }

        let gw = x1 - x0
        if !stroke.runs.isEmpty {
            var area = Coverage(x0: x0, y0: y0, width: gw, inside: [Bool](repeating: false, count: gw * (y1 - y0)),
                                around: [Bool](repeating: false, count: gw * (y1 - y0)))
            let pad = Int(ring)
            for run in stroke.runs {
                for y in max(y0, run.y - pad)..<max(y0, run.y - pad, min(y1, run.y + pad + 1)) {
                    for x in max(x0, run.x0 - pad)..<max(x0, run.x0 - pad, min(x1, run.x1 + pad)) {
                        area.around[(y - y0) * gw + x - x0] = true
                    }
                }
            }
            for run in stroke.runs where run.y >= y0 && run.y < y1 {
                for x in max(x0, run.x0)..<max(x0, run.x0, min(x1, run.x1)) {
                    let k = (run.y - y0) * gw + x - x0
                    area.inside[k] = true
                    area.around[k] = false
                }
            }
            return area
        }

        // Each pixel's squared distance to the stroke's path.
        var distance = [Float](repeating: .infinity, count: gw * (y1 - y0))
        let reach = stroke.radius + ring
        for i in stroke.points.indices where i > 0 || stroke.points.count == 1 {
            let a = stroke.points[max(0, i - 1)], b = stroke.points[i]
            let dx = b.x - a.x, dy = b.y - a.y
            let length2 = dx * dx + dy * dy
            let sx0 = max(x0, column(min(a.x, b.x) - reach)), sx1 = min(x1, column((max(a.x, b.x) + reach).rounded(.up)))
            let sy0 = max(y0, row(min(a.y, b.y) - reach)), sy1 = min(y1, row((max(a.y, b.y) + reach).rounded(.up)))
            guard sx0 < sx1, sy0 < sy1 else { continue }
            for y in sy0..<sy1 {
                for x in sx0..<sx1 {
                    let px = Double(x) + 0.5 - a.x, py = Double(y) + 0.5 - a.y
                    let t = length2 > 0 ? min(max((px * dx + py * dy) / length2, 0), 1) : 0
                    let ex = px - t * dx, ey = py - t * dy
                    let d = Float(ex * ex + ey * ey), k = (y - y0) * gw + x - x0
                    if d < distance[k] { distance[k] = d }
                }
            }
        }

        let inside = Float(stroke.radius * stroke.radius), outside = Float(reach * reach)
        return Coverage(x0: x0, y0: y0, width: gw, inside: distance.map { $0 <= inside },
                        around: distance.map { $0 > inside && $0 <= outside })
    }

    private static func fill(_ stroke: EraserStroke, pagePaper: [UInt8], in image: inout Raster) -> Bool {
        guard let area = coverage(of: stroke, width: image.width, height: image.height) else { return false }
        let x0 = area.x0, y0 = area.y0, gw = area.width
        let ch = image.channels
        var histograms = [[Int]](repeating: [Int](repeating: 0, count: 256), count: ch)
        for k in area.around.indices where area.around[k] {
            let i = ((y0 + k / gw) * image.width + x0 + k % gw) * ch
            for c in 0..<ch { histograms[c][Int(image.data[i + c])] += 1 }
        }
        let color = paper(histograms, pagePaper: pagePaper)
        var changed = false
        for k in area.inside.indices where area.inside[k] {
            let i = ((y0 + k / gw) * image.width + x0 + k % gw) * ch
            for c in 0..<ch where image.data[i + c] != color[c] {
                image.data[i + c] = color[c]
                changed = true
            }
        }
        if !stroke.runs.isEmpty, cleanNoise(around: stroke.runs, color: color, in: &image) { changed = true }
        return changed
    }

    private static func cleanNoise(around runs: [PixelRun], color: [UInt8], in image: inout Raster) -> Bool {
        let w = image.width, h = image.height, ch = image.channels, pad = noiseReach + noiseClearance
        let x0 = max(0, runs.map(\.x0).min()! - pad), x1 = min(w, runs.map(\.x1).max()! + pad)
        let y0 = max(0, runs.map(\.y).min()! - pad), y1 = min(h, runs.map(\.y).max()! + 1 + pad)
        guard x0 < x1, y0 < y1 else { return false }
        let gw = x1 - x0
        var near = [Bool](repeating: false, count: gw * (y1 - y0)), keep = near
        func mark(_ grid: inout [Bool], _ xs: (Int, Int), _ ys: (Int, Int)) {
            let ax = max(x0, xs.0), bx = min(x1, xs.1)
            guard ax < bx else { return }
            for y in max(y0, ys.0)..<max(y0, ys.0, min(y1, ys.1)) { for x in ax..<bx { grid[(y - y0) * gw + x - x0] = true } }
        }
        for run in runs {
            mark(&near, (run.x0 - noiseReach, run.x1 + noiseReach), (run.y - noiseReach, run.y + noiseReach + 1))
        }
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * w + x) * ch
                if (0..<ch).contains(where: { Int(image.data[i + $0]) < Int(color[$0]) - noiseContrast }) {
                    mark(&keep, (x - noiseClearance, x + noiseClearance + 1), (y - noiseClearance, y + noiseClearance + 1))
                }
            }
        }
        var changed = false
        for k in near.indices where near[k] && !keep[k] {
            let i = ((y0 + k / gw) * w + x0 + k % gw) * ch
            for c in 0..<ch where image.data[i + c] < color[c] { image.data[i + c] = color[c]; changed = true }
        }
        return changed
    }

    /// The paper color from the pixels around a stroke: the 75th percentile, so ink among them
    /// doesn't darken it, or the page's paper if they are mostly shadow or ink.
    private static func paper(_ histograms: [[Int]], pagePaper: [UInt8]) -> [UInt8] {
        var color: [UInt8] = []
        for (c, histogram) in histograms.enumerated() {
            let n = histogram.reduce(0, +)
            guard n > 0 else { return pagePaper }
            var seen = 0, level = 255
            for v in 0..<256 {
                seen += histogram[v]
                if seen * 4 >= n * 3 { level = v; break }
            }
            guard level >= Int(pagePaper[c]) - maxPaperContrast else { return pagePaper }
            color.append(UInt8(level))
        }
        return color
    }
}
