#if canImport(Vision) && canImport(ImageIO)
import Foundation
import ScorePrepCore

/// The page numbers found on one PDF page.
public struct PDFPageNumberScan: Sendable, Codable {
    public var page: Int
    public var staffCount: Int
    /// Size of the page image, in pixels.
    public var width = 0
    public var height = 0
    public var readings: [MarkReading]
    /// Where the music is, for placing added numbers (absent in scans saved before B2).
    public var geometry: PageGeometry?
    /// Ink near the top of the page, so added numbers never cover anything.
    public var topInk: InkGrid?
    /// The same with the page's edge marks (Feature E) left out, for when they are whited out on
    /// export; nil if the page has none.
    public var topInkWithoutEdges: InkGrid?
    /// Set if the page wasn't scanned (not a single supported image, or decoding failed).
    public var skipped: String?
    /// Crowded marks in the outer top corners (`MarginMarks.findCrowded`), read; only for checking
    /// a worked-out number, never for finding one (absent in older scans).
    public var crowded: [MarkReading]?
}

/// Finds the existing page numbers of a PDF's pages and works out songs and missing numbers.
/// Changes nothing.
public enum PDFPageNumbers {
    public static func scan(
        _ url: URL, pages selection: Set<Int>? = nil,
        jobs: Int = ProcessInfo.processInfo.activeProcessorCount
    ) async throws -> [PDFPageNumberScan] {
        let pdf = try ScanPDF(url: url)
        var results: [PDFPageNumberScan] = []
        var work: [(Int, PageImage)] = []
        for number in 1..<pdf.pageCount + 1 where selection?.contains(number) ?? true {
            switch pdf.content(ofPage: number) {
            case .unsupported(let reason):
                results.append(PDFPageNumberScan(page: number, staffCount: 0, readings: [], skipped: reason))
            case .image(let image):
                work.append((number, image))
            }
        }
        await withTaskGroup(of: PDFPageNumberScan.self) { group in
            var next = 0
            func addNext() {
                guard next < work.count else { return }
                let (number, image) = work[next]
                next += 1
                group.addTask {
                    do {
                        return try await scanPage(number, try PageImageCodec.decode(image),
                                                  dpi: image.dpi > 0 ? image.dpi : nil)
                    } catch {
                        return PDFPageNumberScan(page: number, staffCount: 0, readings: [], skipped: "\(error)")
                    }
                }
            }
            for _ in 0..<max(1, jobs) { addNext() }
            for await r in group {
                results.append(r)
                addNext()
            }
        }
        return results.sorted { $0.page < $1.page }
    }

    public static func scanPage(_ number: Int, _ raster: Raster, dpi: Double?) async throws -> PDFPageNumberScan {
        try await scanPage(number, raster, analysis: PageAnalyzer.analyze(raster), dpi: dpi)
    }

    /// Scans a page already analyzed (e.g. by the straightener, which analyses the original first).
    /// `dpi` is the image's resolution (nil if unknown); `artifacts`, the page's edge marks if
    /// already found with that analysis and resolution.
    public static func scanPage(_ number: Int, _ raster: Raster, analysis: PageAnalysis, dpi: Double?,
                                artifacts: [EdgeArtifact]? = nil) async throws -> PDFPageNumberScan {
        let ink = Binarizer.inkMask(raster)
        let marks = MarginMarks.find(ink: ink, analysis: analysis)
        var readings = try await PageNumberReader.read(marks, in: raster)
        let gray = raster.grayscale()
        for i in readings.indices where readings[i].mark.band == .top {
            let (value, _) = PageNumberReader.parse(readings[i].text)
            guard let value else { continue }
            readings[i].style = PageNumberRenderer.style(of: readings[i].mark, text: String(value), in: gray)
        }
        // In a request of their own, so the marks above are read exactly as before.
        let crowdedMarks = MarginMarks.findCrowded(ink: ink, analysis: analysis, excluding: marks)
        let crowded = try await PageNumberReader.read(crowdedMarks, in: raster)
        // Copy edges and shadows (Feature E) don't stand in a new number's way on pages where
        // they are whited out on export (`layoutInputs` picks the grid by the page's switch).
        let artifacts = artifacts ?? EdgeArtifacts.find(raster, analysis: analysis, dpi: dpi)
        var withoutEdges: InkGrid?
        if !artifacts.isEmpty {
            var cleaned = ink
            for artifact in artifacts {
                for run in artifact.runs where run.y >= 0 && run.y < cleaned.height {
                    for x in max(0, run.x0)..<min(cleaned.width, max(run.x0, run.x1)) { cleaned.bits[run.y * cleaned.width + x] = 0 }
                }
            }
            withoutEdges = InkGrid(ink: cleaned)
        }
        return PDFPageNumberScan(page: number, staffCount: analysis.fits.count, width: raster.width,
                                 height: raster.height, readings: readings, geometry: PageGeometry(analysis),
                                 topInk: InkGrid(ink: ink), topInkWithoutEdges: withoutEdges, skipped: nil,
                                 crowded: crowded)
    }

    /// The layout's input for scanned pages (B2): where the music is, and the marks.
    /// `removeEdges` says whether a scan's page has its edge marks whited out on export, so a new
    /// number may go where they are.
    public static func layoutInputs(_ scans: [PDFPageNumberScan],
                                    removeEdges: (PDFPageNumberScan) -> Bool) -> [PageLayoutInput] {
        scans.map { s in
            PageLayoutInput(
                geometry: s.geometry ?? PageGeometry(width: s.width, height: s.height),
                marks: s.readings.map { r in
                    LayoutMark(mark: r.mark, value: PageNumberReader.parse(r.text).0, text: r.text, style: r.style)
                },
                topInk: removeEdges(s) ? s.topInkWithoutEdges ?? s.topInk : s.topInk,
                crowded: (s.crowded ?? []).map { r in
                    LayoutMark(mark: r.mark, value: PageNumberReader.parse(r.text).0, text: r.text)
                })
        }
    }

    /// The sequencer's input for scanned pages: every reading that parsed as a number.
    public static func inputs(_ scans: [PDFPageNumberScan]) -> [PageNumberInput] {
        scans.map { s in
            PageNumberInput(page: s.page, staffCount: s.staffCount, candidates: s.readings.compactMap { r in
                // Parsed again (not r.value), so saved scans follow changes to the parser.
                let (value, parsedSuffix) = PageNumberReader.parse(r.text)
                guard let v = value else { return nil }
                let m = r.mark
                let suffix = parsedSuffix.isEmpty ? letterAfter(m, in: s.readings) : parsedSuffix
                return PageNumberCandidate(value: v, suffix: suffix,
                                           x: (Double(m.x) + Double(m.width) / 2) / Double(max(1, s.width)),
                                           y: (Double(m.y) + Double(m.height) / 2) / Double(max(1, s.height)),
                                           confidence: r.confidence)
            })
        }
    }

    /// A single letter written just to the right of a number mark (the "A" of "9A"), if any.
    static func letterAfter(_ m: MarginMark, in readings: [MarkReading]) -> String {
        for r in readings where r.mark != m && r.text.count == 1 {
            guard "ABCDabcd".contains(r.text) else { continue }
            let o = r.mark
            let gap = o.x - (m.x + m.width)
            let overlap = min(m.y + m.height, o.y + o.height) - max(m.y, o.y)
            if gap >= -m.height / 4, gap <= 2 * m.height, overlap > 0 { return r.text.uppercased() }
        }
        return ""
    }
}

#endif
