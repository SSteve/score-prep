#if canImport(Vision) && canImport(ImageIO)
import Foundation
import Testing
@testable import ScorePrepCore
@testable import ScorePrepPlatform

/// Steve's Feature B examples (plan.md), on the real scans. Skipped when the Git LFS files
/// haven't been downloaded.
@Suite struct PageNumberScanTests {
    static func plan(_ file: String, pages: ClosedRange<Int>) async throws -> [Int: PageNumberAssignment] {
        let url = try #require(scan(file))
        let scans = try await PDFPageNumbers.scan(url, pages: Set(pages))
        let plan = PageNumberSequencer.plan(PDFPageNumbers.inputs(scans))
        return Dictionary(uniqueKeysWithValues: plan.pages.map { ($0.page, $0) })
    }

    /// fa25: p. 106's cut-off number, title page p. 108, and the renumbered repeats of pp. 116–134.
    @Test(.enabled(if: scan("SMC Fall 2025 marked music.pdf") != nil)) func fall2025() async throws {
        let p = try await Self.plan("SMC Fall 2025 marked music.pdf", pages: 104...136)
        #expect(p[106]?.number == 13 && p[106]?.status == .inferred)
        #expect(p[108]?.status == .titlePage)
        #expect(p[115]?.number == 9 && p[115]?.status == .found)
        // Old:new from plan.md: 9A:10, 10:11, ..., 15B:23, ..., 22:28.
        #expect((116...134).map { p[$0]?.number } == (10...28).map { $0 })
        #expect((116...134).allSatisfy { p[$0]?.status == .renumbered })
        #expect(p[135]?.status == .noMusic)
    }

    /// fa25: p. 151 starts a new song with no title page at the publisher's 24 (Steve,
    /// 2026-12-16), and 25A on p. 153 renumbers the rest of it: 26–30.
    @Test(.enabled(if: scan("SMC Fall 2025 marked music.pdf") != nil)) func fall2025SecondRepeat() async throws {
        let p = try await Self.plan("SMC Fall 2025 marked music.pdf", pages: 146...162)
        #expect(p[150]?.number == 16 && p[150]?.status == .found)
        #expect(p[151]?.song != p[150]?.song)
        #expect(p[151]?.number == 24 && p[152]?.number == 25)
        #expect((153...157).map { p[$0]?.number } == (26...30).map { $0 })
        #expect((153...157).allSatisfy { p[$0]?.status == .renumbered })
        #expect(p[158]?.status == .titlePage)
    }

    /// fa26-2: missing p. 23 and cut-off p. 29; title pages with a number (p. 22); a song
    /// without a title page starting at printed p. 5 (p. 38).
    @Test(.enabled(if: scan("SMC Fall 2026 marked music part 2.pdf") != nil)) func fall2026part2() async throws {
        let p = try await Self.plan("SMC Fall 2026 marked music part 2.pdf", pages: 1...40)
        #expect(p[1]?.status == .titlePage)
        #expect(p[8]?.status == .titlePage)
        #expect(p[22]?.number == 3)
        #expect(p[23]?.number == 4 && p[23]?.status == .inferred)
        #expect(p[29]?.number == 10 && p[29]?.status == .inferred)
        #expect(p[38]?.number == 5 && p[38]?.status == .found)
        #expect(p[38]?.song != p[37]?.song)
    }

    /// fa26-2 p. 23: the printed 4 is mostly cut off. It counts as printed, so nothing is added by
    /// itself, but a 4 is offered to add anyway (Feature I).
    @Test(.enabled(if: scan("SMC Fall 2026 marked music part 2.pdf") != nil)) func cutOffNumberCanBeAddedAnyway() async throws {
        let url = try #require(scan("SMC Fall 2026 marked music part 2.pdf"))
        let scans = try await PDFPageNumbers.scan(url, pages: Set(22...26))
        let inputs = PDFPageNumbers.layoutInputs(scans) { _ in true }
        let plan = PageNumberSequencer.plan(PDFPageNumbers.inputs(scans))
        let offered = PageNumberLayout.plan(PageNumberReview.review(plan), inputs: inputs)[1]
        #expect(offered.drawing == nil && offered.guess == nil && offered.printedUnread != nil)
        let anyway = try #require(offered.anyway)
        #expect(anyway.text == "4" && anyway.side == .left)
        let edit = PageNumberEdit(placement: PageNumberPlacement(anyway))
        #expect(PageNumberLayout.plan(PageNumberReview.review(plan, edits: [1: edit]), inputs: inputs)[1].drawing == anyway)
    }

