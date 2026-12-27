import AppKit
import ScorePrepCore
import SwiftUI

extension EnvironmentValues {
    /// The eraser stroke selected on the page shown, whose box in review is then solid.
    @Entry var selectedErasure: EraserStroke?
}

/// What a press erases in erase mode: what the brush is dragged over, or the whole mark pressed.
enum EraserTool {
    case brush, mark
}

/// Erasing by hand on the "after" side (Feature J). Strokes are saved on the original page; the
/// ones the preview doesn't have yet are drawn over it in the paper's color, so erasing shows at once.
struct PageEraser {
    /// Strokes saved but not yet part of the preview.
    var pending: [EraserStroke]
    /// All the page's strokes, and which of them is selected.
    var strokes: [EraserStroke]
    var selected: Int?
    var tool = EraserTool.brush
    /// Finds the mark pressed; nil if the page has none to offer.
    var marks: MarkPicker?
    /// Where the page's last brush stroke ended, for Shift-click.
    var last: PagePoint? { strokes.last { !$0.points.isEmpty }?.points.last }
    /// The brush's width in page pixels.
    var width: Double
    /// The page's paper color (gray or RGB).
    var paper: [UInt8]
    /// Whether the size slider is being dragged: the brush is then shown on the page (`BrushSizePreview`).
    var isSizing = false
    /// Called with a finished stroke; nil when not in erase mode.
    var onErase: ((EraserStroke) -> Void)?
    /// Whether erase mode is on, rather than only showing the last strokes.
    var isErasing: Bool { onErase != nil }
    /// Called with the stroke clicked, or nil to select none; nil itself when strokes can't be
    /// selected (neither erasing nor reviewing).
    var onSelect: ((Int?) -> Void)?

    static let widthRange = 4.0...200.0

    /// One step wider or narrower, by about a fifth.
    static func wider(_ width: Double) -> Double { min(max(width * 1.2, width + 1).rounded(), widthRange.upperBound) }
    static func narrower(_ width: Double) -> Double { max(min(width / 1.2, width - 1).rounded(), widthRange.lowerBound) }
}

/// The eraser over the corrected page: its brush, the stroke being drawn and the pending ones.
/// Dragging erases freehand, Shift-dragging in a straight line, and Shift-clicking in a straight
/// line from where the last stroke ended. With the mark tool, every mark touched while the mouse is
/// down is highlighted, and releasing erases them together; Esc cancels. Clicking a stroke selects it
/// (again: the next one below), unless ink is left where the tool would take it: then that is erased.
/// In review strokes can only be selected, and the rest of the page is left to what is under this.
struct EraserOverlay: View {
    let eraser: PageEraser
    /// The corrections the page shown was straightened with, and its size in pixels.
    let corrections: [Correction]
    let pixelSize: CGSize
    /// The page's size on screen.
    let size: CGSize
    /// The part of the page left of this (on screen) is covered by the original in a swipe
    /// comparison: nothing can be erased there.
    var hiddenBefore: CGFloat = 0

    /// The stroke being drawn, in page pixels on the straightened page.
    @State private var drawing: [CGPoint] = []
    @State private var pointer: CGPoint?
    /// The mark tool's sweep while the mouse is down; canceled (Esc), it stays until the mouse is up.
    @State private var sweep: (marks: MarkSweep?, isCanceled: Bool)?
    /// What the sweep has collected.
    @State private var swept: EraserStroke?
    @State private var ink = InkCache()
    /// Whether the drag under way began on the visible part of the page. Decided once, when it begins:
    /// `hiddenBefore` moves if the page is zoomed or scrolled meanwhile.
    @State private var dragCounts: Bool?
    @Environment(\.numberChangeLayer) private var layer

    /// A press that moves less than this (on screen) is a click.
    private static let clickDistance: CGFloat = 4
    /// How far (on screen) from the pointer the mark tool still finds a mark.
    private static let markReach: CGFloat = 3

