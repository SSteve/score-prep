#if canImport(Vision) && canImport(CoreText)
import CoreGraphics
import CoreText
import ImageIO
import Foundation
import ScorePrepCore
import Vision

/// What a margin mark says, as read by `PageNumberReader`.
public struct MarkReading: Sendable, Codable, Equatable {
    public var mark: MarginMark
    /// The text Vision read, without the "p." prefix ("" if nothing was read).
    public var text: String
    public var confidence: Double
    /// The number and letter suffix, if the text is a page number ("9", "9A").
    public var value: Int?
    public var suffix: String
    /// How the mark looks (font match, ink), for numbers in the top band; used to match added
    /// numbers to it.
    public var style: MarkStyle?
}

/// Reads margin marks with Vision.
///
/// Vision's text recogniser ignores a lone digit, even a clean one in an empty crop. It reads it
/// when the digit follows a word, so each mark is pasted after a typeset "p.". All of a page's
/// marks go into one image, one per row, so a page costs one Vision request.
public enum PageNumberReader {
    /// Height a mark is scaled to in the composed image, in pixels.
    static let markHeight = 48.0
    static let rowHeight = 140.0
    static let prefixWidth = 200.0

    /// Vision blocks while it works; called from Swift concurrency's fixed thread pool, several
    /// pages at once deadlocked. So requests run here, off the pool, and callers await them.
    private static let visionQueue = DispatchQueue(label: "score-prep.page-number-reader")

    public static func read(_ marks: [MarginMark], in image: Raster) async throws -> [MarkReading] {
        try await withCheckedThrowingContinuation { continuation in
            visionQueue.async {
                continuation.resume(with: Result { try readNow(marks, in: image) })
            }
        }
    }

    /// Reads synchronously, on the caller's thread. Don't call it from a concurrency task.
    public static func readNow(_ marks: [MarginMark], in image: Raster) throws -> [MarkReading] {
        guard !marks.isEmpty else { return [] }
        let gray = image.grayscale()
        var results = try recognize(marks, in: gray)
        // Vision sometimes skips a row of the batch that it reads fine on its own. Marks near a
        // corner (where page numbers are) that didn't read as a number get a second try alone,
        // then a third with the ink thickened: a faint thin stroke (the diagonal of the "4" on
        // sp25-2 p. 1) otherwise leaves Vision seeing "+" or nothing.
        for i in marks.indices where results[i].value == nil {
            let m = marks[i]
            let cx = (Double(m.x) + Double(m.width) / 2) / Double(gray.width)
            let cy = (Double(m.y) + Double(m.height) / 2) / Double(gray.height)
            guard cy < 0.15 || cy > 0.88, cx < 0.3 || cx > 0.7 || cy > 0.88 else { continue }
            for thicken in [false, true] {
                let again = try recognize([m], in: gray, thicken: thicken)[0]
                if again.value != nil { results[i] = again; break }
            }
        }
        return results
    }

