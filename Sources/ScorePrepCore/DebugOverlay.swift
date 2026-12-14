import Foundation

public enum DebugOverlay {
    /// Draws the analysis on a copy of the image: traced sample points in red,
    /// fitted staff lines in blue. Useful for checking detection by eye.
    public static func render(_ image: Raster, analysis: PageAnalysis) -> Raster {
        var out = image.rgb()
        let w = out.width, h = out.height
        func plot(_ x: Int, _ y: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
            guard x >= 0, y >= 0, x < w, y < h else { return }
            let o = (y * w + x) * 3
            out.data[o] = r; out.data[o + 1] = g; out.data[o + 2] = b
        }
        for fit in analysis.fits {
            for i in fit.offsets.indices {
                var x = fit.xMin
                while x <= fit.xMax {
                    plot(Int(x), Int(fit.y(line: i, at: x).rounded()), 40, 90, 255)
                    x += 1
                }
            }
        }
        for staff in analysis.staves {
            for line in staff.lines {
                for p in line {
                    let px = Int(p.x.rounded()), py = Int(p.y.rounded())
                    for dy in -2...2 { for dx in -2...2 where abs(dx) + abs(dy) <= 2 { plot(px + dx, py + dy, 230, 30, 30) } }
                }
            }
        }
        return out
    }
}
