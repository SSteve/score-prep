#if canImport(CoreText) && canImport(CoreGraphics)
import CoreGraphics
import CoreText
import Foundation
import ScorePrepCore

/// Measures how printed page numbers look, and makes the page-number changes (B2): whites out
/// old numbers and draws new ones in a matching font.
///
/// White-outs are made on the original page, before straightening, where the marks were found.
/// The new number is drawn after straightening, upright, at the place its anchor moves to, so it
/// sits level like the straightened music.
public enum PageNumberRenderer {
    // MARK: Measuring printed numbers

    /// How a mark reading `text` looks on `gray` (single channel): its ink level and how closely
    /// each of `PageNumberLayout.fonts` matches it.
    public static func style(of mark: MarginMark, text: String, in gray: Raster) -> MarkStyle {
        let pad = max(3, mark.height / 4)
        let x0 = mark.x - pad, y0 = mark.y - pad, w = mark.width + 2 * pad, h = mark.height + 2 * pad
        var values = [UInt8](repeating: 255, count: w * h)
        var inside: [UInt8] = []
        for y in 0..<h {
            for x in 0..<w {
                let sx = x0 + x, sy = y0 + y
                guard sx >= 0, sy >= 0, sx < gray.width, sy < gray.height else { continue }
                let v = gray.data[sy * gray.width + sx]
                values[y * w + x] = v
                if x >= pad, y >= pad, x < w - pad, y < h - pad { inside.append(v) }
            }
        }
        // Shapes, not gray levels: the scan is thresholded halfway between its ink and its paper,
        // which keeps the strokes' width under the scanner's blur (comparing gray made every
        // number look bold), and the font's rendering at half coverage.
        let sortedInside = inside.sorted(), sortedAll = values.sorted()
        let ink = sortedInside.isEmpty ? 40 : Double(sortedInside[sortedInside.count / 20])
        let paper = Double(sortedAll[sortedAll.count * 9 / 10])
        let mid = (ink + paper) / 2
        let shape = values.map { Double($0) < mid ? Float(1) : 0 }
        var scores: [String: Double] = [:]
        for font in PageNumberLayout.fonts {
            let drawn = coverage(text, font: font, inkHeight: Double(mark.height), width: w, height: h)
            scores[font] = similarity(shape, drawn.map { $0 >= 0.5 ? 1 : 0 }, w, h)
        }
        // The ink's color: the darker third of the mark's ink pixels (stroke centers, not edges).
        let inkPixels = sortedInside.filter { Double($0) < mid }
        let level = inkPixels.isEmpty ? 40 : Double(inkPixels[inkPixels.count / 3])
        return MarkStyle(fontScores: scores, ink: level)
    }

    /// `text` in `font`, scaled so its ink is `inkHeight` high and centered in a w × h grid, as
    /// coverage (0–1), rows top to bottom.
    static func coverage(_ text: String, font: String, inkHeight: Double, width w: Int, height h: Int) -> [Float] {
        let line = makeLine(text, font: font, size: 100)
        let ink = CTLineGetImageBounds(line, nil)
        guard ink.height > 0, let ctx = grayContext(w, h) else { return [Float](repeating: 0, count: w * h) }
        let s = inkHeight / ink.height
        ctx.translateBy(x: Double(w) / 2 - ink.midX * s, y: Double(h) / 2 - ink.midY * s)
        ctx.scaleBy(x: s, y: s)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        return readCoverage(ctx, w, h)
    }

    /// 1 − (Σ|a − b|) / (Σa + Σb) on slightly blurred grids: 1 for identical ink, 0 for none shared.
    static func similarity(_ a: [Float], _ b: [Float], _ w: Int, _ h: Int) -> Double {
        let ba = blur(a, w, h), bb = blur(b, w, h)
        var d: Float = 0, t: Float = 0
        for i in ba.indices { d += abs(ba[i] - bb[i]); t += ba[i] + bb[i] }
        return Double(1 - d / max(t, 1e-6))
    }

