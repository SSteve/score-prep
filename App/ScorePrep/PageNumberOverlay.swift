import ScorePrepCore
import SwiftUI

/// What the page-number overlay shows on the corrected page while reviewing page numbers.
struct PageNumberOverlayInfo: Equatable {
    var song: String
    /// The number the page will carry, or nil for none.
    var number: Int?
    var decidedBy: String
    var change: PageNumberChange
    /// Whether that change is approved as it is now.
    var isApproved: Bool
    var leftAsIs: Bool
    var needsAttention: Bool
    /// Why the proposed change can't be made, if it can't.
    var problem: String?
    /// The number is added where a person put it, or waits to be put somewhere (Feature I).
    var isPlacedByHand: Bool
    var canPlace: Bool

    init(row: PageNumberRow, songTitle: String, isApproved: Bool) {
        self.isApproved = isApproved
        song = songTitle
        number = row.reviewed.number
        decidedBy = row.statusTitle
        change = row.change
        leftAsIs = row.reviewed.leftAsIs
        needsAttention = row.needsAttention
        problem = row.problemTitle
        isPlacedByHand = row.isPlacedByHand
        canPlace = row.layout.guess != nil
    }
}

/// Where the page-number panel was last drawn on a loaded page, in the page area's coordinates
/// (`PageNumberOverlay.space`). While the next page loads, the panel stays there instead of jumping.
@Observable
final class PageNumberOverlayPlacement {
    var center: CGPoint?
}

/// A translucent panel with the page's song, number and how the number was decided, so a packet
/// can be checked quickly by stepping through its pages.
struct PageNumberOverlay: View {
    let info: PageNumberOverlayInfo
    /// Whether this panel records its position in the placement (false for the loading placeholder).
    var recordsPlacement = true
    @Environment(PageNumberOverlayPlacement.self) private var placement: PageNumberOverlayPlacement?

    /// The coordinate space of the page area, shared by the comparison and the loading placeholder.
    nonisolated static let space = "pageArea"

    var body: some View {
        VStack(spacing: 6) {
            Text(info.song)
                .font(.title3.weight(.medium))
            Text(info.number.map(String.init) ?? "No number")
                .font(.system(size: info.number == nil ? 34 : 72, weight: .semibold).monospacedDigit())
                .foregroundStyle(info.number == nil ? .secondary : .primary)
            Text(info.decidedBy)
                .font(.title3)
                .foregroundStyle(info.needsAttention ? Color(red: 0.75, green: 0.3, blue: 0) : .primary)
            if let problem = info.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(Color(red: 0.75, green: 0.3, blue: 0))
                if info.canPlace {
                    Label("Drag the green number into place", systemImage: "hand.draw.fill")
                        .font(.callout)
                        .foregroundStyle(ManualNumberView.green)
                }
            } else if info.isPlacedByHand {
                Label("Placed by you", systemImage: "hand.draw.fill")
                    .font(.callout)
                    .foregroundStyle(ManualNumberView.green)
            } else if info.change != .none {
                Label(info.change.title, systemImage: info.change.systemImage(isApproved: info.isApproved))
                    .font(.callout)
                    .foregroundStyle(Color(red: 0, green: 0.3, blue: 0.8))
            } else if info.leftAsIs {
                Label("Left as is", systemImage: "hand.raised.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
        .frame(minWidth: 220)
        // Light and frosted whatever the app's appearance: it sits on a white page, and the music
        // shows through faintly.
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.black.opacity(0.2)))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 2)
        .environment(\.colorScheme, .light)
        .onGeometryChange(for: CGPoint.self) { geometry in
            let frame = geometry.frame(in: .named(Self.space))
            return CGPoint(x: frame.midX, y: frame.midY)
        } action: { center in
            if recordsPlacement { placement?.center = center }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    /// Where to put the panel on a page drawn at `origin` with size `content`, within a view of
    /// size `view`: across, the middle of the page's visible part right of `minX` (the swipe
    /// divider); down, the middle of the visible part of the page's top half, so the panel and the
    /// printed page number can be seen together. If the top half is scrolled out of view, the
    /// middle of the visible part of the page.
    static func center(origin: CGPoint, content: CGSize, view: CGSize, minX: CGFloat = 0) -> CGPoint {
        let left = max(origin.x, minX, 0), right = min(origin.x + content.width, view.width)
        let top = max(origin.y, 0), bottom = min(origin.y + content.height, view.height)
        let halfBottom = min(origin.y + content.height / 2, view.height)
        let x = right > left ? (left + right) / 2 : (max(minX, 0) + view.width) / 2
        let y = halfBottom > top ? (top + halfBottom) / 2 : (bottom > top ? (top + bottom) / 2 : view.height / 2)
        return CGPoint(x: x, y: y)
    }
}
