import ScorePrepCore
import SwiftUI

/// Swipe comparison of a page before and after straightening: the original shows left of a
/// draggable divider and the straightened page right of it. Both share one zoom and scroll
/// position, so they always line up.
struct ComparisonView: View {
    let preview: PagePreview
    /// Zoom relative to fitting the whole page in the view.
    @Binding var zoom: Double
    var showLines: Bool
    /// The page-number panel shown on the corrected page while reviewing page numbers.
    var numberOverlay: PageNumberOverlayInfo? = nil
    /// The page number placed by hand, or offered for it, on the corrected page.
    var manualNumber: ManualNumber? = nil
    /// Erasing by hand on the corrected page.
    var eraser: PageEraser? = nil
    /// Divider position as a fraction of the view's width. Kept by the caller so it stays put
    /// between pages (this view is replaced while the next page loads).
    @Binding var divider: Double
    /// The image's top-left corner in the comparison view, measured rather than computed from the
    /// scroll offset: the scroll view extends under the floating sidebar, so its offset includes
    /// insets that aren't visible here.
    @State private var imageOrigin = CGPoint.zero
    @State private var position = ScrollPosition()
    @State private var scroll = ScrollState()
    @GestureState private var pinch = 1.0
    
    static let zoomRange = 0.25...8.0

    /// One step of the Zoom In and Zoom Out commands.
    static func zoomedIn(_ zoom: Double) -> Double { min(zoom * 1.5, zoomRange.upperBound) }
    static func zoomedOut(_ zoom: Double) -> Double { max(zoom / 1.5, zoomRange.lowerBound) }
    static func clampedZoom(_ zoom: Double) -> Double { min(max(zoom, zoomRange.lowerBound), zoomRange.upperBound) }

    var body: some View {
        GeometryReader { geometry in
            let view = geometry.size
            let pixels = preview.pixelSize
            let fit = min(view.width / pixels.width, view.height / pixels.height)
            let scale = fit * Self.clampedZoom(zoom * pinch)
            let content = CGSize(width: pixels.width * scale, height: pixels.height * scale)
            // The divider's position in image coordinates.
            let split = min(max(0, divider * view.width - imageOrigin.x), content.width)

            ZStack(alignment: .topLeading) {
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        page(preview.before, fits: preview.beforeFits, lineColor: .red, size: content)
                        if let after = preview.after {
                            page(after, fits: preview.afterFits, lineColor: .green, size: content,
                                 numberMarks: preview.numberMarks, manualNumber: manualNumber, eraser: eraser, hiddenBefore: split)
                                .mask(alignment: .topLeading) {
                                    Rectangle()
                                        .frame(width: content.width - split, height: content.height)
                                        .offset(x: split)
                                }
                        }
                    }
                    .frame(width: content.width, height: content.height)
                    .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named("comparison")).origin } action: {
                        imageOrigin = $0
                    }
                    .frame(minWidth: view.width, minHeight: view.height)
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: ScrollState.self) { ScrollState($0) } action: { _, state in
                    scroll = state
                }
                .gesture(
                    MagnifyGesture()
                        .updating($pinch) { value, state, _ in state = value.magnification }
                        .onEnded { value in
                            zoom = Self.clampedZoom(zoom * value.magnification)
                        }
                )

                if let numberOverlay {
                    PageNumberOverlay(info: numberOverlay)
                        .position(PageNumberOverlay.center(origin: imageOrigin, content: content, view: view,
                                                           minX: preview.after != nil ? divider * view.width : 0))
                }
                if preview.after != nil {
                    dividerHandle(width: view.width, height: view.height)
                    // They would cover what is to be erased in the corners.
                    if eraser?.isErasing != true { labels }
                    BrushSizePreview(eraser: eraser, scale: scale,
                                     area: CGRect(x: divider * view.width, y: 0, width: (1 - divider) * view.width,
                                                  height: view.height))
                }
            }
            .background {
                PointerInput { steps, location in
                    zoom(by: pow(1.15, steps), at: location, view: view, pixels: pixels)
                }
            }
            .coordinateSpace(.named("comparison"))
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    /// Zooms by `factor`, keeping the point of the page under `location` where it is.
    private func zoom(by factor: Double, at location: CGPoint, view: CGSize, pixels: CGSize) {
        let newZoom = Self.clampedZoom(zoom * factor)
        guard newZoom != zoom else { return }
        imageOrigin = scroll.zoom(from: zoom, to: newZoom, at: location, imageOrigin: imageOrigin,
                                  view: view, pixels: pixels)
        zoom = newZoom
        // Scroll once the content has its new size; before that the offset would be clamped to
        // the old one.
        let offset = scroll.offset
        Task { @MainActor in position.scrollTo(point: offset) }
    }

    private func page(_ image: CGImage, fits: [StaffFit], lineColor: Color, size: CGSize,
                      numberMarks: PageNumberMarks? = nil, manualNumber: ManualNumber? = nil,
                      eraser: PageEraser? = nil, hiddenBefore: CGFloat = 0) -> some View {
        PageImage(image: image, fits: showLines ? fits : nil, imageWidth: preview.pixelSize.width,
                  lineColor: lineColor, size: size, numberMarks: numberMarks)
            .overlay(alignment: .topLeading) {
                if let manualNumber {
                    ManualNumberOverlay(number: manualNumber, corrections: preview.corrections,
                                        pixelSize: preview.pixelSize, size: size, hiddenBefore: hiddenBefore)
                }
            }
            .overlay(alignment: .topLeading) {
                if let eraser {
                    EraserOverlay(eraser: eraser, corrections: preview.corrections, pixelSize: preview.pixelSize,
                                  size: size, hiddenBefore: hiddenBefore)
                }
            }
    }

    private func dividerHandle(width: CGFloat, height: CGFloat) -> some View {
        let x = divider * width
        return ZStack {
            Rectangle()
                .fill(.white)
                .frame(width: 2, height: height)
                .shadow(color: .black.opacity(0.5), radius: 1)
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 32, height: 32)
                .background(.regularMaterial, in: Circle())
                .shadow(radius: 2)
        }
        .frame(width: 32, height: height)
        .contentShape(Rectangle())
        .position(x: x, y: height / 2)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("comparison"))
                .onChanged { value in divider = min(max(value.location.x / width, 0), 1) }
        )
        .accessibilityElement()
        .accessibilityLabel("Comparison divider")
        .accessibilityValue("\(Int(divider * 100)) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: divider = min(divider + 0.05, 1)
            case .decrement: divider = max(divider - 0.05, 0)
            @unknown default: break
            }
        }
    }

    private var labels: some View {
        HStack {
            ComparisonLabel("Original")
            Spacer()
            ComparisonLabel(preview.afterLabel, isWarning: preview.straighteningFailed)
        }
        .padding(10)
        .allowsHitTesting(false)
    }
}

