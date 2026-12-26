import AppKit
import ScorePrepCore
import SwiftUI

/// Erasing by hand on the "after" side (Feature J). Strokes are saved on the original page; the
/// ones the preview doesn't have yet are drawn over it in the paper's color, so erasing shows at once.
struct PageEraser {
    /// Strokes saved but not yet part of the preview.
    var pending: [EraserStroke]
    /// Where the page's last stroke ended, for Shift-click.
    var last: PagePoint?
    /// The brush's width in page pixels.
    var width: Double
    /// The page's paper color (gray or RGB).
    var paper: [UInt8]
    /// Whether the size slider is being dragged: the brush is then shown on the page (`BrushSizePreview`).
    var isSizing = false
    /// Called with a finished stroke; nil when not in erase mode.
    var onErase: ((EraserStroke) -> Void)?

    static let widthRange = 4.0...200.0

    /// One step wider or narrower, by about a fifth.
    static func wider(_ width: Double) -> Double { min(max(width * 1.2, width + 1).rounded(), widthRange.upperBound) }
    static func narrower(_ width: Double) -> Double { max(min(width / 1.2, width - 1).rounded(), widthRange.lowerBound) }
}

/// The eraser over the corrected page: its brush, the stroke being drawn and the pending ones.
/// Dragging erases freehand, Shift-dragging in a straight line, and Shift-clicking in a straight
/// line from where the last stroke ended.
struct EraserOverlay: View {
    let eraser: PageEraser
    /// The corrections the page shown was straightened with, and its size in pixels.
    let corrections: [Correction]
    let pixelSize: CGSize
    /// The page's size on screen.
    let size: CGSize
    /// The part of the page left of this (on screen) is covered by the original in a swipe
    /// comparison: a stroke can't start there.
    var hiddenBefore: CGFloat = 0

    /// The stroke being drawn, in page pixels on the straightened page.
    @State private var drawing: [CGPoint] = []
    @State private var pointer: CGPoint?
    @Environment(\.numberChangeLayer) private var layer

    /// A Shift-press that moves less than this (on screen) is a click, not a line of its own.
    private static let clickDistance: CGFloat = 4

    var body: some View {
        let s = size.width / pixelSize.width
        ZStack(alignment: .topLeading) {
            if layer != .asItWas {
                ForEach(eraser.pending.indices, id: \.self) { i in
                    let stroke = eraser.pending[i]
                    line(stroke.points.map { p in
                        let q = Straightener.outputPoint(corrections, x: p.x, y: p.y)
                        return CGPoint(x: q.x, y: q.y)
                    }, width: 2 * stroke.radius, scale: s)
                }
                line(drawing, width: eraser.width, scale: s)
            }
            if eraser.onErase != nil, let pointer {
                let d = eraser.width * s
                BrushOutline(diameter: d)
                    .offset(x: pointer.x - d / 2, y: pointer.y - d / 2)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .pointerStyle(.rectSelection)
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): pointer = location.x >= hiddenBefore ? location : nil
            case .ended: pointer = nil
            }
        }
        .gesture(stroke(scale: s))
        .allowsHitTesting(eraser.onErase != nil)
        .accessibilityHidden(true)
    }

    private func line(_ points: [CGPoint], width: Double, scale s: CGFloat) -> some View {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: CGPoint(x: first.x * s, y: first.y * s))
            // A click is a line too short to see; its round ends make the dot.
            if points.count == 1 { path.addLine(to: CGPoint(x: first.x * s + 0.01, y: first.y * s)) }
            for p in points.dropFirst() { path.addLine(to: CGPoint(x: p.x * s, y: p.y * s)) }
        }
        .stroke(paperColor, style: StrokeStyle(lineWidth: width * s, lineCap: .round, lineJoin: .round))
    }

    private var paperColor: Color {
        let c = eraser.paper.map { Double($0) / 255 }
        return c.count == 3 ? Color(red: c[0], green: c[1], blue: c[2]) : Color(white: c.first ?? 1)
    }

    private func stroke(scale s: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard value.startLocation.x >= hiddenBefore else { return }
                pointer = value.location
                extend(to: value, scale: s)
            }
            .onEnded { value in
                guard value.startLocation.x >= hiddenBefore else { return }
                extend(to: value, scale: s)
                let points = drawing.map { p in
                    let q = Straightener.originalPoint(corrections, x: p.x, y: p.y)
                    // A tenth of a pixel is plenty, and keeps the project file small.
                    return PagePoint(x: (q.x * 10).rounded() / 10, y: (q.y * 10).rounded() / 10)
                }
                drawing = []
                if !points.isEmpty { eraser.onErase?(EraserStroke(points: points, radius: eraser.width / 2)) }
            }
    }

    private func extend(to value: DragGesture.Value, scale s: CGFloat) {
        let start = CGPoint(x: value.startLocation.x / s, y: value.startLocation.y / s)
        let point = CGPoint(x: value.location.x / s, y: value.location.y / s)
        if NSEvent.modifierFlags.contains(.shift) {
            let moved = hypot(value.translation.width, value.translation.height) >= Self.clickDistance
            if !moved, let last = eraser.last {
                let from = Straightener.outputPoint(corrections, x: last.x, y: last.y)
                drawing = [CGPoint(x: from.x, y: from.y), point]
            } else {
                drawing = [start, point]
            }
            return
        }
        // Points closer together than this don't change the stroke's shape visibly.
        let spacing = max(1, eraser.width / 12)
        guard let last = drawing.last else { drawing = [point]; return }
        if hypot(point.x - last.x, point.y - last.y) >= spacing { drawing.append(point) }
    }
}

