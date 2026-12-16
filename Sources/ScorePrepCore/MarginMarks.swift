import Foundation

/// A small, isolated group of ink marks above the music or below it: a possible page number.
///
/// Found by `MarginMarks.find`; read (as text) on the platform side; chosen or dropped by
/// `PageNumberSequencer`.
public struct MarginMark: Sendable, Equatable, Codable {
    public enum Band: String, Sendable, Codable { case top, bottom }
    /// Bounding box in image pixels (origin at the top left).
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public var band: Band
    /// Number of connected components (roughly, characters) in the mark.
    public var componentCount: Int

    public init(x: Int, y: Int, width: Int, height: Int, band: Band, componentCount: Int) {
        self.x = x; self.y = y; self.width = width; self.height = height
        self.band = band; self.componentCount = componentCount
    }
}

public enum MarginMarks {
    /// Tunables, in staff spaces where a staff space is known.
    public struct Parameters: Sendable {
        /// Allowed height of a mark (a printed digit is roughly 1.5–2.5 staff spaces).
        public var minHeight = 0.6
        public var maxHeight = 3.6
        /// How far above the first staff's top line (below the last staff's bottom line) the
        /// margin band starts.
        public var staffClearance = 0.5
        /// Bands never reach further into the page than this fraction of its height.
        public var maxBandFraction = 0.22
        /// Most components one mark can have ("15B", or a digit broken in two by a faint scan).
        public var maxComponents = 5
        /// Extra ink allowed around a mark, as a fraction of the area around it.
        public var maxSurroundingInk = 0.02
        public init() {}
    }