/// The parts of the scroll view's geometry needed to zoom and pan it.
nonisolated struct ScrollState: Equatable {
    var offset = CGPoint.zero
    var contentSize = CGSize.zero
    var containerSize = CGSize.zero
    var insets = EdgeInsets()

    init() {}

    init(_ geometry: ScrollGeometry) {
        offset = geometry.contentOffset
        contentSize = geometry.contentSize
        containerSize = geometry.containerSize
        insets = geometry.contentInsets
    }

    /// Zooms from `zoom` to `newZoom` keeping the page point under `location` (view coordinates)
    /// where it is. Updates the content size and offset (the caller scrolls to `offset` once the
    /// content has its new size) and returns where the image's top-left corner will be.
    mutating func zoom(from zoom: Double, to newZoom: Double, at location: CGPoint, imageOrigin: CGPoint,
                       view: CGSize, pixels: CGSize) -> CGPoint {
        let fit = min(view.width / pixels.width, view.height / pixels.height)
        let oldSize = CGSize(width: pixels.width * fit * zoom, height: pixels.height * fit * zoom)
        let newSize = CGSize(width: pixels.width * fit * newZoom, height: pixels.height * fit * newZoom)
        let f = newZoom / zoom
        // The image is centered in the content while it's smaller than the view, so its position
        // in the content changes as well as the scroll offset.
        func inset(_ viewLength: CGFloat, _ length: CGFloat) -> CGFloat { max(0, (viewLength - length) / 2) }
        let dx = inset(view.width, newSize.width) - inset(view.width, oldSize.width)
            + (location.x - imageOrigin.x) * (f - 1)
        let dy = inset(view.height, newSize.height) - inset(view.height, oldSize.height)
            + (location.y - imageOrigin.y) * (f - 1)
        let target = CGPoint(x: offset.x + dx, y: offset.y + dy)
        contentSize = CGSize(width: max(newSize.width, view.width), height: max(newSize.height, view.height))
        offset = clamped(target)
        // Predict where the image will be, so wheel steps that arrive before the next layout
        // build on this one.
        return CGPoint(x: location.x - (location.x - imageOrigin.x) * f,
                       y: location.y - (location.y - imageOrigin.y) * f)
    }

    /// `point` limited to offsets the scroll view can reach.
    func clamped(_ point: CGPoint) -> CGPoint {
        let minX = -insets.leading, maxX = max(minX, contentSize.width + insets.trailing - containerSize.width)
        let minY = -insets.top, maxY = max(minY, contentSize.height + insets.bottom - containerSize.height)
        return CGPoint(x: min(max(point.x, minX), maxX), y: min(max(point.y, minY), maxY))
    }
}