    var body: some View {
        let s = size.width / pixelSize.width
        ZStack(alignment: .topLeading) {
            if layer != .asItWas {
                ForEach(eraser.pending.indices, id: \.self) { i in
                    line(eraser.pending[i], color: paperColor, scale: s)
                }
                line(drawing, width: eraser.width, color: paperColor, scale: s)
            }
            if let swept, layer != .asItWas {
                line(swept, color: .red.opacity(0.5), scale: s)
            }
            if eraser.onSelect != nil, drawing.isEmpty, sweep == nil, layer != .asItWas {
                // Erased areas look like paper, so the stroke a click would select shows faintly.
                if let pointer, !erasesInk(at: pointer, scale: s), let i = hit(pointer, scale: s), i != eraser.selected {
                    line(eraser.strokes[i], color: .accentColor.opacity(0.2), scale: s)
                }
                if let i = eraser.selected, eraser.strokes.indices.contains(i) {
                    line(eraser.strokes[i], color: .accentColor.opacity(0.5), scale: s)
                }
            }
            if eraser.onErase != nil, eraser.tool == .brush, let pointer {
                let d = eraser.width * s
                BrushOutline(diameter: d)
                    .offset(x: pointer.x - d / 2, y: pointer.y - d / 2)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .contentShape(hitShape(scale: s))
        .pointerStyle(eraser.isErasing ? .rectSelection : .default)
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): pointer = location.x >= hiddenBefore ? location : nil
            case .ended: pointer = nil
            }
        }
        .gesture(stroke(scale: s))
        .allowsHitTesting(eraser.onSelect != nil)
        .background { WindowKey(key: .escape, isActive: sweep != nil, onPress: cancelSweep) }
        .accessibilityHidden(true)
    }

    /// The stroke a click at `location` (on screen) selects.
    private func hit(_ location: CGPoint, scale s: CGFloat) -> Int? {
        let p = Straightener.originalPoint(corrections, x: location.x / s, y: location.y / s)
        // Thin strokes can be clicked a little beside them.
        return Eraser.stroke(at: PagePoint(x: p.x, y: p.y), in: eraser.strokes, tolerance: 2 / s,
                             selected: eraser.selected)
    }

    /// Where the overlay takes the mouse: everywhere while erasing or, to deselect, while a stroke is
    /// selected; otherwise only on the strokes.
    private func hitShape(scale s: CGFloat) -> Path {
        if eraser.isErasing || eraser.selected != nil { return Path(CGRect(origin: .zero, size: size)) }
        var shape = Path()
        for stroke in eraser.strokes {
            if !stroke.runs.isEmpty {
                shape.addPath(runsPath(stroke.runs, scale: s))
                continue
            }
            let style = StrokeStyle(lineWidth: 2 * stroke.radius * s + 4, lineCap: .round, lineJoin: .round)
            shape.addPath(path(onPage(stroke), scale: s).strokedPath(style))
        }
        return shape
    }

    /// Whether the tool at `location` reaches ink that is still there: a click then erases it, even if
    /// it's on or beside an erased area. Staves don't count, so an erased area beside one can be selected.
    private func erasesInk(at location: CGPoint, scale s: CGFloat) -> Bool {
        guard eraser.isErasing, let marks = eraser.marks else { return false }
        let radius = eraser.tool == .brush ? eraser.width / 2 : Self.markReach / s
        return ink.remaining(marks, after: eraser.strokes).hasInk(at: original(location, scale: s), radius: radius)
    }

    /// Whether a press selects a stroke, or none, rather than erasing: a click without Shift on a
    /// stroke, or anywhere while one is selected, with no ink left under the brush.
    private func selects(_ value: DragGesture.Value, scale s: CGFloat) -> Bool {
        drawing.isEmpty && !NSEvent.modifierFlags.contains(.shift)
            && hypot(value.translation.width, value.translation.height) < Self.clickDistance
            && (eraser.selected != nil || hit(value.startLocation, scale: s) != nil)
            && !erasesInk(at: value.startLocation, scale: s)
    }

    @ViewBuilder
    private func line(_ stroke: EraserStroke, color: Color, scale s: CGFloat) -> some View {
        if stroke.runs.isEmpty {
            line(onPage(stroke), width: 2 * stroke.radius, color: color, scale: s)
        } else {
            runsPath(stroke.runs, scale: s).fill(color)
        }
    }

    /// A mark's pixels on the straightened page, on screen.
    private func runsPath(_ runs: [PixelRun], scale s: CGFloat) -> Path {
        Path { path in
            for run in runs {
                let y = Double(run.y) + 0.5
                let a = Straightener.outputPoint(corrections, x: Double(run.x0), y: y)
                let b = Straightener.outputPoint(corrections, x: Double(run.x1), y: y)
                // A little taller than a row, so no gaps show between rows.
                let half = 0.6
                path.addLines([CGPoint(x: a.x * s, y: (a.y - half) * s), CGPoint(x: b.x * s, y: (b.y - half) * s),
                               CGPoint(x: b.x * s, y: (b.y + half) * s), CGPoint(x: a.x * s, y: (a.y + half) * s)])
                path.closeSubpath()
            }
        }
    }

    /// `stroke`'s points on the straightened page.
    private func onPage(_ stroke: EraserStroke) -> [CGPoint] {
        stroke.points.map { p in
            let q = Straightener.outputPoint(corrections, x: p.x, y: p.y)
            return CGPoint(x: q.x, y: q.y)
        }
    }

    private func line(_ points: [CGPoint], width: Double, color: Color, scale s: CGFloat) -> some View {
        path(points, scale: s)
            .stroke(color, style: StrokeStyle(lineWidth: width * s, lineCap: .round, lineJoin: .round))
    }

    private func path(_ points: [CGPoint], scale s: CGFloat) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: CGPoint(x: first.x * s, y: first.y * s))
            // A click is a line too short to see; its round ends make the dot.
            if points.count == 1 { path.addLine(to: CGPoint(x: first.x * s + 0.01, y: first.y * s)) }
            for p in points.dropFirst() { path.addLine(to: CGPoint(x: p.x * s, y: p.y * s)) }
        }
    }

    private var paperColor: Color {
        let c = eraser.paper.map { Double($0) / 255 }
        return c.count == 3 ? Color(red: c[0], green: c[1], blue: c[2]) : Color(white: c.first ?? 1)
    }

    private func stroke(scale s: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let counts = dragCounts ?? isVisible(value.startLocation)
                if dragCounts == nil { dragCounts = counts }
                guard counts else { return }
                pointer = isVisible(value.location) ? value.location : nil
                if eraser.isErasing, eraser.tool == .mark {
                    sweepMarks(value, scale: s)
                    return
                }
                if !eraser.isErasing || selects(value, scale: s) { return }
                extend(to: value, scale: s)
            }
            .onEnded { value in
                let counts = dragCounts ?? isVisible(value.startLocation)
                dragCounts = nil
                guard counts else { return }
                if eraser.isErasing, eraser.tool == .mark {
                    sweepMarks(value, scale: s)
                    endSweep(value, scale: s)
                    return
                }
                if selects(value, scale: s) {
                    eraser.onSelect?(hit(value.startLocation, scale: s))
                    return
                }
                guard eraser.isErasing else { return }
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

    /// Whether `location` is on the part of the corrected page that shows.
    private func isVisible(_ location: CGPoint) -> Bool { location.x >= hiddenBefore }

    private func original(_ location: CGPoint, scale s: CGFloat) -> PagePoint {
        let p = Straightener.originalPoint(corrections, x: location.x / s, y: location.y / s)
        return PagePoint(x: p.x, y: p.y)
    }

    /// Collects the marks touched since the mouse went down.
    private func sweepMarks(_ value: DragGesture.Value, scale s: CGFloat) {
        if sweep == nil {
            guard let marks = eraser.marks else { return }
            // On an erased area only what is clearly ink counts, not the traces of what was erased.
            let new = MarkSweep(ink.remaining(marks, after: eraser.strokes), from: original(value.startLocation, scale: s),
                                tolerance: Self.markReach / s, allowsFaint: hit(value.startLocation, scale: s) == nil)
            sweep = (new, false)
            swept = new.stroke
        }
        guard let sweep, !sweep.isCanceled, let marks = sweep.marks, isVisible(value.location) else { return }
        if marks.move(to: original(value.location, scale: s)) { swept = marks.stroke }
    }

    private func endSweep(_ value: DragGesture.Value, scale s: CGFloat) {
        let isCanceled = sweep?.isCanceled == true, mark = swept
        sweep = nil
        swept = nil
        if isCanceled { return }
        if let mark {
            eraser.onErase?(mark)
        } else if hypot(value.translation.width, value.translation.height) < Self.clickDistance {
            eraser.onSelect?(hit(value.startLocation, scale: s))
        }
    }

    private func cancelSweep() {
        sweep = (nil, true)
        swept = nil
    }

    private func extend(to value: DragGesture.Value, scale s: CGFloat) {
        let start = CGPoint(x: value.startLocation.x / s, y: value.startLocation.y / s)
        let point = CGPoint(x: value.location.x / s, y: value.location.y / s)
        if NSEvent.modifierFlags.contains(.shift) {
            let moved = hypot(value.translation.width, value.translation.height) >= Self.clickDistance
            let from = eraser.last.map { Straightener.outputPoint(corrections, x: $0.x, y: $0.y) }
            if !isVisible(value.location) {
                if drawing.isEmpty { drawing = [start] }
            } else if !moved, let from, isVisible(CGPoint(x: from.x * s, y: from.y * s)) {
                drawing = [CGPoint(x: from.x, y: from.y), point]
            } else {
                drawing = [start, point]
            }
            return
        }
        // Points closer together than this don't change the stroke's shape visibly.
        let spacing = max(1, eraser.width / 12)
        // From where the mouse was pressed, even if it took a few points to tell it from a click.
        if drawing.isEmpty { drawing = [start] }
        guard isVisible(value.location), let last = drawing.last else { return }
        if hypot(point.x - last.x, point.y - last.y) >= spacing { drawing.append(point) }
    }
}