    static func blur(_ a: [Float], _ w: Int, _ h: Int) -> [Float] {
        var o = a
        for y in 0..<h {
            for x in 0..<w {
                var s: Float = 0, n: Float = 0
                for ny in max(0, y - 1)...min(h - 1, y + 1) {
                    for nx in max(0, x - 1)...min(w - 1, x + 1) { s += a[ny * w + nx]; n += 1 }
                }
                o[y * w + x] = s / n
            }
        }
        return o
    }

    // MARK: Changing the page

    /// The page's corrections, as `Straightener.corrections`, with the page moved (`inkOffset`)
    /// to keep on it the page as it will be: `artifacts` (Feature E) and `numbering`'s old number
    /// whited out, which needn't stay on the page, and its new number, which must. A number placed
    /// by hand doesn't count, as the page would move under it; if the program could add it by itself,
    /// its `automaticPlace` counts instead, so the page stays where it was. `analysis` is the page's analysis if
    /// already made.
    public static func corrections(for image: Raster, options: StraightenOptions, numbering: PageNumberDrawing?,
                                   artifacts: [EdgeArtifact] = [], analysis: PageAnalysis? = nil)
        -> (corrections: [Correction], report: PageReport, analysis: PageAnalysis)
    {
        var numbering = numbering
        if let place = numbering?.automaticPlace, numbering?.manual == true {
            numbering?.side = place.side
            numbering?.outerX = place.outerX
            numbering?.baselineY = place.baselineY
        } else if numbering?.manual == true {
            numbering = nil
        }
        guard numbering != nil || !artifacts.isEmpty else {
            return Straightener.corrections(for: image, options: options, analysis: analysis)
        }
        var changed = image
        EdgeArtifacts.whiteOut(artifacts, in: &changed)
        if let numbering { whiteOut(numbering, in: &changed) }
        var ink = Binarizer.inkMask(changed)
        if let box = numbering?.approximateBox {
            let x0 = max(0, Int(box.x.rounded(.down))), x1 = min(ink.width, Int(box.maxX.rounded(.up)))
            let y0 = max(0, Int(box.y.rounded(.down))), y1 = min(ink.height, Int(box.maxY.rounded(.up)))
            for y in y0..<max(y0, y1) { for x in x0..<max(x0, x1) { ink.bits[y * ink.width + x] = 1 } }
        }
        return Straightener.corrections(for: image, options: options, edgeInk: ink, analysis: analysis)
    }

    /// The page as exported: `artifacts` (Feature E), `numbering`'s old number and what `erasures`
    /// cover (Feature J) whited out on the original, then straightened with `corrections`, then the
    /// number drawn. With none of them, `image` itself. Erasures have no say in `corrections`: the
    /// page must not move under the eraser.
    public static func render(_ image: Raster, corrections: [Correction], numbering: PageNumberDrawing?,
                              artifacts: [EdgeArtifact] = [], erasures: [EraserStroke] = []) -> Raster {
        renderReportingChange(image, corrections: corrections, numbering: numbering, artifacts: artifacts,
                              erasures: erasures).page
    }

    /// As `render`, and whether `numbering` changed any pixel (false if, say, its font couldn't
    /// draw and there was nothing to white out), and whether `artifacts` did.
    public static func renderReportingChange(_ image: Raster, corrections: [Correction], numbering: PageNumberDrawing?,
                                             artifacts: [EdgeArtifact] = [], erasures: [EraserStroke] = [])
        -> (page: Raster, numberingChanged: Bool, artifactsChanged: Bool) {
        let stages = renderStages(image, corrections: corrections, numbering: numbering, artifacts: artifacts,
                                  erasures: erasures)
        return (stages.page, stages.numberingChanged, stages.artifactsChanged)
    }

    /// As `renderReportingChange`, and also `cleaned`: the page whited out and straightened, before
    /// the number is drawn (the app shows what is removed and what is added on their own). Without
    /// `drawsNumber`, `page` has no number either: the app shows one placed by hand over the page.
    public static func renderStages(_ image: Raster, corrections: [Correction], numbering: PageNumberDrawing?,
                                    artifacts: [EdgeArtifact] = [], erasures: [EraserStroke] = [],
                                    drawsNumber: Bool = true)
        -> (cleaned: Raster, page: Raster, numberingChanged: Bool, artifactsChanged: Bool) {
        var cleaned = image
        var changed = false
        let artifactsChanged = EdgeArtifacts.whiteOut(artifacts, in: &cleaned)
        if let numbering { changed = whiteOut(numbering, in: &cleaned) }
        Eraser.whiteOut(erasures, in: &cleaned)
        if !corrections.isEmpty { cleaned = Straightener.apply(corrections, to: cleaned) }
        var page = cleaned
        if drawsNumber, let numbering, drawNumber(numbering, corrections: corrections, on: &page) { changed = true }
        return (cleaned, page, changed, artifactsChanged)
    }

