import AppKit
import ScorePrepCore
import SwiftUI

/// How the detail area compares a page before and after straightening.
enum ComparisonMode: String, CaseIterable {
    case swipe
    case sideBySide

    var title: LocalizedStringKey {
        switch self {
        case .swipe: "Swipe"
        case .sideBySide: "Side by Side"
        }
    }

    var systemImage: String {
        switch self {
        case .swipe: "arrow.left.and.right.square"
        case .sideBySide: "rectangle.split.2x1"
        }
    }
}

/// Side-by-side comparison: the original page on the left and the page as it will be exported
/// on the right, each fitted to its half. Zoom and scroll position are shared, so both panes
/// always show the same part of the page.
struct SideBySideView: View {
    let preview: PagePreview
    /// Zoom relative to fitting the whole page in a pane.
    @Binding var zoom: Double
    var showLines: Bool
    /// The page-number panel shown on the corrected page while reviewing page numbers.
    var numberOverlay: PageNumberOverlayInfo? = nil
    /// The page number placed by hand, or offered for it, on the corrected page.
    var manualNumber: ManualNumber? = nil
    /// Erasing by hand on the corrected page.
    var eraser: PageEraser? = nil

    /// The magnification of a pinch in progress, shared so both panes scale together.
    @State private var pinch = 1.0
    @State private var sync = ScrollSync()

    var body: some View {
        HStack(spacing: 1) {
            ComparisonPane(image: preview.before, fits: showLines ? preview.beforeFits : nil,
                           pixelSize: preview.pixelSize, lineColor: .red, label: "Original", isWarning: false, showsLabel: eraser?.isErasing != true,
                           zoom: $zoom, pinch: $pinch, sync: sync)
            ComparisonPane(image: preview.after ?? preview.before,
                           fits: showLines ? (preview.after == nil ? preview.beforeFits : preview.afterFits) : nil,
                           pixelSize: preview.pixelSize, lineColor: .green,
                           label: preview.afterLabel, isWarning: preview.straighteningFailed,
                           showsLabel: eraser?.isErasing != true,
                           zoom: $zoom, pinch: $pinch, sync: sync, numberOverlay: numberOverlay,
                           numberMarks: preview.after == nil ? nil : preview.numberMarks,
                           manualNumber: preview.after == nil ? nil : manualNumber,
                           eraser: preview.after == nil ? nil : eraser, corrections: preview.corrections)
        }
        // Kept a point away from the sidebar, inspector and toolbar: a scroll view that touches
        // them extends underneath (the pane only clips it), so legacy scroll bars were placed
        // over the page and a fitted page could still scroll.
        .padding(EdgeInsets(top: 1, leading: 1, bottom: 0, trailing: 1))
        .background(Color(nsColor: .separatorColor))
    }
}

/// One side of the side-by-side comparison: a page in its own scroll view, zoomed with the
/// mouse wheel or a pinch and kept in step with the other pane by `sync`.
private struct ComparisonPane: View {
    let image: CGImage
    var fits: [StaffFit]?
    let pixelSize: CGSize
    let lineColor: Color
    let label: LocalizedStringKey
    let isWarning: Bool
    /// Hidden while erasing: it would cover what is to be erased in the corner.
    let showsLabel: Bool
    @Binding var zoom: Double
    @Binding var pinch: Double
    let sync: ScrollSync
    var numberOverlay: PageNumberOverlayInfo? = nil
    var numberMarks: PageNumberMarks? = nil
    var manualNumber: ManualNumber? = nil
    var eraser: PageEraser? = nil
    var corrections: [Correction] = []

    /// The image's top-left corner in the pane, measured (see `ComparisonView.imageOrigin`).
    @State private var imageOrigin = CGPoint.zero
    @State private var position = ScrollPosition()
    @State private var scroll = ScrollState()

