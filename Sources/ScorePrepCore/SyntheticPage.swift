import Foundation

/// Generates fake scanned music pages with known distortions, for tests and demos.
///
/// The clean page has systems of 5-line staves with noteheads, stems, beams, barlines and
/// lyric-like text. Distortion is applied analytically: a vertical warp (splay + bow)
/// followed by a rotation about the page centre.
public struct SyntheticPage: Sendable {
    public struct Distortion: Sendable {
        /// Rotation of the whole page, degrees (positive = lines descend to the right).
        public var rotationDegrees: Double
        /// Difference in line angle between the top and bottom of the page, degrees.
        public var splayDegrees: Double
        /// Bow at the left and right edges relative to the centre, pixels (positive = edges lower).
        public var bowPixels: Double

        public init(rotationDegrees: Double = 0, splayDegrees: Double = 0, bowPixels: Double = 0) {
            self.rotationDegrees = rotationDegrees
            self.splayDegrees = splayDegrees
            self.bowPixels = bowPixels
        }
    }

    public var width = 1100
    public var height = 1420
    public var staffSpace = 14.0
    public var lineThickness = 2.0
    public var stavesPerSystem = 4
    public var seed: UInt64 = 1

    public init(width: Int = 1100, height: Int = 1420, staffSpace: Double = 14, lineThickness: Double = 2) {
        self.width = width
        self.height = height
        self.staffSpace = staffSpace
        self.lineThickness = lineThickness
    }

    /// Top line y of every staff on the clean page.
    public var staffTops: [Double] {
        var tops: [Double] = []
        let d = staffSpace
        var y = 4 * d
        let staffGap = 8 * d, systemGap = 11 * d
        while true {
            for _ in 0..<stavesPerSystem {
                if y + 4 * d > Double(height) - 4 * d { return tops }
                tops.append(y)
                y += staffGap
            }
            y += systemGap - staffGap
        }
    }

    var marginLeft: Double { 0.07 * Double(width) }
    var marginRight: Double { 0.93 * Double(width) }

    /// Renders the distorted page as an RGB raster (2×2 supersampled).
    public func render(_ distortion: Distortion) -> Raster {
        let w = width, h = height
        let cx = Double(w) / 2, cy = Double(h) / 2
        let theta = distortion.rotationDegrees * .pi / 180
        let cosT = cos(theta), sinT = sin(theta)
        let splay = tan(distortion.splayDegrees * .pi / 180)
        let bow = distortion.bowPixels
        let tops = staffTops
        var out = [UInt8](repeating: 255, count: w * h * 3)
        let offsets = [0.25, 0.75]
        let page = self

        out.withUnsafeMutableBufferPointer { buf in
          let outRef = UncheckedSendable(buf.baseAddress!)
          DispatchQueue.concurrentPerform(iterations: h) { py in
            let out = outRef.value
            for px in 0..<w {
                var ink = 0
                for oy in offsets {
                    for ox in offsets {
                        // Undo rotation (distorted → warped frame).
                        let dx = Double(px) + ox - cx, dy = Double(py) + oy - cy
                        let u = cosT * dx + sinT * dy + cx
                        let wy = -sinT * dx + cosT * dy + cy
                        // Undo the vertical warp: wy = v + a(u) + b(u)·(v − cy).
                        let nu = (u - cx) / (Double(w) / 2)
                        let a = bow * nu * nu
                        let b = splay * (u - cx) / Double(h)
                        let v = (wy - a + b * cy) / (1 + b)
                        if page.isInk(u, v, tops) { ink += 1 }
                    }
                }
                if ink > 0 {
                    let value = UInt8(255 - ink * 255 / 4 + (ink == 4 ? 20 : 0)) // scan-like black ≈ 20
                    let o = (py * w + px) * 3
                    out[o] = value; out[o + 1] = value; out[o + 2] = value
                }
            }
          }
        }
        return Raster(width: w, height: h, channels: 3, data: out)
    }

