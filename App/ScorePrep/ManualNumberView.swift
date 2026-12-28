import CoreGraphics
import CoreText
import ScorePrepCore
import ScorePrepPlatform
import SwiftUI

/// A page number whose place a person decides (Feature I), shown on the "after" side in green: a
/// best guess to drag into place, or a number already placed. Or one the program adds, moves or replaces by itself,
/// which is part of the page's preview (in blue) and turns green when it is dragged. It floats over the page's preview
/// rather than being drawn into it, so moving it is immediate; the export draws it in the same place.
struct ManualNumber {
    enum State {
        /// Only a guess, which isn't exported until it has been placed.
        case guess
        /// Placed by a person.
        case placed
        /// Where the program puts it; dragging it makes it `placed`.
        case automatic
    }

    var drawing: PageNumberDrawing
    var state: State
    /// Whether the page's preview shows it. An automatic number just put back isn't in it yet.
    var isInPreview = false
    /// Called with the new place when the number has been dragged; nil if it can't be moved here.
    var onMove: ((PageNumberPlacement) -> Void)?
}

struct ManualNumberView: View {
    let number: ManualNumber
    /// The corrections the page shown was straightened with, and its size in pixels.
    let corrections: [Correction]
    let pixelSize: CGSize
    /// The page's size on screen.
    let size: CGSize
    /// The part of the page left of this (on screen) is covered by the original in a swipe
    /// comparison: a number wholly under it can't be dragged.
    var hiddenBefore: CGFloat = 0

    /// A drag in progress, of the drawing it began with: once the page has the new place, the
    /// drawing differs and the drag no longer counts, so the number doesn't jump back in between.
    @State private var drag: Drag?

    private struct Drag: Equatable {
        var drawing: PageNumberDrawing
        var translation: CGSize
        var isActive: Bool
    }

    static let green = Color(red: 0, green: 0.55, blue: 0.2)
    /// Room around the number for its box and for grabbing it, on screen.
    private static let pad: CGFloat = 8

    var body: some View {
        // Forget a finished drag once the number has its new place, so undoing back to the old
        // place doesn't bring the drag back too.
        ZStack(alignment: .topLeading) { placedNumber }
            .onChange(of: number.drawing) { drag = nil }
    }

    @ViewBuilder
    private var placedNumber: some View {
        let s = size.width / pixelSize.width
        let page = (width: Int(pixelSize.width), height: Int(pixelSize.height))
        let current = drag.flatMap { $0.drawing == number.drawing ? $0 : nil }
        if s > 0,
           let fontSize = PageNumberRenderer.placement(number.drawing, corrections: corrections, page: page)?.fontSize,
           let box = PageNumberRenderer.movedBox(number.drawing, dx: (current?.translation.width ?? 0) / s,
                                                 dy: (current?.translation.height ?? 0) / s,
                                                 corrections: corrections, page: page) {
            let width = box.width * s + 2 * Self.pad, height = box.height * s + 2 * Self.pad
            let visible = box.maxX * s + Self.pad > hiddenBefore
            Canvas { context, _ in
                // The preview shows an automatic number until it is dragged.
                if number.state != .automatic || current != nil {
                    draw(in: context, box: box, fontSize: fontSize, scale: s, color: Self.green)
                } else if !number.isInPreview {
                    draw(in: context, box: box, fontSize: fontSize, scale: s, color: PageNumberMarksView.blue)
                }
            }
                .frame(width: width, height: height)
                .contentShape(Rectangle())
                .pointerStyle(current?.isActive == true ? .grabActive : .grabIdle)
                .gesture(dragGesture(scale: s, page: page))
                .allowsHitTesting(number.onMove != nil && (visible || current?.isActive == true))
                .help(number.state == .guess ? "Drag the page number into place" : "Drag to move the page number")
                .accessibilityElement()
                .accessibilityLabel("Page number \(number.drawing.text)")
                .accessibilityValue(accessibilityState)
                .offset(x: box.x * s - Self.pad, y: box.y * s - Self.pad)
        }
    }

    private var accessibilityState: String {
        switch number.state {
        case .guess: "Not placed yet"
        case .placed: "Placed by you"
        case .automatic: "Placed automatically"
        }
    }

    private func dragGesture(scale s: CGFloat, page: (width: Int, height: Int)) -> some Gesture {
        // Measured in the window: the number itself moves under the pointer.
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { drag = Drag(drawing: number.drawing, translation: $0.translation, isActive: true) }
            .onEnded { value in
                drag = Drag(drawing: number.drawing, translation: value.translation, isActive: false)
                if let place = PageNumberRenderer.placement(moving: number.drawing, dx: value.translation.width / s,
                                                            dy: value.translation.height / s,
                                                            corrections: corrections, page: page) {
                    number.onMove?(place)
                }
            }
    }

    /// The number as `PageNumberRenderer.drawNumber` draws it, in `color`, with a box around it:
    /// dashed while it is only a guess.
    private func draw(in context: GraphicsContext, box: PixelRect, fontSize: Double, scale s: CGFloat, color: Color) {
        let font = CTFontCreateWithName(number.drawing.font as CFString, fontSize * s, nil)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true] as CFDictionary
        if let text = CFAttributedStringCreate(nil, number.drawing.text as CFString, attributes) {
            let line = CTLineCreateWithAttributedString(text)
            let ink = CTLineGetImageBounds(line, nil)
            context.withCGContext { cg in
                cg.setFillColor(NSColor(color).cgColor)
                // The canvas's y grows downwards; glyphs' upwards.
                cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                cg.textPosition = CGPoint(x: Self.pad - ink.minX, y: Self.pad + box.height * s)
                CTLineDraw(line, cg)
            }
        }
        let outline = CGRect(x: 0, y: 0, width: box.width * s + 2 * Self.pad, height: box.height * s + 2 * Self.pad)
            .insetBy(dx: 2, dy: 2)
        context.stroke(Path(outline), with: .color(color),
                       style: StrokeStyle(lineWidth: 2, dash: number.state == .guess ? [6, 4] : []))
    }
}

/// The number over its page, hidden while a key held shows the page without it (Space, ←).
struct ManualNumberOverlay: View {
    let number: ManualNumber
    let corrections: [Correction]
    let pixelSize: CGSize
    let size: CGSize
    var hiddenBefore: CGFloat = 0
    @Environment(\.numberChangeLayer) private var layer

    var body: some View {
        if layer == .marked || layer == .added {
            ManualNumberView(number: number, corrections: corrections, pixelSize: pixelSize, size: size,
                             hiddenBefore: hiddenBefore)
        }
    }
}
