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
        let traced = StaffTracer.trace(lines, metrics: metrics, angle: angle)
        let xRef = Double(image.width) / 2
        for staff in traced {
            if let fit = StaffFit.fit(lines: staff.lines, xRef: xRef) {
                result.staves.append(staff)
                result.fits.append(fit)
            }
        }
        return result
    }
}