    /// Finds the candidate page-number marks of a page.
    ///
    /// - Parameters:
    ///   - ink: the page's ink mask (`Binarizer.inkMask`).
    ///   - analysis: the page's staff analysis, used to find where the music starts and ends
    ///     and how big a printed digit is. On a page without staves, fixed bands are used.
    public static func find(ink: BitMask, analysis: PageAnalysis,
                            parameters p: Parameters = Parameters()) -> [MarginMark] {
        let w = ink.width, h = ink.height
        let unit: Double
        if let m = analysis.metrics, !analysis.fits.isEmpty {
            unit = Double(m.staffSpace + m.lineThickness)
        } else {
            unit = Double(h) / 110   // ≈ a staff space on a typical page
        }
        let maxBand = Double(h) * p.maxBandFraction
        // Per column, the last row of the top band and the first row of the bottom band.
        var topLimit = [Int](repeating: Int(maxBand), count: w)
        var bottomLimit = [Int](repeating: h - Int(maxBand), count: w)
        if !analysis.fits.isEmpty {
            let clearance = p.staffClearance * unit
            for x in 0..<w {
                var top = Double.infinity, bottom = -Double.infinity
                for f in analysis.fits {
                    let s = f.extendedShape(at: Double(x), limit: unit)
                    top = min(top, f.offsets.first! + s)
                    bottom = max(bottom, f.offsets.last! + s)
                }
                topLimit[x] = Int(min(top - clearance, maxBand))
                bottomLimit[x] = Int(max(bottom + clearance, Double(h) - maxBand))
            }
        }
        func inBand(_ x: Int, _ y: Int) -> MarginMark.Band? {
            if y < topLimit[x] { return .top }
            if y > bottomLimit[x] { return .bottom }
            return nil
        }

        // Connected components (8-connected) of ink inside the bands.
        struct Component { var x0, y0, x1, y1, count: Int; var band: MarginMark.Band; var touchesEdge: Bool }
        var label = [Int32](repeating: -1, count: w * h)
        var components: [Component] = []
        var stack: [Int] = []
        for y in 0..<h {
            for x in 0..<w where ink.bits[y * w + x] != 0 && label[y * w + x] < 0 {
                guard let band = inBand(x, y) else { continue }
                let id = Int32(components.count)
                var c = Component(x0: x, y0: y, x1: x, y1: y, count: 0, band: band, touchesEdge: false)
                label[y * w + x] = id
                stack.append(y * w + x)
                while let i = stack.popLast() {
                    let cx = i % w, cy = i / w
                    c.count += 1
                    c.x0 = min(c.x0, cx); c.x1 = max(c.x1, cx); c.y0 = min(c.y0, cy); c.y1 = max(c.y1, cy)
                    if cx == 0 || cy == 0 || cx == w - 1 || cy == h - 1 { c.touchesEdge = true }
                    for dy in -1...1 {
                        let ny = cy + dy
                        guard ny >= 0, ny < h else { continue }
                        for dx in -1...1 {
                            let nx = cx + dx
                            guard nx >= 0, nx < w else { continue }
                            let j = ny * w + nx
                            // A component may leave its band (a digit touching the limit), but
                            // only so far: a staff line it touches would flood the whole staff.
                            guard ink.bits[j] != 0, label[j] < 0, inBand(nx, ny) == band || abs(ny - y) < Int(4 * unit)
                            else { continue }
                            label[j] = id
                            stack.append(j)
                        }
                    }
                }
                components.append(c)
            }
        }

        // Keep plausible character pieces: not specks, not taller than a mark, not lines.
        let minH = p.minHeight * unit, maxH = p.maxHeight * unit
        let speck = max(4, Int(unit * unit * 0.04))
        var pieces = components.indices.filter { i in
            let c = components[i]
            let ch = Double(c.y1 - c.y0 + 1), cw = Double(c.x1 - c.x0 + 1)
            return !c.touchesEdge && c.count >= speck && ch <= maxH && ch >= 0.3 * minH && cw <= 2.5 * maxH
        }
        pieces.sort { components[$0].x0 < components[$1].x0 }

        // Group pieces side by side on a shared line into marks.
        var used = Set<Int>()
        var marks: [MarginMark] = []
        for i in pieces where !used.contains(i) {
            var group = [i]
            var box = components[i]
            used.insert(i)
            var grew = true
            while grew {
                grew = false
                for j in pieces where !used.contains(j) && components[j].band == box.band {
                    let c = components[j]
                    let bh = Double(box.y1 - box.y0 + 1), ch = Double(c.y1 - c.y0 + 1)
                    let overlap = Double(min(box.y1, c.y1) - max(box.y0, c.y0) + 1)
                    let gap = Double(max(c.x0 - box.x1, box.x0 - c.x1))
                    // Pieces of one character overlap horizontally (gap < 0) and may sit above each other.
                    let sameLine = overlap >= 0.5 * min(bh, ch) || (gap < 0 && overlap > -0.3 * max(bh, ch))
                    guard sameLine, gap <= 0.8 * max(bh, ch) else { continue }
                    group.append(j); used.insert(j)
                    box.x0 = min(box.x0, c.x0); box.x1 = max(box.x1, c.x1)
                    box.y0 = min(box.y0, c.y0); box.y1 = max(box.y1, c.y1)
                    box.count += c.count
                    grew = true
                }
            }
            let mh = Double(box.y1 - box.y0 + 1), mw = Double(box.x1 - box.x0 + 1)
            guard group.count <= p.maxComponents, mh >= minH, mh <= maxH, mw <= 4.5 * mh else { continue }
            // Isolation: little other ink in a frame around the mark.
            let padX = Int(0.8 * mh), padY = Int(0.5 * mh)
            let fx0 = max(0, box.x0 - padX), fx1 = min(w - 1, box.x1 + padX)
            let fy0 = max(0, box.y0 - padY), fy1 = min(h - 1, box.y1 + padY)
            let members = Set(group.map { Int32($0) })
            var other = 0
            for y in fy0...fy1 {
                for x in fx0...fx1 where ink.bits[y * w + x] != 0 {
                    let l = label[y * w + x]
                    if l < 0 || !members.contains(l) { other += 1 }
                }
            }
            let area = Double((fx1 - fx0 + 1) * (fy1 - fy0 + 1))
            guard Double(other) <= p.maxSurroundingInk * area else { continue }
            marks.append(MarginMark(x: box.x0, y: box.y0, width: box.x1 - box.x0 + 1, height: box.y1 - box.y0 + 1,
                                    band: box.band, componentCount: group.count))
            // A hand-written letter after a printed number ("9A") is much taller than the digits,
            // which then get scaled down and misread. So the mark's runs of similar-height pieces
            // are offered as marks of their own too.
            let parts = splitByHeight(group.map { components[$0] }.map { ($0.x0, $0.y0, $0.x1, $0.y1) })
            if parts.count > 1 {
                for part in parts {
                    marks.append(MarginMark(x: part.x0, y: part.y0, width: part.x1 - part.x0 + 1,
                                            height: part.y1 - part.y0 + 1, band: box.band, componentCount: part.n))
                }
            }
        }
        return marks.sorted { ($0.band == .top ? 0 : 1, $0.y, $0.x) < ($1.band == .top ? 0 : 1, $1.y, $1.x) }
    }

    /// Splits boxes (x0, y0, x1, y1), left to right, into runs whose heights are within a factor
    /// of 1.6 of the run's first box.
    static func splitByHeight(_ boxes: [(Int, Int, Int, Int)]) -> [(x0: Int, y0: Int, x1: Int, y1: Int, n: Int)] {
        var runs: [(x0: Int, y0: Int, x1: Int, y1: Int, n: Int, h: Int)] = []
        for b in boxes.sorted(by: { $0.0 < $1.0 }) {
            let h = b.3 - b.1 + 1
            if let last = runs.last, Double(max(h, last.h)) <= 1.6 * Double(min(h, last.h)) {
                runs[runs.count - 1] = (min(last.x0, b.0), min(last.y0, b.1), max(last.x1, b.2), max(last.y1, b.3),
                                        last.n + 1, last.h)
            } else {
                runs.append((b.0, b.1, b.2, b.3, 1, h))
            }
        }
        return runs.map { ($0.x0, $0.y0, $0.x1, $0.y1, $0.n) }
    }
}