    /// Whites out `drawing`'s areas on the original page (before straightening). Returns whether
    /// any pixel changed.
    @discardableResult
    public static func whiteOut(_ drawing: PageNumberDrawing, in image: inout Raster) -> Bool {
        var areas = paddedWhiteOuts(drawing)
        if let area = drawing.cutOffArea { areas += cutOffRemains(in: area, of: image, limit: drawing.remainsLimit) }
        var changed = false
        for area in areas where fill(area, in: &image) { changed = true }
        return changed
    }

    /// `drawing`'s white-outs, padded to catch the ink's soft edges, but for a letter removal
    /// never into the digits that stay.
    static func paddedWhiteOuts(_ drawing: PageNumberDrawing) -> [PixelRect] {
        drawing.whiteOuts.map { r in
            var p = padded(r, by: max(2, r.height * 0.2))
            if drawing.text.isEmpty, r.x > drawing.outerX {
                let x0 = max(p.x, drawing.outerX + 1)
                p = PixelRect(x: x0, y: p.y, width: p.maxX - x0, height: p.height)
            }
            return p
        }
    }

    /// Draws `drawing`'s number on the straightened page. `corrections` are the ones the page
    /// was straightened with (empty if it wasn't), so the number lands where its anchor went.
    /// Returns whether any pixel changed.
    @discardableResult
    public static func drawNumber(_ drawing: PageNumberDrawing, corrections: [Correction], on image: inout Raster) -> Bool {
        guard !drawing.text.isEmpty,
              let placed = placement(drawing, corrections: corrections, page: (image.width, image.height)) else { return false }
        let box = placed.box
        let x0 = Int(box.x.rounded(.down)) - 2, y0 = Int(box.y.rounded(.down)) - 2
        let w = Int(box.width.rounded(.up)) + 5, h = Int(box.height.rounded(.up)) + 5
        guard w > 0, h > 0, let ctx = grayContext(w, h) else { return false }
        // Glyph space has y up; the bitmap's first row is the top.
        let line = makeLine(drawing.text, font: drawing.font, size: placed.fontSize)
        let ink = CTLineGetImageBounds(line, nil)
        ctx.textPosition = CGPoint(x: box.x - Double(x0) - ink.minX, y: Double(y0 + h) - (box.maxY))
        CTLineDraw(line, ctx)
        let cover = readCoverage(ctx, w, h)
        let inkLevel = Float(drawing.ink), ch = image.channels
        var changed = false
        for y in 0..<h {
            let iy = y0 + y
            guard iy >= 0, iy < image.height else { continue }
            for x in 0..<w {
                let ix = x0 + x
                guard ix >= 0, ix < image.width else { continue }
                let a = cover[y * w + x]
                guard a > 0 else { continue }
                for c in 0..<ch {
                    let i = (iy * image.width + ix) * ch + c
                    let v = Float(image.data[i])
                    // Darken only: the number never lightens what is under it.
                    let new = UInt8(min(v, v * (1 - a) + inkLevel * a).rounded())
                    if new != image.data[i] { image.data[i] = new; changed = true }
                }
            }
        }
        return changed
    }

