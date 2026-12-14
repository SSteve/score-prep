import Foundation

public enum StaffLineMask {
    /// Keeps only long, thin, roughly horizontal strokes: candidate staff-line pixels.
    ///
    /// 1. Opening along the page's rough line direction (`angle`, radians): keep ink runs at
    ///    least `minRunLength` long along sheared rows. This removes noteheads, stems, text and
    ///    most handwriting, and still works when the page is tilted several degrees.
    /// 2. Thickness filter: in what remains, drop vertical runs thicker than a staff line
    ///    could be (removes beams and other thick horizontal shapes).
    public static func extract(from ink: BitMask, metrics: StaffMetrics, angle: Double = 0) -> BitMask {
        let w = ink.width, h = ink.height
        let minRun = max(2 * metrics.staffSpace, 24)
        let maxThickness = max(2 * metrics.lineThickness, metrics.lineThickness + 3)
        var out = BitMask(width: w, height: h)
        let s = tan(angle)
        let cx = Double(w) / 2
        let shift = (0..<w).map { Int((s * (Double($0) - cx)).rounded()) }
        let pad = (shift.map { abs($0) }.max() ?? 0)

        ink.bits.withUnsafeBufferPointer { src in
            out.bits.withUnsafeMutableBufferPointer { dst in
                // Sheared row r passes through (x, r + shift[x]).
                for r in -pad..<(h + pad) {
                    var x = 0
                    func isInk(_ x: Int) -> Bool {
                        let y = r + shift[x]
                        return y >= 0 && y < h && src[y * w + x] != 0
                    }
                    while x < w {
                        if !isInk(x) { x += 1; continue }
                        let start = x
                        while x < w && isInk(x) { x += 1 }
                        if x - start >= minRun {
                            for i in start..<x { dst[(r + shift[i]) * w + i] = 1 }
                        }
                    }
                }
                for x in 0..<w {
                    var y = 0
                    while y < h {
                        if dst[y * w + x] == 0 { y += 1; continue }
                        let start = y
                        while y < h && dst[y * w + x] != 0 { y += 1 }
                        if y - start > maxThickness {
                            for i in start..<y { dst[i * w + x] = 0 }
                        }
                    }
                }
            }
        }
        return out
    }

    /// Estimates the dominant angle of the lines in `lineMask`, in radians, by finding the shear
    /// that makes the row projection sharpest. Positive angles mean lines descend to the right
    /// (image y grows downward).
    public static func dominantAngle(_ lineMask: BitMask, maxDegrees: Double = 10) -> Double {
        let w = lineMask.width, h = lineMask.height
        // Sample ink points (cap the count to keep the sweep cheap).
        var xs: [Int32] = [], ys: [Int32] = []
        let step = max(1, lineMask.inkCount / 60_000)
        var k = 0
        for y in 0..<h {
            for x in 0..<w where lineMask.bits[y * w + x] != 0 {
                if k % step == 0 { xs.append(Int32(x)); ys.append(Int32(y)) }
                k += 1
            }
        }
        if xs.isEmpty { return 0 }
        let cx = Double(w) / 2
        let pad = Int(Double(w) * 0.2) + 2
        var hist = [Int32](repeating: 0, count: h + 2 * pad)

        func score(_ angle: Double) -> Double {
            let s = tan(angle)
            for i in hist.indices { hist[i] = 0 }
            for i in xs.indices {
                let r = Int((Double(ys[i]) - s * (Double(xs[i]) - cx)).rounded()) + pad
                if r >= 0 && r < hist.count { hist[r] += 1 }
            }
            var sum = 0.0
            for v in hist { sum += Double(v) * Double(v) }
            return sum
        }

        func sweep(from a: Double, to b: Double, step: Double) -> Double {
            var best = a, bestScore = -1.0
            var t = a
            while t <= b + 1e-12 {
                let sc = score(t)
                if sc > bestScore { bestScore = sc; best = t }
                t += step
            }
            return best
        }

        let deg = Double.pi / 180
        // Coarse-to-fine: 1° steps, then 0.1°, then 0.01°.
        let coarse = sweep(from: -maxDegrees * deg, to: maxDegrees * deg, step: 1 * deg)
        let medium = sweep(from: coarse - 1.0 * deg, to: coarse + 1.0 * deg, step: 0.1 * deg)
        return sweep(from: medium - 0.1 * deg, to: medium + 0.1 * deg, step: 0.01 * deg)
    }
}
