import Foundation

/// A sample point on a staff line, in image pixel coordinates.
public struct LinePoint: Sendable, Equatable, Codable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// The traced lines of one staff, top to bottom. Each line is a list of points sorted by x.
public struct TracedStaff: Sendable, Equatable {
    public var lines: [[LinePoint]]
}

public enum StaffTracer {
    struct Detection { var sy: Double; var x: Double; var y: Double }

    final class Track {
        var points: [LinePoint] = []
        var sys: [Double] = []
        var lastStrip: Int
        init(_ d: Detection, strip: Int) {
            points = [LinePoint(x: d.x, y: d.y)]
            sys = [d.sy]
            lastStrip = strip
        }
        var predictedSy: Double {
            let n = min(3, sys.count)
            return sys.suffix(n).reduce(0, +) / Double(n)
        }
        var medianSy: Double { let s = sys.sorted(); return s[s.count / 2] }
        var xMin: Double { points.first!.x }
        var xMax: Double { points.last!.x }
    }

    /// Traces staff lines in `lineMask` and groups them into staves.
    /// `angle` (radians) is the page's approximate line angle, used to shear the strip
    /// projections so tilted lines still project sharply. When `gray` is given, line centres
    /// are weighted by gray level (sub-pixel accurate) rather than by mask pixels.
    public static func trace(_ lineMask: BitMask, gray: Raster? = nil, metrics: StaffMetrics,
                             angle: Double) -> [TracedStaff] {
        let w = lineMask.width, h = lineMask.height
        let d = Double(metrics.staffSpace)
        let maxThickness = max(2 * metrics.lineThickness, metrics.lineThickness + 3) + 2
        let s = tan(angle)
        let cx = Double(w) / 2
        let shift = (0..<w).map { Int((s * (Double($0) - cx)).rounded()) }
        let pad = (shift.map { abs($0) }.max() ?? 0) + 1
        let stripWidth = max(2 * metrics.staffSpace, 24)
        let stripCount = w / stripWidth
        guard stripCount >= 4 else { return [] }

        // 1. Detect line centres in each vertical strip.
        var stripDetections: [[Detection]] = []
        var counts = [Int32](repeating: 0, count: h + 2 * pad)
        var inkWeight = [Double](repeating: 0, count: h + 2 * pad)
        let grayData = gray.map { $0.channels == 1 ? $0.data : $0.grayscale().data }
        lineMask.bits.withUnsafeBufferPointer { bits in
            for j in 0..<stripCount {
                let x0 = j * stripWidth, x1 = x0 + stripWidth
                for i in counts.indices { counts[i] = 0; inkWeight[i] = 0 }
                var shiftSum = 0
                for x in x0..<x1 {
                    shiftSum += shift[x]
                    let off = pad - shift[x]
                    for y in 0..<h where bits[y * w + x] != 0 { counts[y + off] += 1 }
                    if let g = grayData {
                        // Gray-level weight of line pixels and their vertical neighbours.
                        for y in 0..<h {
                            let near = bits[y * w + x] != 0
                                || (y > 0 && bits[(y - 1) * w + x] != 0)
                                || (y + 1 < h && bits[(y + 1) * w + x] != 0)
                            if near { inkWeight[y + off] += Double(255 - Int(g[y * w + x])) }
                        }
                    }
                }
                let meanShift = Double(shiftSum) / Double(stripWidth)
                let xMid = Double(x0 + x1 - 1) / 2
                let minCount = Int32(Double(stripWidth) * 0.4)
                var dets: [Detection] = []
                var r = 0
                while r < counts.count {
                    if counts[r] < minCount { r += 1; continue }
                    let start = r
                    var wsum = 0.0, ysum = 0.0
                    while r < counts.count && counts[r] >= minCount {
                        wsum += Double(counts[r]); ysum += Double(counts[r]) * Double(r); r += 1
                    }
                    if r - start <= maxThickness {
                        var centre = ysum / wsum
                        if grayData != nil {
                            // Refine with gray levels over the segment plus one row each side.
                            var gw = 0.0, gy = 0.0
                            for rr in max(start - 1, 0)...min(r, counts.count - 1) {
                                gw += inkWeight[rr]; gy += inkWeight[rr] * Double(rr)
                            }
                            if gw > 0 { centre = gy / gw }
                        }
                        let sy = centre - Double(pad)
                        dets.append(Detection(sy: sy, x: xMid, y: sy + meanShift))
                    }
                }
                stripDetections.append(dets)
            }
        }

        // 2. Link detections across strips into tracks.
        let tolerance = 0.35 * d
        let maxGap = 4
        var active: [Track] = []
        var finished: [Track] = []
        for (j, dets) in stripDetections.enumerated() {
            // Retire tracks that have not been seen for too long.
            var stillActive: [Track] = []
            for t in active { if j - t.lastStrip > maxGap { finished.append(t) } else { stillActive.append(t) } }
            active = stillActive

            var pairs: [(dist: Double, det: Int, track: Int)] = []
            for (di, det) in dets.enumerated() {
                for (ti, t) in active.enumerated() {
                    let dist = abs(det.sy - t.predictedSy)
                    if dist <= tolerance { pairs.append((dist, di, ti)) }
                }
            }
            pairs.sort { $0.dist < $1.dist }
            var usedDet = Set<Int>(), usedTrack = Set<Int>()
            for p in pairs where !usedDet.contains(p.det) && !usedTrack.contains(p.track) {
                usedDet.insert(p.det); usedTrack.insert(p.track)
                let t = active[p.track], det = dets[p.det]
                t.points.append(LinePoint(x: det.x, y: det.y))
                t.sys.append(det.sy)
                t.lastStrip = j
            }
            for (di, det) in dets.enumerated() where !usedDet.contains(di) {
                active.append(Track(det, strip: j))
            }
        }
        finished.append(contentsOf: active)

        // 3. Keep tracks long enough to be staff lines, merging collinear pieces.
        var tracks = finished.filter { $0.points.count >= 5 }
        tracks = mergeCollinear(tracks, tolerance: tolerance, maxJoinGap: Double(12 * stripWidth))

        // 4. Chain tracks into staves: each line's successor is ~one staff space below it
        //    and covers mostly the same x range.
        var successor = [Int?](repeating: nil, count: tracks.count)
        var hasPredecessor = [Bool](repeating: false, count: tracks.count)
        var links: [(err: Double, a: Int, b: Int)] = []
        for a in tracks.indices {
            for b in tracks.indices where a != b {
                let gap = tracks[b].medianSy - tracks[a].medianSy
                let err = abs(gap - d)
                guard err <= 0.25 * d else { continue }
                if overlapFraction(tracks[a], tracks[b]) >= 0.5 { links.append((err, a, b)) }
            }
        }
        links.sort { $0.err < $1.err }
        for l in links where successor[l.a] == nil && !hasPredecessor[l.b] {
            successor[l.a] = l.b
            hasPredecessor[l.b] = true
        }

        var staves: [TracedStaff] = []
        for start in tracks.indices where !hasPredecessor[start] {
            var chain = [start]
            while let next = successor[chain.last!] { chain.append(next) }
            guard chain.count >= 4 else { continue }
            if chain.count > 5 {
                // Pick the 5 consecutive lines with the most support.
                var best = 0, bestScore = -1
                for i in 0...(chain.count - 5) {
                    let score = chain[i..<(i + 5)].reduce(0) { $0 + tracks[$1].points.count }
                    if score > bestScore { bestScore = score; best = i }
                }
                chain = Array(chain[best..<(best + 5)])
            }
            staves.append(TracedStaff(lines: chain.map { tracks[$0].points }))
        }
        staves.sort { ($0.lines[0].first?.y ?? 0) < ($1.lines[0].first?.y ?? 0) }
        return staves
    }