    var body: some View {
        GeometryReader { geometry in
            let view = geometry.size
            let fit = min(view.width / pixelSize.width, view.height / pixelSize.height)
            let scale = fit * ComparisonView.clampedZoom(zoom * pinch)
            let content = CGSize(width: pixelSize.width * scale, height: pixelSize.height * scale)

            ZStack(alignment: .topLeading) {
                ScrollView([.horizontal, .vertical]) {
                    PageImage(image: image, fits: fits, imageWidth: pixelSize.width, lineColor: lineColor, size: content,
                              numberMarks: numberMarks)
                        .overlay(alignment: .topLeading) {
                            if let manualNumber {
                                ManualNumberOverlay(number: manualNumber, corrections: corrections,
                                                    pixelSize: pixelSize, size: content)
                            }
                        }
                        .overlay(alignment: .topLeading) {
                            if let eraser {
                                EraserOverlay(eraser: eraser, corrections: corrections, pixelSize: pixelSize, size: content)
                            }
                        }
                        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named("pane")).origin } action: {
                            imageOrigin = $0
                        }
                        .frame(minWidth: view.width, minHeight: view.height)
                        .background { ScrollSyncMember(sync: sync) }
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: ScrollState.self) { ScrollState($0) } action: { _, state in
                    scroll = state
                }
                .gesture(
                    MagnifyGesture()
                        .onChanged { pinch = $0.magnification }
                        .onEnded { value in
                            zoom = ComparisonView.clampedZoom(zoom * value.magnification)
                            pinch = 1
                        }
                )

                if let numberOverlay {
                    PageNumberOverlay(info: numberOverlay)
                        .position(PageNumberOverlay.center(origin: imageOrigin, content: content, view: view))
                }
                if showsLabel {
                    ComparisonLabel(label, isWarning: isWarning)
                        .padding(10)
                        .allowsHitTesting(false)
                }
                BrushSizePreview(eraser: eraser, scale: scale, area: CGRect(origin: .zero, size: view))
            }
            .background {
                PointerInput { steps, location in
                    zoom(by: pow(1.15, steps), at: location, view: view)
                }
            }
            .coordinateSpace(.named("pane"))
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .clipped()
    }

    /// Zooms by `factor`, keeping the point of the page under `location` where it is. The other
    /// pane follows through `sync` once this one scrolls.
    private func zoom(by factor: Double, at location: CGPoint, view: CGSize) {
        let newZoom = ComparisonView.clampedZoom(zoom * factor)
        guard newZoom != zoom else { return }
        imageOrigin = scroll.zoom(from: zoom, to: newZoom, at: location, imageOrigin: imageOrigin,
                                  view: view, pixels: pixelSize)
        zoom = newZoom
        let offset = scroll.offset
        Task { @MainActor in position.scrollTo(point: offset) }
    }
}

/// Keeps several AppKit scroll views showing the same part of their (equally sized) documents:
/// when one scrolls, the others are moved to match. This is done in AppKit, on the clip views'
/// bounds-change notifications, because following through SwiftUI's `ScrollPosition` lags.
///
/// Positions are compared after removing each scroll view's content insets, in case one pane has
/// insets the other doesn't (a pane touching the sidebar or inspector would extend under it).
final class ScrollSync: NSObject {
    private let scrollViews = NSHashTable<NSScrollView>.weakObjects()
    private var isSyncing = false

    func add(_ scrollView: NSScrollView) {
        guard !scrollViews.contains(scrollView) else { return }
        scrollViews.add(scrollView)
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(boundsDidChange(_:)),
                                               name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
        // Line up with the others straight away.
        if let other = scrollViews.allObjects.first(where: { $0 !== scrollView }) {
            follow(other)
        }
    }

    func remove(_ scrollView: NSScrollView) {
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification,
                                                  object: scrollView.contentView)
        scrollViews.remove(scrollView)
    }

    @objc private func boundsDidChange(_ notification: Notification) {
        guard let clip = notification.object as? NSClipView,
              let source = scrollViews.allObjects.first(where: { $0.contentView === clip })
        else { return }
        follow(source)
    }

    /// Moves every other scroll view to `source`'s position.
    private func follow(_ source: NSScrollView) {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        let position = Self.position(of: source)
        for target in scrollViews.allObjects where target !== source {
            let clip = target.contentView
            var bounds = clip.bounds
            bounds.origin = Self.origin(for: position, in: target)
            let origin = clip.constrainBoundsRect(bounds).origin
            guard origin != clip.bounds.origin else { continue }
            clip.setBoundsOrigin(origin)
            target.reflectScrolledClipView(clip)
        }
    }

    /// The scroll position measured from the document's top-left corner, without insets.
    private static func position(of scrollView: NSScrollView) -> CGPoint {
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        let x = clip.bounds.minX + insets.left
        if clip.isFlipped { return CGPoint(x: x, y: clip.bounds.minY + insets.top) }
        let height = scrollView.documentView?.frame.height ?? 0
        return CGPoint(x: x, y: height - clip.bounds.maxY + insets.top)
    }

    /// The clip view origin that shows `position` (see `position(of:)`).
    private static func origin(for position: CGPoint, in scrollView: NSScrollView) -> CGPoint {
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        let x = position.x - insets.left
        if clip.isFlipped { return CGPoint(x: x, y: position.y - insets.top) }
        let height = scrollView.documentView?.frame.height ?? 0
        return CGPoint(x: x, y: height - (position.y - insets.top) - clip.bounds.height)
    }
}

/// Registers the AppKit scroll view it sits in with a `ScrollSync`. Place it as a background of
/// a SwiftUI `ScrollView`'s content.
private struct ScrollSyncMember: NSViewRepresentable {
    let sync: ScrollSync

    func makeNSView(context: Context) -> MemberView {
        let view = MemberView()
        view.sync = sync
        return view
    }

    func updateNSView(_ view: MemberView, context: Context) {
        view.sync = sync
    }

    final class MemberView: NSView {
        weak var sync: ScrollSync?
        private weak var registered: NSScrollView?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let registered { sync?.remove(registered) }
            registered = nil
            guard window != nil, let scrollView = enclosingScrollView else { return }
            sync?.add(scrollView)
            registered = scrollView
        }
    }
}