    // MARK: - Clean page content

    func hash(_ a: Int, _ b: Int) -> UInt64 {
        var z = seed &+ UInt64(bitPattern: Int64(a)) &* 0x9E3779B97F4A7C15 &+ UInt64(bitPattern: Int64(b)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    func isInk(_ u: Double, _ v: Double, _ tops: [Double]) -> Bool {
        let d = staffSpace, t = lineThickness
        guard u >= marginLeft - 2, u <= marginRight + 2 else { return false }
        // Only the staves whose decoration band (−6d…+7d) can contain v.
        var lo = 0, hi = tops.count
        while lo < hi { let mid = (lo + hi) / 2; if tops[mid] < v - 7 * d { lo = mid + 1 } else { hi = mid } }
        var s = lo
        while s < tops.count && tops[s] <= v + 6 * d {
            defer { s += 1 }
            let top = tops[s]
            let rel = v - top
            if rel < -6 * d || rel > 7 * d { continue }
            // Staff lines.
            if rel >= -t / 2 && rel <= 4 * d + t / 2 && u >= marginLeft && u <= marginRight {
                let k = (rel / d).rounded()
                if k >= 0 && k <= 4 && abs(rel - k * d) <= t / 2 { return true }
            }
            // Barlines every ~quarter of the width, and at both ends.
            let barStep = (marginRight - marginLeft) / 4
            let bu = (u - marginLeft) / barStep
            if rel >= 0 && rel <= 4 * d && abs(bu - bu.rounded()) * barStep <= t / 2 + 0.3 { return true }

            // Notes in columns.
            let colWidth = 3.2 * d
            let col = Int(((u - marginLeft) / colWidth).rounded(.down))
            guard col >= 1, Double(col + 1) * colWidth + marginLeft < marginRight - d else { continue }
            let hsh = hash(s, col)
            let step = Int(hsh % 11) - 1 // staff position, half spaces from the top line
            let noteX = marginLeft + (Double(col) + 0.5) * colWidth
            let noteY = top + Double(step) * d / 2
            let rx = 0.65 * d, ry = 0.45 * d
            let nx = (u - noteX) / rx, ny = (v - noteY) / ry
            if nx * nx + ny * ny <= 1 { return true }
            // Stem up from the right edge of the notehead.
            let stemX = noteX + rx - 1
            let stemTop = noteY - 3.5 * d
            if abs(u - stemX) <= 1 && v <= noteY && v >= stemTop { return true }
            // Beam pairs (even column to the next one), slanted.
            if col % 2 == 0, hash(s, col + 1000) % 3 != 0 {
                let nextHash = hash(s, col + 1)
                let nextStep = Int(nextHash % 11) - 1
                let nextX = noteX + colWidth + rx - 1
                let nextTop = top + Double(nextStep) * d / 2 - 3.5 * d
                if u >= stemX && u <= nextX {
                    let f = (u - stemX) / (nextX - stemX)
                    let beamY = stemTop + (nextTop - stemTop) * f
                    if v >= beamY && v <= beamY + 0.5 * d { return true }
                }
            }
            // Lyric-like text under the staff: blocks of small glyph boxes.
            let lyricTop = top + 6 * d
            if v >= lyricTop && v <= lyricTop + 0.9 * d {
                let gw = 0.55 * d
                let gi = Int(((u - marginLeft) / gw).rounded(.down))
                let gh = hash(s + 5000, gi)
                if gh % 5 != 0 {
                    let gx = u - marginLeft - Double(gi) * gw
                    // Hollow-ish glyph: vertical strokes at the edges plus a crossbar.
                    if gx < 1.6 || (gx > gw - 2.4 && gx < gw - 0.8) { return true }
                    if gh % 2 == 0 && abs(v - (lyricTop + 0.45 * d)) < 0.8 && gx < gw - 0.8 { return true }
                }
            }
        }
        return false
    }
}
