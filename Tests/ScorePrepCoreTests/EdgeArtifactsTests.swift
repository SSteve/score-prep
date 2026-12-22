import Foundation
import Testing
@testable import ScorePrepCore

/// Copy edges and shadows (Feature E) on a letter page at 200 dpi with music in the middle.
@Suite struct EdgeArtifactsTests {
    static let dpi = 200.0
    static let width = 1700, height = 2200

    /// Staves from `SyntheticPage`, placed with margins like a real page's: 1 in at the sides,
    /// 1.25 in above and below.
    static let music: Raster = {
        let staves = SyntheticPage(width: 1300, height: 1700).render(.init()).grayscale()
        var page = Raster(width: width, height: height, channels: 1, fill: 245)
        for y in 0..<staves.height {
            for x in 0..<staves.width {
                page.data[(y + 250) * width + x + 200] = min(245, staves.data[y * staves.width + x])
            }
        }
        return page
    }()

    /// Fills a rectangle with `level`.
    static func fill(_ page: inout Raster, x: Int, y: Int, w: Int, h: Int, level: UInt8 = 30) {
        for yy in max(0, y)..<min(page.height, y + h) {
            for xx in max(0, x)..<min(page.width, x + w) { page.data[yy * page.width + xx] = level }
        }
    }

    /// A slanted line `thickness` thick from (x0, y0) to (x1, y1).
    static func line(_ page: inout Raster, from p0: (Double, Double), to p1: (Double, Double), thickness: Double = 3,
                     level: UInt8 = 40) {
        let length = hypot(p1.0 - p0.0, p1.1 - p0.1)
        let steps = Int(length * 2)
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let x = p0.0 + (p1.0 - p0.0) * t, y = p0.1 + (p1.1 - p0.1) * t
            let r = thickness / 2
            for yy in Int((y - r).rounded())..<Int((y + r).rounded()) {
                for xx in Int((x - r).rounded())..<Int((x + r).rounded()) where xx >= 0 && yy >= 0 && xx < page.width && yy < page.height {
                    page.data[yy * page.width + xx] = level
                }
            }
        }
    }

    static func find(_ page: Raster) -> [EdgeArtifact] {
        EdgeArtifacts.find(page, analysis: PageAnalyzer.analyze(page), dpi: dpi)
    }

    @Test func cleanPageHasNothing() {
        #expect(Self.find(Self.music).isEmpty)
    }

    @Test func blankPageHasNothing() {
        #expect(Self.find(Raster(width: Self.width, height: Self.height, channels: 1, fill: 250)).isEmpty)
    }

    /// A page without staves is left alone, even with a copy edge that a music page would lose.
    @Test func pageWithoutStavesIsLeftAlone() {
        var page = Raster(width: Self.width, height: Self.height, channels: 1, fill: 245)
        Self.fill(&page, x: 600, y: 900, w: 500, h: 40)   // some "text"
        Self.line(&page, from: (100, 2150), to: (1600, 2150))
        #expect(Self.find(page).isEmpty)
        var music = Self.music
        Self.line(&music, from: (100, 2150), to: (1600, 2150))
        #expect(!Self.find(music).isEmpty)
    }

    @Test func findsAndRemovesCopyEdgeAlongTheBottom() throws {
        var page = Self.music
        // A copy edge half an inch above the bottom, slightly slanted, 3 in long.
        Self.line(&page, from: (900, 2095), to: (1500, 2102))
        let found = Self.find(page)
        let edge = try #require(found.first)
        #expect(found.count == 1)
        #expect(edge.kind == .line && edge.side == .bottom)
        var cleaned = page
        #expect(EdgeArtifacts.whiteOut(found, in: &cleaned))
        // The line is gone and the music untouched.
        #expect(Binarizer.inkMask(cleaned).inkCount == Binarizer.inkMask(Self.music).inkCount)
        #expect(cleaned.data[2098 * Self.width + 1200] > 200)
    }

    @Test func findsDashedLineDownTheLeft() throws {
        var page = Self.music
        for y in stride(from: 150, to: 2000, by: 90) {
            Self.line(&page, from: (70, Double(y)), to: (71, Double(y + 60)), thickness: 3)
        }
        let found = Self.find(page)
        #expect(found.count == 1)
        #expect(found.first?.side == .left)
    }

    /// A copy edge as scanned: broken into dashes with short ragged bits between them, and
    /// shifted sideways by 0.03 in halfway down. It is found as one line, top to bottom.
    @Test func findsBrokenJoggedLineWhole() throws {
        var page = Self.music
        for y in stride(from: 150, to: 2050, by: 70) {
            let x = y < 1100 ? 100.0 : 106.0
            Self.line(&page, from: (x, Double(y)), to: (x, Double(y + 40)))
            // A bit too short to be a dash of its own.
            Self.line(&page, from: (x, Double(y + 48)), to: (x, Double(y + 60)))
        }
        let found = Self.find(page)
        let edge = try #require(found.first)
        #expect(found.count == 1)
        #expect(edge.kind == .line && edge.side == .left)
        #expect(edge.box.y <= 160 && edge.box.y + edge.box.height >= 2040)
        var cleaned = page
        #expect(EdgeArtifacts.whiteOut(found, in: &cleaned))
        #expect(Binarizer.inkMask(cleaned).inkCount == Binarizer.inkMask(Self.music).inkCount)
    }

    /// A copy's corner: lines along the top and the left that meet, one piece of ink whose box
    /// covers the music. Each arm is found as a line; the music is untouched.
    @Test func findsCornerArms() throws {
        var page = Self.music
        Self.line(&page, from: (40, 40), to: (1650, 40))
        Self.line(&page, from: (40, 40), to: (40, 2150))
        let found = Self.find(page)
        #expect(found.count == 2)
        #expect(Set(found.map(\.side)) == [.top, .left])
        var cleaned = page
        #expect(EdgeArtifacts.whiteOut(found, in: &cleaned))
        #expect(Binarizer.inkMask(cleaned).inkCount == Binarizer.inkMask(Self.music).inkCount)
    }

    /// A short stroke written beside a copy edge (a "1" in the margin) is not part of the line.
    @Test func keepsStrokeBesideLine() {
        var page = Self.music
        Self.line(&page, from: (100, 150), to: (100, 2050))
        Self.line(&page, from: (112, 1000), to: (112, 1030))
        var cleaned = page
        _ = EdgeArtifacts.whiteOut(Self.find(page), in: &cleaned)
        #expect(cleaned.data[1015 * Self.width + 112] < 100)
    }

    @Test func findsBandAlongTheRight() throws {
        var page = Self.music
        Self.fill(&page, x: 1600, y: 100, w: 35, h: 1500)
        let found = Self.find(page)
        #expect(found.count == 1)
        #expect(found.first?.side == .right)
    }

    @Test func findsShadowTouchingTheEdge() throws {
        var page = Self.music
        Self.fill(&page, x: 0, y: 2160, w: 900, h: 40, level: 150)
        let found = Self.find(page)
        #expect(found.count == 1)
        #expect(found.first?.kind == .shadow && found.first?.side == .bottom)
    }

    /// A footer rule with text below it is printed, not an edge: there's ink between it and the edge.
    @Test func leavesFooterRuleAlone() {
        var page = Self.music
        Self.line(&page, from: (300, 2050), to: (1400, 2050), thickness: 2)
        for x in stride(from: 320, to: 900, by: 22) { Self.fill(&page, x: x, y: 2075, w: 12, h: 18) }
        #expect(Self.find(page).isEmpty)
    }

    /// A pedal mark below the music: a line with hooked ends.
    @Test func leavesHookedLineAlone() {
        var page = Self.music
        Self.line(&page, from: (400, 2090), to: (900, 2090), thickness: 2)
        Self.line(&page, from: (400, 2060), to: (400, 2090), thickness: 2)
        Self.line(&page, from: (900, 2060), to: (900, 2090), thickness: 2)
        #expect(Self.find(page).isEmpty)
    }

    /// "Ped." and its dashes: the line carries on into text.
    @Test func leavesDashedLineAfterTextAlone() {
        var page = Self.music
        for (i, x) in [300, 318, 336].enumerated() { Self.fill(&page, x: x, y: 2080 - i, w: 12, h: 20) }
        for x in stride(from: 365, to: 1100, by: 40) { Self.line(&page, from: (Double(x), 2092), to: (Double(x + 25), 2092)) }
        #expect(Self.find(page).isEmpty)
    }

    /// Handwriting in the margin near an edge: letter-sized shapes, no line.
    @Test func leavesWritingInTheMarginAlone() {
        var page = Self.music
        for (i, x) in stride(from: 60, to: 600, by: 30).enumerated() {
            Self.line(&page, from: (Double(x), 120), to: (Double(x + 12), Double(100 + (i % 3) * 8)), thickness: 3)
            Self.line(&page, from: (Double(x + 12), Double(100 + (i % 3) * 8)), to: (Double(x + 20), 122), thickness: 3)
        }
        #expect(Self.find(page).isEmpty)
    }

    /// A system's bracket, a staff space and a half before the staves, is part of the music.
    @Test func leavesBracketAlone() {
        var page = Self.music
        Self.line(&page, from: (270, 300), to: (270, 1900), thickness: 4)
        #expect(Self.find(page).isEmpty)
    }

    /// A bracket drawn in the margin by hand ("[" over several staves): its ends turn.
    @Test func leavesHandDrawnBracketAlone() {
        var page = Self.music
        Self.line(&page, from: (120, 400), to: (122, 900), thickness: 3)
        Self.line(&page, from: (120, 400), to: (160, 398), thickness: 3)
        Self.line(&page, from: (122, 900), to: (162, 903), thickness: 3)
        #expect(Self.find(page).isEmpty)
    }

    /// A line drawn by hand down the margin wavers: it isn't straight.
    @Test func leavesWavyLineAlone() {
        var page = Self.music
        var last = (130.0, 400.0)
        for y in stride(from: 410.0, through: 1000, by: 10) {
            let next = (130 + 18 * sin(y / 70), y)
            Self.line(&page, from: last, to: next, thickness: 3)
            last = next
        }
        #expect(Self.find(page).isEmpty)
    }

    /// A shadow with writing in it isn't touched.
    @Test func leavesShadowWithWritingAlone() {
        var page = Self.music
        Self.fill(&page, x: 0, y: 2100, w: 900, h: 100, level: 170)
        for x in stride(from: 100, to: 600, by: 40) { Self.fill(&page, x: x, y: 2130, w: 14, h: 24, level: 20) }
        #expect(Self.find(page).isEmpty)
    }
}
