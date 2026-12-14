public enum Binarizer {
    /// Otsu's threshold over a gray raster's histogram. Pixels `<= threshold` count as ink.
    public static func otsuThreshold(_ gray: Raster) -> UInt8 {
        precondition(gray.channels == 1)
        var hist = [Int](repeating: 0, count: 256)
        for v in gray.data { hist[Int(v)] += 1 }
        let total = Double(gray.data.count)
        var sumAll = 0.0
        for i in 0..<256 { sumAll += Double(i * hist[i]) }
        var sumB = 0.0, wB = 0.0, best = 0.0, threshold = 127
        for t in 0..<256 {
            wB += Double(hist[t])
            if wB == 0 { continue }
            let wF = total - wB
            if wF == 0 { break }
            sumB += Double(t * hist[t])
            let mB = sumB / wB, mF = (sumAll - sumB) / wF
            let between = wB * wF * (mB - mF) * (mB - mF)
            if between > best { best = between; threshold = t }
        }
        return UInt8(threshold)
    }

    /// Ink mask for staff detection.
    ///
    /// Otsu's threshold separates solid ink (noteheads, text) from paper, but thin, light staff
    /// lines (gray ≈ 190 on some engravings) can fall just above it. So anything at least
    /// 55 levels darker than the paper (the median gray) also counts as ink, with the
    /// threshold capped at 215 so JPEG noise around paper-white never does.
    public static func inkMask(_ image: Raster) -> BitMask {
        let gray = image.grayscale()
        var hist = [Int](repeating: 0, count: 256)
        for v in gray.data { hist[Int(v)] += 1 }
        var paper = 255, seen = 0
        for v in 0..<256 { seen += hist[v]; if seen * 2 >= gray.data.count { paper = v; break } }
        let t = UInt8(min(max(Int(otsuThreshold(gray)), paper - 55), 215))
        var mask = BitMask(width: gray.width, height: gray.height)
        for i in 0..<gray.data.count where gray.data[i] <= t { mask.bits[i] = 1 }
        return mask
    }
}
