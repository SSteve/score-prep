import Foundation

/// A least-squares model of one staff: its lines are parallel curves
/// `y_i(x) = offsets[i] + slope·(x − xRef) + curvature·(x − xRef)²`.
public struct StaffFit: Sendable, Equatable, Codable {
    public var offsets: [Double]
    public var slope: Double
    public var curvature: Double
    /// x about which the polynomial is expanded.
    public var xRef: Double
    /// x range covered by the samples the fit is based on.
    public var xMin: Double
    public var xMax: Double
    /// Root-mean-square residual of the samples kept, in pixels.
    public var rms: Double
    public var pointCount: Int

    /// The shared shape term f(x), with x clamped to the fitted range.
    public func shape(at x: Double) -> Double {
        let u = min(max(x, xMin), xMax) - xRef
        return slope * u + curvature * u * u
    }

    public func y(line i: Int, at x: Double) -> Double { offsets[i] + shape(at: x) }

    /// The shape term continued past the fitted range along the end tangents, with the
    /// continuation limited to ±`limit` pixels. Used for the warp, where a staff often
    /// extends a little beyond the part that could be traced.
    public func extendedShape(at x: Double, limit: Double) -> Double {
        let edge = min(max(x, xMin), xMax)
        let base = shape(at: edge)
        guard edge != x else { return base }
        let tangent = slope + 2 * curvature * (edge - xRef)
        let extra = min(max(tangent * (x - edge), -limit), limit)
        return base + extra
    }

    /// Angle of the staff at x (radians, positive = descending to the right).
    public func angle(at x: Double) -> Double {
        let u = min(max(x, xMin), xMax) - xRef
        return atan(slope + 2 * curvature * u)
    }

    /// Largest absolute angle anywhere along the staff, in degrees.
    public var maxAngleDegrees: Double {
        max(abs(angle(at: xMin)), abs(angle(at: xMax))) * 180 / .pi
    }

    /// Peak-to-peak vertical excursion of the staff's lines over the fitted range, in pixels.
    /// 0 for a perfectly straight, horizontal staff.
    public var verticalExcursion: Double {
        var lo = Double.infinity, hi = -Double.infinity
        let n = 64
        for k in 0...n {
            let x = xMin + (xMax - xMin) * Double(k) / Double(n)
            let v = shape(at: x)
            lo = min(lo, v); hi = max(hi, v)
        }
        return hi - lo
    }

    /// Fits a staff from the sample points of its lines. Points with large residuals
    /// (beams, slurs or text that survived filtering) are rejected iteratively.
    public static func fit(lines: [[LinePoint]], xRef: Double, quadratic: Bool = true) -> StaffFit? {
        let n = lines.count
        guard n >= 1 else { return nil }
        var samples: [(line: Int, x: Double, y: Double)] = []
        for (i, line) in lines.enumerated() { for p in line { samples.append((i, p.x, p.y)) } }
        let unknowns = n + (quadratic ? 2 : 1)
        guard samples.count >= unknowns + 3 else { return nil }

        var keep = [Bool](repeating: true, count: samples.count)
        var solution: [Double] = []
        var rms = 0.0
        for _ in 0..<4 {
            // Normal equations AᵀA·p = Aᵀy for parameters [offsets..., slope, (curvature)].
            var ata = [[Double]](repeating: [Double](repeating: 0, count: unknowns), count: unknowns)
            var aty = [Double](repeating: 0, count: unknowns)
            var used = 0
            for (k, smp) in samples.enumerated() where keep[k] {
                let u = smp.x - xRef
                var row = [(Int, Double)]()
                row.append((smp.line, 1))
                row.append((n, u))
                if quadratic { row.append((n + 1, u * u)) }
                for (ci, cv) in row {
                    aty[ci] += cv * smp.y
                    for (cj, cw) in row { ata[ci][cj] += cv * cw }
                }
                used += 1
            }
            guard used >= unknowns + 3, let p = solve(ata, aty) else { return nil }
            solution = p
            var sq = 0.0
            var residuals = [Double](repeating: 0, count: samples.count)
            for (k, smp) in samples.enumerated() {
                let u = smp.x - xRef
                let model = p[smp.line] + p[n] * u + (quadratic ? p[n + 1] * u * u : 0)
                residuals[k] = smp.y - model
                if keep[k] { sq += residuals[k] * residuals[k] }
            }
            rms = (sq / Double(used)).squareRoot()
            let limit = max(1.0, 2.5 * rms)
            var changed = false
            for k in samples.indices {
                let ok = abs(residuals[k]) <= limit
                if ok != keep[k] { keep[k] = ok; changed = true }
            }
            if !changed { break }
        }

        let keptX = samples.indices.filter { keep[$0] }.map { samples[$0].x }
        guard let lo = keptX.min(), let hi = keptX.max() else { return nil }
        return StaffFit(offsets: Array(solution[0..<n]),
                        slope: solution[n],
                        curvature: quadratic ? solution[n + 1] : 0,
                        xRef: xRef, xMin: lo, xMax: hi,
                        rms: rms, pointCount: keptX.count)
    }

    /// Difference between the steepest and shallowest straight-line slope of the individual
    /// lines, in degrees. Real staff lines are parallel (≈ 0); hairpins, slurs and other
    /// line groups mistaken for a staff are not.
    public static func lineSlopeSpreadDegrees(_ lines: [[LinePoint]]) -> Double {
        var slopes: [Double] = []
        for line in lines where line.count >= 3 {
            let n = Double(line.count)
            let mx = line.reduce(0) { $0 + $1.x } / n, my = line.reduce(0) { $0 + $1.y } / n
            var sxx = 0.0, sxy = 0.0
            for p in line { sxx += (p.x - mx) * (p.x - mx); sxy += (p.x - mx) * (p.y - my) }
            if sxx > 0 { slopes.append(atan(sxy / sxx) * 180 / .pi) }
        }
        guard let lo = slopes.min(), let hi = slopes.max() else { return .infinity }
        return hi - lo
    }

    /// Gaussian elimination with partial pivoting. Returns nil for a singular system.
    static func solve(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        let n = b.count
        var m = a
        var v = b
        for col in 0..<n {
            var piv = col
            for r in col..<n where abs(m[r][col]) > abs(m[piv][col]) { piv = r }
            if m[piv][col] == 0 { return nil }
            if piv != col { m.swapAt(piv, col); v.swapAt(piv, col) }
            let d = m[col][col]
            if d == 0 { return nil }
            for r in (col + 1)..<n {
                let f = m[r][col] / d
                if f == 0 { continue }
                for c in col..<n { m[r][c] -= f * m[col][c] }
                v[r] -= f * v[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = v[r]
            for c in (r + 1)..<n { s -= m[r][c] * x[c] }
            x[r] = s / m[r][r]
        }
        return x
    }
}
