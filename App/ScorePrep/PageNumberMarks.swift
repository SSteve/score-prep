import CoreGraphics
import Foundation
import ScorePrepCore
import ScorePrepPlatform
import SwiftUI

/// How a page's changes are shown on the "after" side (screen only, never exported): dashed red
/// boxes where something is whited out (an old page number, edge marks), a blue box around the new
/// number, an arrow for a move, and inside the boxes an onion skin (removed ink as a faint red
/// ghost, the new number in blue). Holding a key shows one part of it in the same areas
/// (`NumberChangeLayer`).
nonisolated struct PageNumberMarks: Sendable {
    /// A changed part of the page, in page pixels, with its onion skin, its look before the change,
    /// and what is removed and what is added, each on its own.
    struct Patch: Sendable {
        var rect: CGRect
        var ghost: CGImage
        var original: CGImage
        /// The area whited out, with the removed ink in red (opaque).
        var removed: CGImage
        /// The area whited out, with the new number in blue (opaque).
        var added: CGImage
        /// The area whited out, without the new number (opaque).
        var cleaned: CGImage
    }

    static let red: (r: Double, g: Double, b: Double) = (0.85, 0.1, 0.1)
    static let blue: (r: Double, g: Double, b: Double) = (0.1, 0.35, 0.95)

    var patches: [Patch]
    var whiteOuts: [CGRect]
    /// Where each stroke erased by hand is; the selected one's box is solid.
    var erased: [(stroke: EraserStroke, rect: CGRect)]
    var newNumber: CGRect?
    /// For a number moved elsewhere: from the old place to the new.
    var arrow: (from: CGPoint, to: CGPoint)?

    /// The marks for `numbered`, the page with the changes made, against `plain`, the same page
    /// without them, and `cleaned`, the page whited out but without the new number (all three
    /// straightened with `corrections`). `drawing` is the page-number change, if any, and
    /// `artifacts` the edge marks removed (Feature E) and `erasures` the strokes erased by hand
    /// (Feature J) to show.
    init(drawing: PageNumberDrawing?, artifacts: [EdgeArtifact] = [], erasures: [EraserStroke] = [], corrections: [Correction],
         original: Raster, plain: Raster, cleaned: Raster, numbered: Raster) {
        let numberWhiteOuts = drawing.map {
            PageNumberRenderer.whiteOutAreas($0, corrections: corrections, original: original).map(CGRect.init)
        } ?? []
        whiteOuts = numberWhiteOuts + artifacts.map { Self.area($0.box, corrections: corrections) }
        erased = erasures.compactMap { stroke in
            stroke.box.map { (stroke, Self.area($0, corrections: corrections)) }
        }
        // A number placed by hand is shown over the page instead (`ManualNumberView`).
        newNumber = drawing.flatMap {
            $0.manual ? nil : PageNumberRenderer.placement($0, corrections: corrections, page: (plain.width, plain.height)).map { CGRect($0.box) }
        }
        arrow = nil
        if let new = newNumber {
            // A move when the old number is well away from the new one.
            let far = numberWhiteOuts.filter { $0.insetBy(dx: -2 * new.height, dy: -2 * new.height).intersects(new) == false }
            if !far.isEmpty, far.count == numberWhiteOuts.count, let old = far.min(by: { Self.distance($0, new) < Self.distance($1, new) }) {
                let from = CGPoint(x: old.midX, y: old.midY), to = CGPoint(x: new.midX, y: new.midY)
                arrow = (from, to)
            }
        }
        // The patches: every changed area, a little padded, merged where they overlap.
        var areas = whiteOuts + erased.map(\.rect)
        if let new = newNumber {
            let pad = max(3, new.height * 0.2)
            areas.append(new.insetBy(dx: -pad, dy: -pad))
        }
        let bounds = CGRect(x: 0, y: 0, width: plain.width, height: plain.height)
        var merged: [CGRect] = []
        for a in areas.map({ $0.integral.intersection(bounds) }) where !a.isEmpty {
            var r = a
            while let i = merged.firstIndex(where: { $0.intersects(r) }) { r = r.union(merged.remove(at: i)) }
            merged.append(r)
        }
        patches = merged.compactMap { Self.patch($0, plain: plain, cleaned: cleaned, numbered: numbered) }
    }

    /// Where `box` on the original page lands after `corrections`, a little padded.
    private static func area(_ box: PixelRect, corrections: [Correction]) -> CGRect {
        let pad = 3.0
        let corners = [(box.x - pad, box.y - pad), (box.maxX + pad, box.y - pad), (box.x - pad, box.maxY + pad),
                       (box.maxX + pad, box.maxY + pad)].map { Straightener.outputPoint(corrections, x: $0.0, y: $0.1) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        hypot(a.midX - b.midX, a.midY - b.midY)
    }

    private static func patch(_ r: CGRect, plain: Raster, cleaned: Raster, numbered: Raster) -> Patch? {
        let x0 = Int(r.minX), y0 = Int(r.minY), w = Int(r.width), h = Int(r.height)
        guard w > 0, h > 0 else { return nil }
        var ghost = [UInt8](repeating: 0, count: w * h * 4)
        var before = [UInt8](repeating: 0, count: w * h)
        var clean = [UInt8](repeating: 0, count: w * h)
        var removed = [UInt8](repeating: 255, count: w * h * 4)
        var added = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let p = gray(plain, x0 + x, y0 + y), n = gray(numbered, x0 + x, y0 + y)
                let c = gray(cleaned, x0 + x, y0 + y)
                before[y * w + x] = p
                clean[y * w + x] = c
                let o = (y * w + x) * 4
                // Removed and added on their own, against the whited-out page, so old and new
                // ink that overlap each show in full.
                tint(&removed, at: o, paper: c, ink: p, color: red)
                tint(&added, at: o, paper: c, ink: n, color: blue)
                if n > p {
                    // Ink removed: a faint red ghost of it (premultiplied RGBA).
                    let a = Double(n - p) / 255 * 0.45
                    ghost[o] = UInt8(255 * a); ghost[o + 3] = UInt8(255 * a)
                } else if p > n {
                    // Ink added: tinted blue.
                    let a = Double(p - n) / 255 * 0.8
                    ghost[o + 1] = UInt8(90 * a); ghost[o + 2] = UInt8(255 * a); ghost[o + 3] = UInt8(255 * a)
                }
            }
        }
        guard let g = image(ghost, w, h, channels: 4), let b = image(before, w, h, channels: 1),
              let rm = image(removed, w, h, channels: 4), let ad = image(added, w, h, channels: 4),
              let cl = image(clean, w, h, channels: 1) else { return nil }
        return Patch(rect: CGRect(x: x0, y: y0, width: w, height: h), ghost: g, original: b, removed: rm, added: ad, cleaned: cl)
    }

    /// An opaque pixel of `paper`, drawn toward `color` by as much as `ink` is darker than it.
    private static func tint(_ out: inout [UInt8], at o: Int, paper: UInt8, ink: UInt8,
                             color: (r: Double, g: Double, b: Double)) {
        let base = Double(paper)
        let a = ink < paper ? Double(paper - ink) / Double(max(paper, 1)) : 0
        out[o] = UInt8(base * (1 - a) + 255 * color.r * a)
        out[o + 1] = UInt8(base * (1 - a) + 255 * color.g * a)
        out[o + 2] = UInt8(base * (1 - a) + 255 * color.b * a)
        out[o + 3] = 255
    }

    private static func gray(_ r: Raster, _ x: Int, _ y: Int) -> UInt8 {
        let i = (y * r.width + x) * r.channels
        guard r.channels == 3 else { return r.data[i] }
        return UInt8((299 * Int(r.data[i]) + 587 * Int(r.data[i + 1]) + 114 * Int(r.data[i + 2])) / 1000)
    }

    private static func image(_ bytes: [UInt8], _ w: Int, _ h: Int, channels: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let space = channels == 4 ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray()
        let info = channels == 4 ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.none.rawValue
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8 * channels, bytesPerRow: w * channels,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}

