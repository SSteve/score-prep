#if canImport(ImageIO)
import ArgumentParser
import Foundation
import ScorePrepCore
import ScorePrepPlatform

struct Straighten: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Straighten the staff lines on every page of a scanned PDF.",
        discussion: """
            Writes a new PDF; the input is never modified. Each page's scanned image is \
            straightened and re-encoded the way it was stored (JPEG at --jpeg-quality, 1-bit \
            pages as 1-bit). Pages without staves, pages outside --pages, and pages that aren't \
            a single scanned image are copied unchanged.
            """
    )

    @Argument(help: "Input PDF.")
    var input: String

    @Option(name: .shortAndLong, help: "Output PDF path (must differ from the input).")
    var output: String

    @Option(help: "Pages to straighten, e.g. 2-55 or 1,3,7-9 (default: all). Others are copied.")
    var pages: String?

    @Flag(help: "Only rotate; skip the residual warp.")
    var rotateOnly = false

    @Option(help: """
        JPEG quality for re-encoded color pages, 1–100, on Apple's ImageIO scale. 50 is \
        about quality 79 in libjpeg or Photoshop terms; the scanner's own JPEGs are about 37–55.
        """)
    var jpegQuality = 50

    @Option(name: .customLong("debug"), help: "Directory for debug overlays of the detected staff lines.")
    var debugDirectory: String?

    @Option(help: "Number of pages to process at once (default: number of cores).")
    var jobs: Int?

    @Flag(help: """
        Also make the page-number changes (Feature B) the automatic plan proposes, with no \
        review. For testing; the app makes only changes Steve has approved.
        """)
    var pageNumbers = false

    @Flag(help: "Also white out copy edges and scanner shadows along the page edges (Feature E).")
    var edges = false

    @Option(help: "With --page-numbers: directory for before/after images of each page-number change.")
    var pageNumberReview: String?

    @Flag(help: "Print the full report as JSON instead of one line per page.")
    var json = false

    @Flag(name: .shortAndLong, help: "Don't print progress.")
    var quiet = false

    func validate() throws {
        guard (1...100).contains(jpegQuality) else { throw ValidationError("--jpeg-quality must be 1–100") }
        if let jobs, jobs < 1 { throw ValidationError("--jobs must be at least 1") }
    }

    func run() async throws {
        let inputURL = URL(fileURLWithPath: input)
        let outputURL = URL(fileURLWithPath: output)
        var settings = PDFStraightenSettings()
        settings.options.rotateOnly = rotateOnly
        settings.jpegQuality = Double(jpegQuality) / 100
        settings.debugDirectory = debugDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let jobs { settings.jobs = jobs }
        if let pages {
            settings.pages = try PageSelection.parse(pages, pageCount: ScanPDF(url: inputURL).pageCount)
        }

        let showProgress = !quiet && !json
        let pageCount = try ScanPDF(url: inputURL).pageCount
        var packet = (1..<pageCount + 1).map { n in
            PacketPage(source: 0, page: n, mode: settings.pages.map { $0.contains(n) } ?? true
                       ? (rotateOnly ? .rotateOnly : .automatic) : .off,
                       removeEdges: edges && (settings.pages.map { $0.contains(n) } ?? true))
        }
        var drawings: [PageNumberDrawing?] = []
        var blocked: [PageNumberDrawing?] = []
        if pageNumbers {
            if showProgress { FileHandle.standardError.write(Data("Reading page numbers…\n".utf8)) }
            let scans = try await PDFPageNumbers.scan(inputURL, jobs: settings.jobs)
            let plan = PageNumberSequencer.plan(PDFPageNumbers.inputs(scans))
            let reviewed = PageNumberReview.review(plan)
            let layout = PageNumberLayout.plan(reviewed, inputs: PDFPageNumbers.layoutInputs(scans, removeEdges: { packet[$0.page - 1].removeEdges }))
            drawings = layout.map(\.drawing)
            blocked = layout.map(\.blockedDrawing)
            for (i, r) in layout.enumerated() where r.problem != nil {
                FileHandle.standardError.write(Data("p\(i + 1): \(reviewed[i].change.rawValue) \(reviewed[i].number.map(String.init) ?? "") not made: \(r.problem!.rawValue)\n".utf8))
            }
            for i in packet.indices where settings.pages.map({ $0.contains(i + 1) }) ?? true {
                packet[i].numbering = drawings[i]
            }
        }
        let result = try await PDFStraightener.runPacket(sources: [inputURL], pages: packet, output: outputURL,
                                                         settings: settings) {
            page, done, total in
            guard showProgress else { return }
            let width = String(total).count
            let counter = String(repeating: " ", count: width - String(done).count) + "\(done)/\(total)"
            var line = "[\(counter)] p\(page.page): \(page.summary)"
            if let n = page.numberDrawn { line += "; page number \(n)" }
            if let n = page.edgesRemoved { line += "; \(n) edge mark\(n == 1 ? "" : "s") removed" }
            if page.seconds > 0 { line += String(format: " [%.1f s]", page.seconds) }
            FileHandle.standardError.write(Data((line + "\n").utf8))
        }

        if let dir = pageNumberReview {
            try PageNumberReviewImages.writeBlocked(blocked, to: URL(fileURLWithPath: dir, isDirectory: true))
            try PageNumberReviewImages.write(input: inputURL, output: outputURL, drawings: drawings,
                                             pages: result.pages.filter { $0.numberDrawn != nil }.map(\.page),
                                             to: URL(fileURLWithPath: dir, isDirectory: true))
        }
        if json {
            try printJSON(result)
            return
        }
        let count = { (s: PDFPageStatus) in result.pages.filter { $0.status == s }.count }
        var parts = ["\(count(.straightened)) straightened"]
        for (status, label) in [(PDFPageStatus.rotatedOnly, "rotated only"), (.unchanged, "unchanged"),
                                (.skipped, "skipped"), (.unsupported, "unsupported"), (.failed, "failed")]
        where count(status) > 0 {
            parts.append("\(count(status)) \(label)")
        }
        let inSize = (try? FileManager.default.attributesOfItem(atPath: input)[.size] as? Int) ?? 0
        let outSize = (try? FileManager.default.attributesOfItem(atPath: output)[.size] as? Int) ?? 0
        print(String(format: "%@: %d pages (%@) in %.1f s; %.1f MB → %.1f MB",
                     output, result.pages.count, parts.joined(separator: ", "), result.seconds,
                     Double(inSize) / 1e6, Double(outSize) / 1e6))
        for warning in result.warnings { print("warning: \(warning)") }
        for page in result.pages where page.status == .failed || page.status == .unsupported {
            print("p\(page.page): \(page.summary)")
        }
        if count(.failed) > 0 { throw ExitCode(2) }
    }
}
#endif
