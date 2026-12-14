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

    /// Divider position as a fraction of the view's width.
    @State private var divider = 0.5
    /// The image's left edge in the comparison view, measured rather than computed from the
    /// scroll offset: the scroll view extends under the floating sidebar, so its offset includes
    /// insets that aren't visible here.
    @State private var imageMinX: CGFloat = 0
    @GestureState private var pinch = 1.0

    static let zoomRange = 0.25...8.0

    var body: some View {
        GeometryReader { geometry in
            let view = geometry.size
            let pixels = preview.pixelSize
            let fit = min(view.width / pixels.width, view.height / pixels.height)
            let scale = fit * min(max(zoom * pinch, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
            let content = CGSize(width: pixels.width * scale, height: pixels.height * scale)
            // The divider's position in image coordinates.
            let split = min(max(0, divider * view.width - imageMinX), content.width)

            ZStack(alignment: .topLeading) {
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        page(preview.before, fits: preview.beforeFits, lineColor: .red, size: content)
                        if let after = preview.after {
                            page(after, fits: preview.afterFits, lineColor: .green, size: content)
                                .mask(alignment: .topLeading) {
                                    Rectangle()
                                        .frame(width: content.width - split, height: content.height)
                                        .offset(x: split)
                                }
                        }
                    }
                    .frame(width: content.width, height: content.height)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("comparison")).minX } action: {
                        imageMinX = $0
                    }
                    .frame(minWidth: view.width, minHeight: view.height)
                }
                .gesture(
                    MagnifyGesture()
                        .updating($pinch) { value, state, _ in state = value.magnification }
                        .onEnded { value in
                            zoom = min(max(zoom * value.magnification, Self.zoomRange.lowerBound),
                                       Self.zoomRange.upperBound)
                        }
                )

                if preview.after != nil {
                    dividerHandle(width: view.width, height: view.height)
                    labels
                }
            }
            .coordinateSpace(.named("comparison"))
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func page(_ image: CGImage, fits: [StaffFit], lineColor: Color, size: CGSize) -> some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: size.width, height: size.height)
            .overlay {
                if showLines {
                    StaffLines(fits: fits, imageWidth: preview.pixelSize.width)
                        .stroke(lineColor.opacity(0.75), lineWidth: 1)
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
            label("Original")
            Spacer()
            label("Straightened")
        }
        .padding(10)
        .allowsHitTesting(false)
    }

    private func label(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.regularMaterial, in: Capsule())
    }
}

/// The fitted staff lines of a page, scaled to the view.
private nonisolated struct StaffLines: Shape {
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
