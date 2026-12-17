#if canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import ScorePrepCore
import ScorePrepPlatform
import UniformTypeIdentifiers

/// Before/after images of page-number changes, for checking `straighten --page-numbers` by eye.
enum PageNumberReviewImages {
    /// Writes `blocked.json`: the numbers that would have been drawn but for something in the way.
    static func writeBlocked(_ blocked: [PageNumberDrawing?], to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let byPage = Dictionary(uniqueKeysWithValues: blocked.enumerated().compactMap { i, d in d.map { (String(i + 1), $0) } })
        try encoder.encode(byPage).write(to: dir.appendingPathComponent("blocked.json"))
    }

    /// For each page in `pages`, writes `page-NNN.png`: the top of the input page above the top of
    /// the output page, at full resolution.
    static func write(input: URL, output: URL, drawings: [PageNumberDrawing?], pages: [Int], to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let byPage = Dictionary(uniqueKeysWithValues: drawings.enumerated().compactMap { i, d in d.map { (String(i + 1), $0) } })
        try encoder.encode(byPage).write(to: dir.appendingPathComponent("drawings.json"))
        let before = try ScanPDF(url: input), after = try ScanPDF(url: output)
        for n in pages {
            guard case .image(let a) = before.content(ofPage: n), case .image(let b) = after.content(ofPage: n),
                  let ia = PageImageCodec.cgImage(a), let ib = PageImageCodec.cgImage(b) else { continue }
            let w = ia.width
            // The top band, down to a little below the number.
            let d = drawings.indices.contains(n - 1) ? drawings[n - 1] : nil
            let bottom = d.map { $0.baselineY + 6 * $0.digitHeight } ?? Double(ia.height) * 0.12
            let h = min(ia.height, max(Int(bottom), Int(Double(ia.height) * 0.08)))
            let gap = 12
            guard let ctx = CGContext(data: nil, width: w, height: 2 * h + gap, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.2, blue: 0.2, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: 2 * h + gap))
            // Core Graphics' origin is at the bottom: the input goes on top.
            if let top = ia.cropping(to: CGRect(x: 0, y: 0, width: w, height: h)) {
                ctx.draw(top, in: CGRect(x: 0, y: h + gap, width: w, height: h))
            }
            if let top = ib.cropping(to: CGRect(x: 0, y: 0, width: min(w, ib.width), height: h)) {
                ctx.draw(top, in: CGRect(x: 0, y: 0, width: min(w, ib.width), height: h))
            }
            guard let image = ctx.makeImage(),
                  let dest = CGImageDestinationCreateWithURL(
                      dir.appendingPathComponent(String(format: "page-%03d.png", n)) as CFURL,
                      UTType.png.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(dest, image, nil)
            CGImageDestinationFinalize(dest)
        }
    }
}
#endif