/// Keeps the ink left on the page between pointer moves, as finding it goes over the whole page.
private final class InkCache {
    private var marks: MarkPicker?
    private var strokes: [EraserStroke] = []
    private var ink: RemainingInk?

    func remaining(_ marks: MarkPicker, after strokes: [EraserStroke]) -> RemainingInk {
        if let ink, marks === self.marks, strokes == self.strokes { return ink }
        let new = marks.remaining(after: strokes)
        (self.marks, self.strokes, ink) = (marks, strokes, new)
        return new
    }
}

/// What can be worked on by hand on the corrected page: the page number and the erasures. While
/// erasing the eraser is on top; otherwise the number is, so it can be dragged off an erased area.
struct PageEditingOverlay: View {
    var manualNumber: ManualNumber?
    var eraser: PageEraser?
    let corrections: [Correction]
    let pixelSize: CGSize
    let size: CGSize
    var hiddenBefore: CGFloat = 0

    var body: some View {
        let isErasing = eraser?.isErasing == true
        ZStack(alignment: .topLeading) {
            if let manualNumber {
                ManualNumberOverlay(number: manualNumber, corrections: corrections, pixelSize: pixelSize, size: size,
                                    hiddenBefore: hiddenBefore)
                    .zIndex(isErasing ? 0 : 1)
            }
            if let eraser {
                EraserOverlay(eraser: eraser, corrections: corrections, pixelSize: pixelSize, size: size,
                              hiddenBefore: hiddenBefore)
                    .zIndex(isErasing ? 1 : 0)
            }
        }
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

/// Erase mode's controls, above the page: the tool, the brush's width, restoring the page, and leaving.
struct EraserBar: View {
    @Binding var tool: EraserTool
    @Binding var width: Double
    /// Set while the slider is being dragged.
    @Binding var isSizing: Bool
    /// How many strokes the page has.
    var strokes: Int
    var onRestore: () -> Void
    var onDone: () -> Void

    private var help: LocalizedStringKey {
        switch tool {
        case .brush: "Drag on the corrected page to erase. Hold Shift for a straight line, or Shift-click to continue from the last stroke. Click an erased area to select it, then press Delete to bring it back."
        case .mark: "Press on a mark, or drag across several, to highlight them, and release to erase them. Press Esc before releasing to cancel. Marks end at the staves. Click an erased area to select it, then press Delete to bring it back."
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Picker("Eraser", selection: $tool) {
                Text("Brush").tag(EraserTool.brush)
                Text("Mark").tag(EraserTool.mark)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Erase with a brush (B), or a whole mark at a time (M)")
            if tool == .brush {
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
            }
            Text(help)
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
        .background { WindowKey(key: .letter("b"), isActive: true) { tool = .brush } }
        .background { WindowKey(key: .letter("m"), isActive: true) { tool = .mark } }
        // Leaving erase mode mid-drag (Esc) mustn't leave the brush showing next time.
        .onDisappear { isSizing = false }
    }
}
