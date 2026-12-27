#if canImport(CoreText) && canImport(CoreGraphics)
import CoreGraphics
import CoreText
import Foundation

/// Draws a song's cover page (Feature C): its title in bold, centered, always at the same height
/// and size. Long titles wrap; only a word too wide for the page makes the text smaller.
enum CoverPage {
    static let fontName = "Helvetica-Bold"
    static let fontSize = 32.0
    /// Where the text starts, as a fraction of the page's height from the top.
    static let top = 0.2
    /// Side margins, in points.
    static let margin = 30.0

    static func draw(_ title: String, in ctx: CGContext, page: CGRect) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let width = max(page.width - 2 * margin, page.width / 2)
        let widest = title.split(whereSeparator: \.isWhitespace).map {
            CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text(String($0), size: fontSize)), nil, nil, nil)
        }.max() ?? 0
        let size = widest > width ? fontSize * width / widest * 0.99 : fontSize
        let setter = CTFramesetterCreateWithAttributedString(text(title, size: size))
        let area = CGRect(x: page.midX - width / 2, y: page.minY, width: width, height: page.height * (1 - top))
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.setFillColor(gray: 0, alpha: 1)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: area, transform: nil), nil), ctx)
        ctx.restoreGState()
    }

    private static func text(_ string: String, size: Double) -> NSAttributedString {
        var alignment = CTTextAlignment.center
        let style = withUnsafeBytes(of: &alignment) { bytes in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: bytes.count, value: bytes.baseAddress!)
            return CTParagraphStyleCreate(&setting, 1)
        }
        return NSAttributedString(string: string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(fontName as CFString, size, nil),
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): style,
        ])
    }
}
#endif
