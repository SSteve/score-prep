/// A point on a page, in the scan's own pixels.
public struct PagePoint: Sendable, Codable, Equatable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// One stroke of the eraser (Feature J): a round brush drawn along `points`, on the original page,
/// so it stays on what it erased if the straightening changes.
public struct EraserStroke: Sendable, Codable, Equatable, Hashable {
    public var points: [PagePoint]
    /// Half the brush's width, in pixels.
    public var radius: Double

    public init(points: [PagePoint], radius: Double) {
        self.points = points
        self.radius = radius
    }

    /// The area the stroke covers; nil if it has no points.
    public var box: PixelRect? {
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

    private static func fill(_ stroke: EraserStroke, pagePaper: [UInt8], in image: inout Raster) -> Bool {
        guard stroke.radius > 0, let box = stroke.box else { return false }
        let w = Double(image.width), h = Double(image.height)
        // Clamped before converting: a stroke may run off the page.
        func column(_ x: Double) -> Int { Int(min(max(x, 0), w)) }
        func row(_ y: Double) -> Int { Int(min(max(y, 0), h)) }
        let x0 = column(box.x - ring), x1 = column((box.maxX + ring).rounded(.up))
        let y0 = row(box.y - ring), y1 = row((box.maxY + ring).rounded(.up))
        guard x0 < x1, y0 < y1 else { return false }

        // Each pixel's squared distance to the stroke's path.
        let gw = x1 - x0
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

        let ch = image.channels
        let inside = Float(stroke.radius * stroke.radius), outside = Float(reach * reach)
        var histograms = [[Int]](repeating: [Int](repeating: 0, count: 256), count: ch)
        for k in distance.indices where distance[k] > inside && distance[k] <= outside {
            let i = ((y0 + k / gw) * image.width + x0 + k % gw) * ch
            for c in 0..<ch { histograms[c][Int(image.data[i + c])] += 1 }
        }
        let color = paper(histograms, pagePaper: pagePaper)
        var changed = false
        for k in distance.indices where distance[k] <= inside {
            let i = ((y0 + k / gw) * image.width + x0 + k % gw) * ch
            for c in 0..<ch where image.data[i + c] != color[c] {
                image.data[i + c] = color[c]
                changed = true
            }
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
