import SwiftUI

/// The page-number review list beside the page, with a divider that resizes the list. The list's
/// width is remembered between runs (`HSplitView` forgets it); it's saved when a drag ends.
struct ReviewSplitView<Leading: View, Trailing: View>: View {
    @AppStorage("reviewListWidth") private var savedWidth = 420.0
    /// The list's width while the divider is dragged, and its width when the drag began.
    @State private var dragWidth: Double?
    @State private var dragStart: Double?
    @ViewBuilder var list: Leading
    @ViewBuilder var detail: Trailing

    private static var minListWidth: Double { 340 }
    private static var maxListWidth: Double { 640 }
    private static var minDetailWidth: Double { 300 }

    var body: some View {
        GeometryReader { geometry in
            let total = geometry.size.width
            let width = Self.clamped(dragWidth ?? savedWidth, total: total)
            HStack(spacing: 0) {
                list
                    .frame(width: width)
                Divider()
                    .overlay {
                        Color.clear
                            .frame(width: 9)
                            .contentShape(Rectangle())
                            .pointerStyle(.columnResize)
                            .gesture(resize(from: width, total: total))
                    }
                    .zIndex(1)
                detail
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func resize(from width: Double, total: Double) -> some Gesture {
        // Global coordinates: the divider moves with the drag, so local ones would jitter.
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                let start = dragStart ?? width
                dragStart = start
                dragWidth = Self.clamped(start + value.translation.width, total: total)
            }
            .onEnded { _ in
                if let dragWidth { savedWidth = dragWidth }
                dragWidth = nil
                dragStart = nil
            }
    }

    /// Keeps the list within its limits and leaves the page its minimum width where the window allows.
    private static func clamped(_ width: Double, total: Double) -> Double {
        let upper = max(minListWidth, min(maxListWidth, total - minDetailWidth - 1))
        return min(max(width, minListWidth), upper)
    }
}