    /// sp26 p. 5: the 4 is printed on the right, and something is in the way on the left. Placed by
    /// hand, the old 4 goes, and the page stays where it was.
    @Test(.enabled(if: scan("SMC Spring 2026 marked music.pdf") != nil)) func blockedMoveCanBePlacedByHand() async throws {
        let url = try #require(scan("SMC Spring 2026 marked music.pdf"))
        let scans = try await PDFPageNumbers.scan(url, pages: Set(3...7))
        let inputs = PDFPageNumbers.layoutInputs(scans) { _ in true }
        let plan = PageNumberSequencer.plan(PDFPageNumbers.inputs(scans))
        let reviewed = PageNumberReview.review(plan)
        #expect(reviewed[2].change == .move)
        let offered = PageNumberLayout.plan(reviewed, inputs: inputs)[2]
        #expect(offered.drawing == nil && offered.problem != nil)
        let guess = try #require(offered.guess)
        #expect(guess.text == "4" && guess.side == .left)
        let edit = PageNumberEdit(placement: PageNumberPlacement(guess))
        let placed = try #require(PageNumberLayout.plan(PageNumberReview.review(plan, edits: [2: edit]), inputs: inputs)[2].drawing)
        #expect(placed.manual && placed.whiteOuts.count == 1)
        guard case .image(let image) = try ScanPDF(url: url).content(ofPage: 5) else { Issue.record("no image"); return }
        let raster = try PageImageCodec.decode(image)
        #expect(PageNumberRenderer.corrections(for: raster, options: .init(), numbering: placed).corrections
                == PageNumberRenderer.corrections(for: raster, options: .init(), numbering: nil).corrections)
    }

    /// sp25-1: the Te Deum, numbered at the bottom, with p. 4 (p. 17) missing.
    @Test(.enabled(if: scan("SMC spring 25 part 1 marked.pdf") != nil)) func spring2025part1() async throws {
        let p = try await Self.plan("SMC spring 25 part 1 marked.pdf", pages: 14...29)
        #expect(p[16]?.status == .titlePage)
        #expect((17...29).map { p[$0]?.number } == (4...16).map { $0 })
        #expect(p[18]?.printed.map { $0.y > 0.5 } == true)
    }

    /// sp25-2: Laudate Coeli Dominum starts at a small printed "4" with a faint diagonal, which
    /// Vision reads only with the ink thickened; pp. 1–6 are then 4–9. Over the Rainbow starts at
    /// a printed 3 on p. 81, the page after For Good's last.
    @Test(.enabled(if: scan("SMC spring 25 part 2 marked.pdf") != nil)) func spring2025part2() async throws {
        let p = try await Self.plan("SMC spring 25 part 2 marked.pdf", pages: 1...10)
        #expect(p[1]?.number == 4 && p[1]?.status == .found)
        #expect((1...7).map { p[$0]?.number } == (4...10).map { $0 })
        let q = try await Self.plan("SMC spring 25 part 2 marked.pdf", pages: 76...86)
        #expect(q[81]?.number == 3 && q[81]?.status == .found)
        #expect(q[81]?.song != q[80]?.song)
    }
}

/// A test scan, or nil if Git LFS hasn't downloaded it (the file is then a small text pointer).
func scan(_ name: String) -> URL? {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("TestData").appendingPathComponent(name)
    guard let handle = try? FileHandle(forReadingFrom: url),
          let head = try? handle.read(upToCount: 5), head == Data("%PDF-".utf8)
    else { return nil }
    return url
}

/// Edge marks make room for a new page number only on pages whose marks are whited out on export.
@Suite struct PageNumberScanEdgeTests {
    @Test func edgeMarksMakeRoomOnlyWhenRemoved() async throws {
        let w = 1700, h = 2200
        let staves = SyntheticPage(width: 1300, height: 1700).render(.init()).grayscale()
        var page = Raster(width: w, height: h, channels: 1, fill: 245)
        for y in 0..<staves.height {
            for x in 0..<staves.width { page.data[(y + 350) * w + x + 200] = min(245, staves.data[y * staves.width + x]) }
        }
        // A copy edge a quarter inch below the top edge, across the page.
        for y in 48..<52 { for x in 100..<1600 { page.data[y * w + x] = 30 } }
        let scan = try await PDFPageNumbers.scanPage(1, page, dpi: 200)
        let cleaned = try #require(scan.topInkWithoutEdges, "the copy edge is found")
        func inkAtLine(_ grid: InkGrid?) -> Bool {
            guard let grid else { return false }
            return grid.cells[(50 / grid.cell) * grid.columns + 800 / grid.cell] != 0
        }
        #expect(inkAtLine(scan.topInk))
        #expect(!inkAtLine(cleaned))
        #expect(inkAtLine(PDFPageNumbers.layoutInputs([scan], removeEdges: { _ in false })[0].topInk))
        #expect(!inkAtLine(PDFPageNumbers.layoutInputs([scan], removeEdges: { _ in true })[0].topInk))
    }
}
#endif