    /// Where the number goes on the straightened page: its ink box and the font size giving
    /// the right digit height. With `page`, the box is kept a pixel inside it: straightening can
    /// carry a number placed near the top edge off it (a corner rises by up to ~17 px), which
    /// the page's move (`corrections(for:options:numbering:)`) usually prevents, but not always.
    public static func placement(_ drawing: PageNumberDrawing, corrections: [Correction],
                                 page: (width: Int, height: Int)? = nil) -> (box: PixelRect, fontSize: Double)? {
        guard !drawing.text.isEmpty else { return nil }
        let unit = makeLine(drawing.text, font: drawing.font, size: 100)
        let ink = CTLineGetImageBounds(unit, nil)
        let digits = CTLineGetImageBounds(makeLine("0123456789", font: drawing.font, size: 100), nil)
        guard ink.width > 0, digits.height > 0 else { return nil }
        // Size from the digits' common height, so "1" and "7" come out as tall as other numbers.
        let size = 100 * drawing.digitHeight / digits.height
        let width = ink.width * size / 100, height = drawing.digitHeight
        let anchor = Straightener.outputPoint(corrections, x: drawing.outerX, y: drawing.baselineY)
        var x = drawing.side == .right ? anchor.x - width : anchor.x
        var y = anchor.y - height
        if let page {
            x = min(max(x, 1), Double(page.width) - 1 - width)
            y = min(max(y, 1), Double(page.height) - 1 - height)
        }
        return (PixelRect(x: x, y: y, width: width, height: height), size)
    }

    /// The place on the original page for `drawing`'s number once its box, on the straightened
    /// page, is moved by (dx, dy): dragged by hand in the app. The number is kept on the page.
    public static func placement(moving drawing: PageNumberDrawing, dx: Double, dy: Double, corrections: [Correction],
                                 page: (width: Int, height: Int)) -> PageNumberPlacement? {
        guard let box = movedBox(drawing, dx: dx, dy: dy, corrections: corrections, page: page) else { return nil }
        let p = Straightener.originalPoint(corrections, x: drawing.side == .right ? box.maxX : box.x, y: box.maxY)
        return PageNumberPlacement(side: drawing.side, outerX: p.x, baselineY: p.y)
    }

    /// `drawing`'s box on the straightened page, moved by (dx, dy) but kept on the page.
    public static func movedBox(_ drawing: PageNumberDrawing, dx: Double, dy: Double, corrections: [Correction],
                                page: (width: Int, height: Int)) -> PixelRect? {
        guard var box = placement(drawing, corrections: corrections, page: page)?.box else { return nil }
        box.x = min(max(box.x + dx, 1), Double(page.width) - 1 - box.width)
        box.y = min(max(box.y + dy, 1), Double(page.height) - 1 - box.height)
        return box
    }

