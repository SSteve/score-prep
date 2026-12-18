/// Basic staff geometry for a page, measured from vertical run lengths.
public struct StaffMetrics: Sendable, Equatable, Codable {
    /// Most common staff-line thickness, in pixels.
    public var lineThickness: Int
    /// Most common distance between the centers of adjacent staff lines, in pixels.
    public var staffSpace: Int

    public init(lineThickness: Int, staffSpace: Int) {
        self.lineThickness = lineThickness
        self.staffSpace = staffSpace
    }

    /// Measures line thickness and staff space from the vertical runs of `mask`.
    ///
    /// Along each column, staff lines produce a repeating pattern of a short black run followed
    /// by a white run. The most common black run is the line thickness; the most common
    /// black-plus-following-white run is the line-to-line distance.
    /// Returns nil when no plausible staff pattern is present.
    public static func measure(_ mask: BitMask) -> StaffMetrics? {
        let maxRun = 128
        var blackHist = [Int](repeating: 0, count: maxRun + 1)
        var pairHist = [Int](repeating: 0, count: 2 * maxRun + 1)
        let w = mask.width, h = mask.height
        mask.bits.withUnsafeBufferPointer { bits in
            for x in stride(from: 0, to: w, by: 2) {
                var y = 0
                var lastBlack = -1
                while y < h {
                    let ink = bits[y * w + x] != 0
                    var run = 0
                    while y < h && (bits[y * w + x] != 0) == ink { run += 1; y += 1 }
                    if ink {
                        if run <= maxRun { blackHist[run] += 1; lastBlack = run } else { lastBlack = -1 }
                    } else if lastBlack > 0 && run <= maxRun && y < h {
                        pairHist[lastBlack + run] += 1
                    }
                }
            }
        }
        guard let t = argmax(blackHist, in: 1...24), blackHist[t] > 0 else { return nil }
        // A staff space is at least ~2 line thicknesses and at least 5 px.
        let lo = max(5, 2 * t), hi = min(2 * maxRun, 120)
        guard lo < hi, let d = argmax(pairHist, in: lo...hi) else { return nil }
        // Require a meaningful number of observations of the dominant spacing:
        // a staff line pattern across even one staff gives hundreds.
        guard pairHist[d] >= 200 else { return nil }
        return StaffMetrics(lineThickness: t, staffSpace: d)
    }

    private static func argmax(_ hist: [Int], in range: ClosedRange<Int>) -> Int? {
        var best: Int? = nil
        var bestVal = 0
        for i in range where i < hist.count && hist[i] > bestVal { best = i; bestVal = hist[i] }
        return best
    }
}