/// The fitted staff lines of a page, scaled to the view.
nonisolated struct StaffLines: Shape {
    var fits: [StaffFit]
    var imageWidth: CGFloat

    func path(in rect: CGRect) -> Path {
        let scale = rect.width / imageWidth
        var path = Path()
        for fit in fits {
            for line in fit.offsets.indices {
                var x = fit.xMin
                path.move(to: CGPoint(x: x * scale, y: fit.y(line: line, at: x) * scale))
                while x < fit.xMax {
                    x = min(x + 8, fit.xMax)
                    path.addLine(to: CGPoint(x: x * scale, y: fit.y(line: line, at: x) * scale))
                }
            }
        }
        return path
    }
}

/// A page image at a given size, with its detected staff lines drawn over it when `fits` is set.
struct PageImage: View {
    let image: CGImage
    var fits: [StaffFit]?
    var imageWidth: CGFloat
    var lineColor: Color
    var size: CGSize
    /// The page-number change to mark on the page (the "after" side only).
    var numberMarks: PageNumberMarks? = nil
    @Environment(\.numberChangeLayer) private var numberChangeLayer

    var body: some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: size.width, height: size.height)
            .overlay {
                if let fits {
                    StaffLines(fits: fits, imageWidth: imageWidth)
                        .stroke(lineColor.opacity(0.75), lineWidth: 1)
                }
            }
            .overlay(alignment: .topLeading) {
                if let numberMarks {
                    PageNumberMarksView(marks: numberMarks, imageWidth: imageWidth, size: size,
                                        layer: numberChangeLayer)
                }
            }
    }
}

/// A corner label naming one side of a comparison ("Original", "Straightened").
struct ComparisonLabel: View {
    let text: LocalizedStringKey
    /// Shows the label in red, for a page that couldn't be straightened.
    var isWarning = false
    @Environment(\.self) private var environment

    init(_ text: LocalizedStringKey, isWarning: Bool = false) {
        self.text = text
        self.isWarning = isWarning
    }

    var body: some View {
        // The highlight color from System Settings › Appearance (or red for a warning), made
        // opaque so the contrast below holds whatever is underneath.
        let background = Color(nsColor: isWarning ? .systemRed : .selectedTextBackgroundColor).resolve(in: environment)
        let fill = Color.Resolved(red: background.red, green: background.green, blue: background.blue)
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(Self.textColor(on: fill))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(fill), in: Capsule())
    }

    /// Black or white, whichever contrasts more with `background` (WCAG 2 contrast ratio). The
    /// better of the two is always at least 4.58:1, so the label meets WCAG AA for any color.
    static func textColor(on background: Color.Resolved) -> Color {
        let luminance = 0.2126 * Double(background.linearRed) + 0.7152 * Double(background.linearGreen)
            + 0.0722 * Double(background.linearBlue)
        let withBlack = (luminance + 0.05) / 0.05
        let withWhite = 1.05 / (luminance + 0.05)
        return withBlack >= withWhite ? .black : .white
    }
}

extension PagePreview {
    /// Names what happened to the page, for the label on the "after" side of a comparison.
    var afterLabel: LocalizedStringKey {
        switch report?.action {
        case .straightened: "Straightened"
        // Automatic mode falls back to rotation only when the bends can't be corrected.
        case .rotatedOnly: mode == .rotateOnly ? "Rotated" : "Unable to Straighten (Rotated)"
        // Left alone: fine for a page without music, a failure for one with it.
        case .unchanged: hasStaves ? "Unable to Straighten" : "Unchanged"
        case nil: "Not Straightened"
        }
    }

    /// Whether the page has music that couldn't be straightened as its mode asked; the "after"
    /// label is then shown in red.
    var straighteningFailed: Bool {
        switch report?.action {
        case .rotatedOnly: mode != .rotateOnly
        case .unchanged: hasStaves
        case .straightened, nil: false
        }
    }
}