    /// Reads marks in one Vision request: each mark on its own row, after a typeset "Page".
    static func recognize(_ marks: [MarginMark], in gray: Raster, thicken: Bool = false) throws -> [MarkReading] {
        // Scale each mark to the same height; keep a little paper around it.
        var crops: [(CGImage, Double)] = []   // image, drawn width
        var maxWidth = 0.0
        for m in marks {
            let pad = max(2, Int(Double(m.height) * 0.25))
            let x0 = max(0, m.x - pad), y0 = max(0, m.y - pad)
            let x1 = min(gray.width, m.x + m.width + pad), y1 = min(gray.height, m.y + m.height + pad)
            guard let crop = cgImage(gray, x0: x0, y0: y0, x1: x1, y1: y1, thicken: thicken) else { continue }
            let scale = markHeight / Double(m.height)
            let dw = Double(x1 - x0) * scale
            crops.append((crop, dw))
            maxWidth = max(maxWidth, dw)
        }
        let unread = marks.map { MarkReading(mark: $0, text: "", confidence: 0, value: nil, suffix: "") }
        guard crops.count == marks.count else { return unread }
        let width = Int(prefixWidth + maxWidth + 60)
        let height = Int(rowHeight * Double(marks.count) + 40)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return unread }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        let font = CTFontCreateWithName("Times New Roman" as CFString, markHeight / 0.66, nil)
        let prefix = CTLineCreateWithAttributedString(
            NSAttributedString(string: "Page", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        for (row, (crop, dw)) in crops.enumerated() {
            // Rows from the top; Core Graphics' origin is at the bottom.
            let baseline = Double(height) - 20 - rowHeight * Double(row + 1) + (rowHeight - markHeight) / 2
            ctx.textPosition = CGPoint(x: 30, y: baseline)
            CTLineDraw(prefix, ctx)
            let pad = Double(crop.height) - Double(marks[row].height)   // both sides, in source pixels
            let scale = markHeight / Double(marks[row].height)
            ctx.draw(crop, in: CGRect(x: 30 + prefixWidth - 40, y: baseline - pad / 2 * scale,
                                      width: dw, height: Double(crop.height) * scale))
        }
        guard let composed = ctx.makeImage() else { return unread }
        if let dir = ProcessInfo.processInfo.environment["SCOREPREP_READER_DEBUG"],
           let dest = CGImageDestinationCreateWithURL(
               URL(fileURLWithPath: dir).appendingPathComponent("marks-\(UUID().uuidString.prefix(6)).png") as CFURL,
               "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, composed, nil)
            CGImageDestinationFinalize(dest)
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        // Otherwise the prefix can be taken for Cyrillic and the digit read as a Cyrillic letter.
        request.recognitionLanguages = ["en-US"]
        request.automaticallyDetectsLanguage = false
        try VNImageRequestHandler(cgImage: composed, options: [:]).perform([request])

        // Collect the text on each row, left to right.
        var rows = [[(Double, String, Float)]](repeating: [], count: marks.count)
        for o in request.results ?? [] {
            guard let top = o.topCandidates(1).first else { continue }
            let midY = (1 - o.boundingBox.midY) * Double(height)   // from the top
            let row = Int((midY - 20) / rowHeight)
            guard row >= 0, row < marks.count else { continue }
            rows[row].append((o.boundingBox.minX, top.string, top.confidence))
        }
        return marks.indices.map { i in
            let parts = rows[i].sorted { $0.0 < $1.0 }
            let joined = parts.map(\.1).joined(separator: " ")
            let text = stripPrefix(joined)
            let conf = parts.map { Double($0.2) }.min() ?? 0
            let (value, suffix) = parse(text)
            return MarkReading(mark: marks[i], text: text, confidence: conf, value: value, suffix: suffix)
        }
    }

    static func stripPrefix(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        for p in ["Page", "page", "PAGE", "Pag", "p.", "p"] where t.hasPrefix(p) {
            t = String(t.dropFirst(p.count)); break
        }
        return t.trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
    }

    /// "9" → (9, ""), "9A" → (9, "A"), "9 A" → (9, "A"); anything else → (nil, "").
    public static func parse(_ text: String) -> (Int?, String) {
        let t = text.replacingOccurrences(of: " ", with: "")
        var digits = "", rest = ""
        for ch in t {
            if rest.isEmpty, ch.isASCII, ch.isNumber { digits.append(ch) } else { rest.append(ch) }
        }
        guard !digits.isEmpty, digits.count <= 3, let v = Int(digits), v > 0 else { return (nil, "") }
        if rest.isEmpty { return (v, "") }
        if rest.count == 1, let c = rest.first, c.isLetter { return (v, rest.uppercased()) }
        return (nil, "")
    }

    static func cgImage(_ gray: Raster, x0: Int, y0: Int, x1: Int, y1: Int, thicken: Bool = false) -> CGImage? {
        let w = x1 - x0, h = y1 - y0
        guard w > 0, h > 0 else { return nil }
        var bytes = [UInt8](repeating: 255, count: w * h)
        for y in 0..<h {
            let src = (y0 + y) * gray.width + x0
            for x in 0..<w { bytes[y * w + x] = gray.data[src + x] }
        }
        // Stretch the contrast: faint gray digits next to the black "Page" were often skipped.
        // The darkest ink becomes black and the paper (the median, as a mark is mostly paper) white.
        let sorted = bytes.sorted()
        let ink = Int(sorted[0]), paper = Int(sorted[sorted.count / 2])
        if paper - ink >= 24 {
            let range = Double(paper - ink)
            for i in bytes.indices {
                let v = min(max((Double(bytes[i]) - Double(ink)) / range, 0), 1)
                bytes[i] = UInt8(255 * v * v)   // squaring darkens anti-aliased edges a little
            }
        }
        if thicken {
            // Half a pixel more ink: each pixel moves halfway to the darkest of its 3 × 3 neighbours.
            let src = bytes
            for y in 0..<h {
                for x in 0..<w {
                    var darkest = src[y * w + x]
                    for ny in max(0, y - 1)...min(h - 1, y + 1) {
                        for nx in max(0, x - 1)...min(w - 1, x + 1) { darkest = min(darkest, src[ny * w + nx]) }
                    }
                    bytes[y * w + x] = UInt8((Int(darkest) + Int(src[y * w + x])) / 2)
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
#endif