    /// Where `drawing`'s white-outs are after straightening, for showing them (padded as whited out).
    public static func whiteOutAreas(_ drawing: PageNumberDrawing, corrections: [Correction], original: Raster?)
        -> [PixelRect] {
        var areas = paddedWhiteOuts(drawing)
        if let area = drawing.cutOffArea, let original {
            areas += cutOffRemains(in: area, of: original, limit: drawing.remainsLimit)
        }
        return areas.map { r in
            let corners = [(r.x, r.y), (r.maxX, r.y), (r.x, r.maxY), (r.maxX, r.maxY)]
                .map { Straightener.outputPoint(corrections, x: $0.0, y: $0.1) }
            let xs = corners.map(\.x), ys = corners.map(\.y)
            return PixelRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
    }

    static func padded(_ r: PixelRect, by p: Double) -> PixelRect {
        PixelRect(x: r.x - p, y: r.y - p, width: r.width + 2 * p, height: r.height + 2 * p)
    }

    /// Fills `area` with the paper color around it. Returns whether any pixel changed.
    @discardableResult
    static func fill(_ area: PixelRect, in image: inout Raster) -> Bool {
        let x0 = max(0, Int(area.x.rounded(.down))), y0 = max(0, Int(area.y.rounded(.down)))
        let x1 = min(image.width, Int(area.maxX.rounded(.up))), y1 = min(image.height, Int(area.maxY.rounded(.up)))
        guard x0 < x1, y0 < y1 else { return false }
        let ch = image.channels
        let paper = paperColor(around: (x0, y0, x1, y1), in: image)
        var changed = false
        for y in y0..<y1 {
            for x in x0..<x1 {
                for c in 0..<ch {
                    let i = (y * image.width + x) * ch + c
                    if image.data[i] != paper[c] { image.data[i] = paper[c]; changed = true }
                }
            }
        }
        return changed
    }

    /// The paper color in a ring around a box: per channel, the median of the ring's lighter
    /// half (ink in the ring doesn't darken it).
    static func paperColor(around b: (Int, Int, Int, Int), in image: Raster) -> [UInt8] {
        let ring = 4, ch = image.channels
        var samples = [[UInt8]](repeating: [], count: ch)
        let (x0, y0, x1, y1) = b
        for y in max(0, y0 - ring)..<min(image.height, y1 + ring) {
            for x in max(0, x0 - ring)..<min(image.width, x1 + ring) where x < x0 || x >= x1 || y < y0 || y >= y1 {
                for c in 0..<ch { samples[c].append(image.data[(y * image.width + x) * ch + c]) }
            }
        }
        return samples.map { s in
            guard !s.isEmpty else { return 255 }
            let sorted = s.sorted()
            return sorted[sorted.count * 3 / 4]
        }
    }

    /// Boxes of small ink components that touch the top edge inside `area`, each within `limit`
    /// (`PageNumberDrawing.remainsLimit`): the remains of a number the scanner cut off, not a
    /// note or anything else that happens to reach the edge. `InkGrid.edgeRemains` finds the
    /// same in the layout.
    static func cutOffRemains(in area: PixelRect, of image: Raster, limit: (width: Double, height: Double)) -> [PixelRect] {
        let gray = image.grayscale()
        let x0 = max(0, Int(area.x)), x1 = min(gray.width, Int(area.maxX))
        let y1 = min(gray.height, Int(area.maxY))
        guard x0 < x1, y1 > 1 else { return [] }
        let paper = Int(paperColor(around: (x0, 0, x1, 1), in: gray)[0])
        let threshold = UInt8(max(0, min(215, paper - 55)))
        func isInk(_ x: Int, _ y: Int) -> Bool { gray.data[y * gray.width + x] < threshold }
        var seen = Set<Int>()
        var boxes: [PixelRect] = []
        for sx in x0..<x1 where isInk(sx, 0) && !seen.contains(sx) {
            // Flood fill (8-connected) inside the area.
            var stack = [(sx, 0)], minX = sx, maxX = sx, maxY = 0, escaped = false
            seen.insert(sx)
            while let (x, y) = stack.popLast() {
                minX = min(minX, x); maxX = max(maxX, x); maxY = max(maxY, y)
                for dy in -1...1 {
                    for dx in -1...1 {
                        let nx = x + dx, ny = y + dy
                        guard ny >= 0, nx >= 0, nx < gray.width, ny < gray.height, isInk(nx, ny) else { continue }
                        if nx < x0 || nx >= x1 || ny >= y1 { escaped = true; continue }
                        let key = ny * gray.width + nx
                        if seen.insert(key).inserted { stack.append((nx, ny)) }
                    }
                }
            }
            // Only small marks wholly inside the area, never music or text running into it.
            if !escaped, maxY < y1 - 1, Double(maxX - minX + 1) <= limit.width, Double(maxY + 1) <= limit.height {
                boxes.append(padded(PixelRect(x: Double(minX), y: 0, width: Double(maxX - minX + 1), height: Double(maxY + 1)), by: 2))
            }
        }
        return boxes
    }

    // MARK: Core Text helpers

    static func makeLine(_ text: String, font: String, size: Double) -> CTLine {
        let f = CTFontCreateWithName(font as CFString, size, nil)
        let attrs = [NSAttributedString.Key(kCTFontAttributeName as String): f] as [NSAttributedString.Key: Any]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    }

    static func grayContext(_ w: Int, _ h: Int) -> CGContext? {
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.setShouldSmoothFonts(false)
        return ctx
    }

    /// Ink coverage (0–1) of a gray context drawn black on white, rows top to bottom.
    static func readCoverage(_ ctx: CGContext, _ w: Int, _ h: Int) -> [Float] {
        guard let data = ctx.data else { return [Float](repeating: 0, count: w * h) }
        let p = data.assumingMemoryBound(to: UInt8.self)
        return (0..<(w * h)).map { 1 - Float(p[$0]) / 255 }
    }
}
#endif
