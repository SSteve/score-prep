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

    /// Ink mask using Otsu's threshold, capped so that faint pencil and light
    /// background never pull the threshold too close to white.
    public static func inkMask(_ image: Raster) -> BitMask {
        let gray = image.grayscale()
        let t = min(otsuThreshold(gray), 200)
        var mask = BitMask(width: gray.width, height: gray.height)
        for i in 0..<gray.data.count where gray.data[i] <= t { mask.bits[i] = 1 }
        return mask
    }
}