/// The brush's edge at its size on screen, visible on both paper and ink.
private struct BrushOutline: View {
    var diameter: CGFloat

    var body: some View {
        Circle()
            .stroke(.white, lineWidth: 3)
            .overlay { Circle().stroke(.black, lineWidth: 1) }
            .frame(width: diameter, height: diameter)
    }
}

/// The brush in the middle of the visible corrected page while the size slider is dragged, when the
/// pointer is on the slider and can't show it. `scale` is the page's scale on screen.
struct BrushSizePreview: View {
    let eraser: PageEraser?
    var scale: CGFloat
    /// The part of the view that shows the corrected page.
    var area: CGRect

    var body: some View {
        if let eraser, eraser.isSizing {
            BrushOutline(diameter: eraser.width * scale)
                .background(.red.opacity(0.25), in: Circle())
                .position(x: area.midX, y: area.midY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Erase mode's controls, above the page: the brush's width, restoring the page, and leaving.
struct EraserBar: View {
    @Binding var width: Double
    /// Set while the slider is being dragged.
    @Binding var isSizing: Bool
    /// How many strokes the page has.
    var strokes: Int
    var onRestore: () -> Void
    var onDone: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("Brush")
            Button("Smaller", systemImage: "minus") { width = PageEraser.narrower(width) }
                .keyboardShortcut("[", modifiers: [])
                .help("Smaller brush ([)")
            Slider(value: $width, in: PageEraser.widthRange) {
                Text("Brush size")
            } onEditingChanged: { isSizing = $0 }
                .labelsHidden()
                .frame(width: 140)
            Button("Larger", systemImage: "plus") { width = PageEraser.wider(width) }
                .keyboardShortcut("]", modifiers: [])
                .help("Larger brush (])")
            Text("Drag on the corrected page to erase. Hold Shift for a straight line, or Shift-click to continue from the last stroke.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            Button("Restore Page", action: onRestore)
                .disabled(strokes == 0)
                .help("Bring back everything erased by hand on this page")
            Button("Done", action: onDone)
                .keyboardShortcut(.cancelAction)
                .help("Leave erase mode (Esc)")
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        // Leaving erase mode mid-drag (Esc) mustn't leave the brush showing next time.
        .onDisappear { isSizing = false }
    }
}