    static func overlapFraction(_ a: Track, _ b: Track) -> Double {
        let lo = max(a.xMin, b.xMin), hi = min(a.xMax, b.xMax)
        let shorter = min(a.xMax - a.xMin, b.xMax - b.xMin)
        guard shorter > 0 else { return 0 }
        return max(0, hi - lo) / shorter
    }

    static func mergeCollinear(_ input: [Track], tolerance: Double, maxJoinGap: Double) -> [Track] {
        var tracks = input.sorted { $0.xMin < $1.xMin }
        var merged = true
        while merged {
            merged = false
            outer: for i in tracks.indices {
                for j in tracks.indices where j != i {
                    let a = tracks[i], b = tracks[j]
                    // b starts after a ends, close in x and at the same height.
                    let gap = b.xMin - a.xMax
                    guard gap > 0, gap <= maxJoinGap else { continue }
                    let aEnd = a.sys.suffix(3).reduce(0, +) / Double(min(3, a.sys.count))
                    let bStart = b.sys.prefix(3).reduce(0, +) / Double(min(3, b.sys.count))
                    guard abs(aEnd - bStart) <= tolerance else { continue }
                    a.points += b.points
                    a.sys += b.sys
                    tracks.remove(at: j)
                    merged = true
                    break outer
                }
            }
        }
        return tracks
    }
}
