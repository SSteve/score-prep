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
        if let reason { s += " (\(reason))" }
        return s
    }
}

/// A vertical band of output rows in which one staff's warp applies unchanged.
public struct WarpBand: Sendable, Equatable {
    public var top: Double
    public var bottom: Double
    /// Vertical displacement per output column: source y = output y + shift[x].
    public var shift: [Float]
}

/// The geometric correction for a page: a rotation about the page centre followed by
/// a smooth vertical warp in the rotated frame.
public struct Correction: Sendable, Equatable {
    public var width: Int
    public var height: Int
    /// Tilt of the source lines (radians). The output is the source rotated by −rotation.
    public var rotation: Double
    /// Bands sorted top to bottom. Empty means rotation only.
    public var bands: [WarpBand]

    /// Vertical displacement for output row `y`, written into `row` (count == width).
    func displacement(forRow y: Double, into row: inout [Float]) {
        guard let first = bands.first, let last = bands.last else {
            for i in row.indices { row[i] = 0 }
            return
        }
        if y <= first.top { row = first.shift; return }
        if y >= last.bottom { row = last.shift; return }
        for (i, band) in bands.enumerated() {
            if y <= band.bottom {
                if y >= band.top { row = band.shift; return }
                // Between the previous band and this one: blend linearly.
                let prev = bands[i - 1]
                let t = Float((y - prev.bottom) / max(band.top - prev.bottom, 1e-6))
                for x in row.indices { row[x] = prev.shift[x] * (1 - t) + band.shift[x] * t }
                return
            }
        }
        row = last.shift
    }
}

public enum Straightener {
    /// Analyses `image` and returns the corrected image with a report.
    public static func straighten(_ image: Raster, options: StraightenOptions = .init())
        -> (image: Raster, report: PageReport, analysis: PageAnalysis)
    {
        let analysis = PageAnalyzer.analyze(image)
        let (correction, report) = plan(analysis, options: options)
        guard let correction else { return (image, report, analysis) }
        return (apply(correction, to: image), report, analysis)
    }

    /// Works out the correction for an analysed page, or nil if the page should be left alone.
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

        // Global rotation: median staff angle at the page centre.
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

        // Re-fit every staff in the rotated (levelled) frame.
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
            staffBands.append(WarpBand(top: fit.offsets.first! + f0 - d,
                                       bottom: fit.offsets.last! + f0 + d,
                                       shift: shift))
        }
        report.maxWarpPixels = maxWarp
        if maxWarp > options.maxWarpStaffSpaces * d {
            report.reason = String(format: "warp of %.1f px looks implausible", maxWarp)
            return (correction, report)
        }
        if staffBands.isEmpty { return (correction, report) }

        // Sort bands and split any overlap between neighbours at the midpoint.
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
        let w = image.width, h = image.height, ch = image.channels
        precondition(w == correction.width && h == correction.height)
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
                    for y in y0..<y1 {
                        correction.displacement(forRow: Double(y), into: &shift)
                        for x in 0..<w {
                            // Output → levelled frame (vertical warp) → source (rotation).
                            let qx = Double(x) - cx
                            let qy = Double(y) + Double(shift[x]) - cy
                            let sx = cosT * qx - sinT * qy + cx
                            let sy = sinT * qx + cosT * qy + cy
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