nonisolated extension CGRect {
    init(_ r: PixelRect) { self.init(x: r.x, y: r.y, width: r.width, height: r.height) }
}

extension EnvironmentValues {
    /// The number in the page's preview is out of date (just moved, or put back) and the new one is
    /// shown over the page until the next preview is ready.
    @Entry var hidesPreviewNumber = false
}

/// Draws a page's `PageNumberMarks` over the page image shown at `size` (page pixels scaled by
/// `size.width / imageWidth`). Box lines keep their width on screen at any zoom.
struct PageNumberMarksView: View {
    let marks: PageNumberMarks
    var imageWidth: CGFloat
    var size: CGSize
    /// What to show, by the key held.
    var layer: NumberChangeLayer
    @Environment(\.selectedErasure) private var selectedErasure
    @Environment(\.hidesPreviewNumber) private var hidesNumber

    private static let red = Color(red: PageNumberMarks.red.r, green: PageNumberMarks.red.g, blue: PageNumberMarks.red.b)
    static let blue = Color(red: PageNumberMarks.blue.r, green: PageNumberMarks.blue.g,
                                    blue: PageNumberMarks.blue.b)

    var body: some View {
        let s = size.width / imageWidth
        ZStack(alignment: .topLeading) {
            ForEach(marks.patches.indices, id: \.self) { i in
                let p = marks.patches[i]
                Image(decorative: image(of: p), scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: p.rect.width * s, height: p.rect.height * s)
                    .offset(x: p.rect.minX * s, y: p.rect.minY * s)
            }
            if layer != .asItWas {
                Canvas { context, _ in
                    let pad: CGFloat = 3
                    if layer != .added {
                        for r in marks.whiteOuts {
                            context.stroke(Path(scaled(r, s).insetBy(dx: -pad, dy: -pad)), with: .color(Self.red),
                                           style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        }
                        for (stroke, r) in marks.erased {
                            context.stroke(Path(scaled(r, s).insetBy(dx: -pad, dy: -pad)), with: .color(Self.red),
                                           style: StrokeStyle(lineWidth: 2, dash: stroke == selectedErasure ? [] : [6, 4]))
                        }
                    }
                    if layer != .removed {
                        if let r = marks.newNumber, !hidesNumber {
                            context.stroke(Path(scaled(r, s).insetBy(dx: -pad - 2, dy: -pad - 2)),
                                           with: .color(Self.blue), lineWidth: 2)
                        }
                        if let arrow = marks.arrow, !hidesNumber { drawArrow(arrow, scale: s, in: context) }
                    }
                }
                .frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func image(of p: PageNumberMarks.Patch) -> CGImage {
        if hidesNumber, layer == .marked || layer == .added, let number = marks.newNumber, p.rect.intersects(number) {
            return p.cleaned
        }
        return switch layer {
        case .marked: p.ghost
        case .asItWas: p.original
        case .removed: p.removed
        case .added: p.added
        }
    }

    private func scaled(_ r: CGRect, _ s: CGFloat) -> CGRect {
        CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s)
    }

    /// A dashed arrow from the old place to the new, starting and ending a little outside the boxes.
    private func drawArrow(_ arrow: (from: CGPoint, to: CGPoint), scale s: CGFloat, in context: GraphicsContext) {
        let a = CGPoint(x: arrow.from.x * s, y: arrow.from.y * s), b = CGPoint(x: arrow.to.x * s, y: arrow.to.y * s)
        let length = hypot(b.x - a.x, b.y - a.y)
        let gap: CGFloat = 18
        guard length > 3 * gap else { return }
        let ux = (b.x - a.x) / length, uy = (b.y - a.y) / length
        let start = CGPoint(x: a.x + ux * gap, y: a.y + uy * gap), end = CGPoint(x: b.x - ux * gap, y: b.y - uy * gap)
        var line = Path()
        line.move(to: start)
        line.addLine(to: end)
        context.stroke(line, with: .color(Self.blue), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
        var head = Path()
        let size: CGFloat = 10
        head.move(to: end)
        head.addLine(to: CGPoint(x: end.x - ux * size - uy * size * 0.6, y: end.y - uy * size + ux * size * 0.6))
        head.addLine(to: CGPoint(x: end.x - ux * size + uy * size * 0.6, y: end.y - uy * size - ux * size * 0.6))
        head.closeSubpath()
        context.fill(head, with: .color(Self.blue))
    }
}
