import Foundation

/// Everything the analysis found on one page.
public struct PageAnalysis: Sendable {
    public var width: Int
    public var height: Int
    public var metrics: StaffMetrics?
    /// Dominant line angle from the projection sweep (radians).
    public var sweepAngle: Double
    public var staves: [TracedStaff]
    /// One fit per staff, in source-image coordinates, expanded about the page's centre x.
    /// Staves whose fit failed are omitted; `staves[i]` and `fits[i]` correspond.
    public var fits: [StaffFit]

    /// Largest angle of any staff anywhere along its length, in degrees.
    public var maxStaffAngleDegrees: Double { fits.map(\.maxAngleDegrees).max() ?? 0 }
    /// Largest peak-to-peak vertical excursion of any staff, in pixels.
    public var maxVerticalExcursion: Double { fits.map(\.verticalExcursion).max() ?? 0 }
}

/// The page-level numbers used to judge straightening (see the target in plan.md).
public struct PageMeasurement: Sendable, Codable, Equatable {
    public var staffCount: Int
    public var maxStaffAngleDegrees: Double
    public var maxVerticalExcursionPixels: Double
    public var maxFitRMS: Double

    public init(_ analysis: PageAnalysis) {
        staffCount = analysis.fits.count
        maxStaffAngleDegrees = analysis.maxStaffAngleDegrees
        maxVerticalExcursionPixels = analysis.maxVerticalExcursion
        maxFitRMS = analysis.fits.map(\.rms).max() ?? 0
    }
}

public enum PageAnalyzer {
    public static func analyze(_ image: Raster) -> PageAnalysis {
        let ink = Binarizer.inkMask(image)
        var result = PageAnalysis(width: image.width, height: image.height,
                                  metrics: nil, sweepAngle: 0, staves: [], fits: [])
        guard let metrics = StaffMetrics.measure(ink) else { return result }
        result.metrics = metrics
        // A rough angle from all ink lets the line filter follow tilted pages;
        // the refined angle comes from the filtered staff lines.
        let roughAngle = StaffLineMask.dominantAngle(ink)
        let lines = StaffLineMask.extract(from: ink, metrics: metrics, angle: roughAngle)
        let angle = StaffLineMask.dominantAngle(lines)
        result.sweepAngle = angle
        let traced = StaffTracer.trace(lines, gray: image, metrics: metrics, angle: angle)
        let xRef = Double(image.width) / 2
        var candidates: [(TracedStaff, StaffFit)] = []
        for staff in traced {
            // Real staff lines are parallel; diverging groups are hairpins or slurs.
            guard StaffFit.lineSlopeSpreadDegrees(staff.lines) <= maxLineSlopeSpreadDegrees else { continue }
            if let fit = StaffFit.fit(lines: staff.lines, xRef: xRef) { candidates.append((staff, fit)) }
        }
        // A 4-line "staff" much shorter than the page's typical staff is almost always a
        // false detection (parallel extender lines, beams, a staff with lines missed).
        let fullSpans = candidates.filter { $0.1.offsets.count == 5 }.map { $0.1.xMax - $0.1.xMin }.sorted()
        let typicalSpan = fullSpans.isEmpty ? 0 : fullSpans[fullSpans.count / 2]
        for (staff, fit) in candidates {
            if fit.offsets.count < 5 && fit.xMax - fit.xMin < 0.5 * typicalSpan { continue }
            result.staves.append(staff)
            result.fits.append(fit)
        }
        return result
    }

    /// Largest allowed difference between the slopes of a staff's lines.
    public static let maxLineSlopeSpreadDegrees = 0.25
}
