#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import ImageIO
import ScorePrepCore

/// How a page of a packet is straightened.
public enum StraightenMode: String, Sendable, Codable, CaseIterable {
    /// Rotation plus residual warp, falling back automatically (the default).
    case automatic
    /// Rotation only.
    case rotateOnly = "rotate-only"
    /// Not straightened; the page is copied unchanged.
    case off
}

/// One page of an output packet: page `page` (1-based) of `sources[source]`.
public struct PacketPage: Sendable, Equatable {
    public var source: Int
    public var page: Int
    public var mode: StraightenMode
    /// Page-number change to make (B2), if any; only approved changes are passed in.
    public var numbering: PageNumberDrawing?
    /// Whether to white out copy edges and scanner shadows along the page's edges (Feature E).
    public var removeEdges: Bool
    /// What was erased by hand (Feature J).
    public var erasures: [EraserStroke]
    /// The image it was erased on (`PageImage.fingerprint`). If the page now has another one, the
    /// erasures would hit the wrong places and are left out. Nil: not known, always erased.
    public var erasedOn: String?

    public init(source: Int, page: Int, mode: StraightenMode = .automatic, numbering: PageNumberDrawing? = nil,
                removeEdges: Bool = false, erasures: [EraserStroke] = [], erasedOn: String? = nil) {
        self.source = source
        self.page = page
        self.mode = mode
        self.numbering = numbering
        self.removeEdges = removeEdges
        self.erasures = erasures
        self.erasedOn = erasedOn
    }
}

public struct PDFStraightenSettings: Sendable {
    public var options = StraightenOptions()
    /// 1-based page numbers to straighten; nil means all. Other pages are copied unchanged.
    public var pages: Set<Int>?
    /// JPEG quality (0–1, ImageIO's scale) for re-encoded color pages. 0.5 is about libjpeg
    /// quality 79; scanner JPEGs are about 37–55, so re-encoding adds almost no visible loss
    /// (≈45 dB PSNR) and files grow by about 40%. 0.9 nearly triples the file size.
    public var jpegQuality = 0.5
    /// If set, a debug overlay of each processed page is written here.
    public var debugDirectory: URL?
    /// Number of pages processed at once.
    public var jobs = ProcessInfo.processInfo.activeProcessorCount

    public init() {}
}

public enum PDFPageStatus: String, Sendable, Codable {
    case straightened
    case rotatedOnly = "rotated-only"
    /// Analyzed, but nothing needed (or could safely be) changed, e.g. a text page.
    case unchanged
    /// Not straightened: outside the `--pages` selection, or straightening turned off.
    case skipped
    /// The page isn't a single supported image (see `reason`).
    case unsupported
    /// Processing failed (see `reason`); the page was copied unchanged.
    case failed
}

/// Description of a page's scanned image, for reports.
public struct PageImageInfo: Sendable, Codable, Equatable {
    public var width: Int
    public var height: Int
    public var bitsPerComponent: Int
    public var components: Int
    public var encoding: PageImageEncoding
    public var dpi: Double

    public init(_ image: PageImage) {
        width = image.width
        height = image.height
        bitsPerComponent = image.bitsPerComponent
        components = image.colorSpace.components
        encoding = image.encoding
        dpi = (image.dpi * 10).rounded() / 10
    }
}

public struct PDFPageResult: Sendable, Codable {
    /// Page number in the output (1-based).
    public var page: Int
    /// Index of the source PDF and page number within it (both equal to the input page for a
    /// single PDF).
    public var source = 0
    public var sourcePage = 0
    public var status: PDFPageStatus
    public var reason: String?
    public var image: PageImageInfo?
    /// The straightening report (absent for pages that weren't analyzed).
    public var report: PageReport?
    /// The page number written on the page (B2), if one was.
    public var numberDrawn: String?
    /// How many copy edges and shadows were whited out (Feature E), if any.
    public var edgesRemoved: Int?
    /// True if what was erased by hand was left out because the page's image has changed.
    public var erasuresHeldBack: Bool?
    /// Staff angle and bend measured on the input page.
    public var before: PageMeasurement?
    /// Encoded image size before and after (bytes; uncompressed sample size for Flate images).
    public var inputBytes: Int?
    public var outputBytes: Int?
    public var seconds: Double = 0

    public var summary: String {
        var s: String
        switch status {
        case .straightened, .rotatedOnly, .unchanged:
            s = report?.summary ?? status.rawValue
        case .skipped:
            s = "skipped, copied"
        case .unsupported, .failed:
            s = "\(status.rawValue), copied unchanged"
            if let reason { s += " (\(reason))" }
        }
        return s
    }
}

public struct PDFStraightenResult: Sendable, Codable {
    public var input: String
    public var output: String
    public var pages: [PDFPageResult]
    /// Things the output doesn't preserve, e.g. bookmarks.
    public var warnings: [String]
    public var seconds: Double
}

/// Straightens every page of a scanned PDF and writes a new PDF.
///
/// Each page's embedded image is extracted without re-rendering, straightened, re-encoded the
/// way it was stored (JPEG, 1-bit or lossless), and drawn back with the same placement and page
/// boxes. Pages that are unchanged, not selected or not a single image are copied as they are;
/// Quartz writes their image data through untouched.
public enum PDFStraightener {
    public enum Error: Swift.Error, CustomStringConvertible {
        case outputIsInput
        case cannotWrite(URL)
        case noSuchPage(source: Int, page: Int)
        public var description: String {
            switch self {
            case .outputIsInput: return "the output file must not be the input file"
            case .noSuchPage(let source, let page): return "source \(source + 1) has no page \(page)"
            case .cannotWrite(let u): return "cannot write PDF to \(u.path)"
            }
        }
    }

    /// Straightens one PDF (all pages, or `settings.pages`) into `output`.
    public static func run(
        input: URL, output: URL, settings: PDFStraightenSettings = .init(),
        progress: (PDFPageResult, _ done: Int, _ total: Int) -> Void = { _, _, _ in }
    ) async throws -> PDFStraightenResult {
        let count = try ScanPDF(url: input).pageCount
        let pages = (1..<count + 1).map { n in
            PacketPage(source: 0, page: n, mode: settings.pages.map { $0.contains(n) } ?? true ? .automatic : .off)
        }
        return try await runPacket(sources: [input], pages: pages, output: output, settings: settings,
                                   progress: progress)
    }

    /// Builds one PDF from `pages` of `sources`, straightening each page according to its mode.
    /// Document info (Title, Creator…) is taken from the first source.
    public static func runPacket(
        sources: [URL], pages: [PacketPage], output: URL, settings: PDFStraightenSettings = .init(),
        progress: (PDFPageResult, _ done: Int, _ total: Int) -> Void = { _, _, _ in }
    ) async throws -> PDFStraightenResult {
        let start = Date()
        if sources.contains(where: { isSameFile($0, output) }) { throw Error.outputIsInput }
        let pdfs = try sources.map { try ScanPDF(url: $0) }
        let n = pages.count
        if let dir = settings.debugDirectory {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Collect page images (cheap: JPEG bytes are copied, not decoded).
        var results = [PDFPageResult?](repeating: nil, count: n + 1)
        var work: [(Int, PageImage, PacketPage)] = []
        var heldBack: Set<Int> = []
        for (i, var packetPage) in pages.enumerated() {
            let number = i + 1
            guard pdfs.indices.contains(packetPage.source),
                  (1...max(1, pdfs[packetPage.source].pageCount)).contains(packetPage.page)
            else { throw Error.noSuchPage(source: packetPage.source, page: packetPage.page) }
            var result = PDFPageResult(page: number, source: packetPage.source, sourcePage: packetPage.page,
                                       status: .skipped)
            switch pdfs[packetPage.source].content(ofPage: packetPage.page) {
            case .unsupported(let reason):
                result.status = .unsupported
                result.reason = reason
                results[number] = result
            case .image(let image):
                if !packetPage.erasures.isEmpty, let on = packetPage.erasedOn, on != image.fingerprint {
                    packetPage.erasures = []
                    heldBack.insert(number)
                    result.erasuresHeldBack = true
                }
                if packetPage.mode == .off && packetPage.numbering == nil && !packetPage.removeEdges
                    && packetPage.erasures.isEmpty {
                    result.image = PageImageInfo(image)
                    results[number] = result
                } else {
                    work.append((number, image, packetPage))
                }
            }
        }
        var done = 0
        for r in results.compactMap({ $0 }) {
            done += 1
            progress(r, done, n)
        }

        // Straighten in parallel, at most `jobs` pages at a time.
        var encoded = [EncodedPageImage?](repeating: nil, count: n + 1)
        let jobs = max(1, settings.jobs)
        await withTaskGroup(of: (PDFPageResult, EncodedPageImage?).self) { group in
            var next = 0
            func addNext() {
                guard next < work.count else { return }
                let (number, image, packetPage) = work[next]
                next += 1
                group.addTask {
                    processPage(number, image, mode: packetPage.mode, numbering: packetPage.numbering,
                                removeEdges: packetPage.removeEdges, erasures: packetPage.erasures, settings: settings)
                }
            }
            for _ in 0..<jobs { addNext() }
            for await (partial, image) in group {
                var result = partial
                result.source = pages[result.page - 1].source
                result.sourcePage = pages[result.page - 1].page
                if heldBack.contains(result.page) { result.erasuresHeldBack = true }
                results[result.page] = result
                encoded[result.page] = image
                done += 1
                progress(result, done, n)
                addNext()
            }
        }
        try Task.checkCancellation()

        let pageResults = (1..<n + 1).compactMap { results[$0] }
        var outputPages: [(CGPDFPage, EncodedPageImage?)] = []
        for (i, packetPage) in pages.enumerated() {
            guard let page = pdfs[packetPage.source].page(packetPage.page) else {
                throw Error.noSuchPage(source: packetPage.source, page: packetPage.page)
            }
            outputPages.append((page, encoded[i + 1]))
        }
        try write(outputPages, info: pdfs.first?.info ?? [:], to: output)
        let dropped = Set(pdfs.flatMap(\.droppedFeatures)).sorted()
        return PDFStraightenResult(input: sources.map(\.path).joined(separator: ", "), output: output.path,
                                   pages: pageResults, warnings: dropped.map { "not carried over: \($0)" },
                                   seconds: Date().timeIntervalSince(start))
    }

    /// Decodes, straightens and re-encodes one page. Returns nil for the image if the page is
    /// to be copied unchanged.
    static func processPage(_ number: Int, _ image: PageImage, mode: StraightenMode = .automatic,
                            numbering: PageNumberDrawing? = nil, removeEdges: Bool = false,
                            erasures: [EraserStroke] = [], settings: PDFStraightenSettings) -> (PDFPageResult, EncodedPageImage?)
    {
        let start = Date()
        var result = PDFPageResult(page: number, status: .failed, image: PageImageInfo(image),
                                   inputBytes: image.data.count)
        defer { result.seconds = Date().timeIntervalSince(start) }
        do {
            let raster = try PageImageCodec.decode(image)
            var output = raster
            var numberingChanged = false, artifactsChanged = false
            // Edges are found on the original, with its analysis, which straightening then reuses.
            let original = removeEdges ? PageAnalyzer.analyze(raster) : nil
            let artifacts = original.map { EdgeArtifacts.find(raster, analysis: $0, dpi: image.dpi > 0 ? image.dpi : nil) } ?? []
            if mode == .off {
                result.status = .skipped
            } else {
                var options = settings.options
                if mode == .rotateOnly { options.rotateOnly = true }
                let planned = PageNumberRenderer.corrections(for: raster, options: options, numbering: numbering,
                                                             artifacts: artifacts, analysis: original)
                result.report = planned.report
                result.before = PageMeasurement(planned.analysis)
                if let dir = settings.debugDirectory {
                    let overlay = DebugOverlay.render(raster, analysis: planned.analysis)
                    try ImageFileIO.save(overlay, to: dir.appendingPathComponent(String(format: "page-%03d.jpg", number)),
                                         jpegQuality: 0.8)
                }
                switch planned.report.action {
                case .unchanged: result.status = .unchanged
                case .straightened: result.status = .straightened
                case .rotatedOnly: result.status = .rotatedOnly
                }
                (output, numberingChanged, artifactsChanged) = PageNumberRenderer.renderReportingChange(
                    raster, corrections: planned.corrections, numbering: numbering, artifacts: artifacts,
                    erasures: erasures)
            }
            if mode == .off {
                (output, numberingChanged, artifactsChanged) = PageNumberRenderer.renderReportingChange(
                    raster, corrections: [], numbering: numbering, artifacts: artifacts, erasures: erasures)
            }
            if artifactsChanged { result.edgesRemoved = artifacts.count }
            // Only pages the change actually reached count as numbered.
            if let numbering, numberingChanged {
                result.numberDrawn = numbering.text.isEmpty ? "letter removed" : numbering.text
            }
            if output == raster {
                // Nothing changed: copy the page as it is.
                result.seconds = Date().timeIntervalSince(start)
                return (result, nil)
            }
            let out = try PageImageCodec.encode(output, like: image, jpegQuality: settings.jpegQuality)
            result.outputBytes = out.byteCount
            result.seconds = Date().timeIntervalSince(start)
            return (result, out)
        } catch {
            result.status = .failed
            result.reason = "\(error)"
            result.seconds = Date().timeIntervalSince(start)
            return (result, nil)
        }
    }

    // MARK: Writing

    /// Writes `pages` in order, drawing the replacement image where there is one and copying the
    /// source page otherwise. Writes to a temporary file first, so a failure never leaves a
    /// partial output.
    static func write(_ pages: [(CGPDFPage, EncodedPageImage?)], info: [String: String], to output: URL) throws {
        let dir = output.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".\(output.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temp) }

        var aux: [CFString: Any] = [:]
        let keys: [(String, CFString)] = [("Title", kCGPDFContextTitle), ("Author", kCGPDFContextAuthor),
                                          ("Subject", kCGPDFContextSubject), ("Keywords", kCGPDFContextKeywords),
                                          ("Creator", kCGPDFContextCreator)]
        for (key, cgKey) in keys { if let v = info[key] { aux[cgKey] = v } }
        guard let ctx = CGContext(temp as CFURL, mediaBox: nil, aux as CFDictionary) else {
            throw Error.cannotWrite(output)
        }
        for (page, replacement) in pages {
            let (boxes, transform) = pageSetup(page)
            ctx.beginPDFPage(boxes as CFDictionary)
            ctx.saveGState()
            ctx.concatenate(transform)
            if let replacement, let cg = replacement.cgImage() {
                ctx.concatenate(replacement.placement)
                ctx.interpolationQuality = replacement.interpolate ? .default : .none
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            } else {
                ctx.drawPDFPage(page)
            }
            ctx.restoreGState()
            ctx.endPDFPage()
        }
        ctx.closePDF()

        if FileManager.default.fileExists(atPath: output.path) {
            _ = try FileManager.default.replaceItemAt(output, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: output)
        }
    }

    /// Page boxes for the output page, and the transform from the source page's space.
    /// Pages with /Rotate get the rotation baked in, since Quartz can't write /Rotate.
    private static func pageSetup(_ page: CGPDFPage) -> ([CFString: Any], CGAffineTransform) {
        func data(_ r: CGRect) -> Data {
            var r = r
            return Data(bytes: &r, count: MemoryLayout<CGRect>.size)
        }
        let rotation = ((Int(page.rotationAngle) % 360) + 360) % 360
        let media = page.getBoxRect(.mediaBox)
        if rotation != 0 {
            let crop = page.getBoxRect(.cropBox)
            let size = rotation % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
            let box = CGRect(origin: .zero, size: size)
            let t = page.getDrawingTransform(.cropBox, rect: box, rotate: 0, preserveAspectRatio: true)
            return ([kCGPDFContextMediaBox: data(box)], t)
        }
        var boxes: [CFString: Any] = [kCGPDFContextMediaBox: data(media)]
        let others: [(CGPDFBox, CFString)] = [(.cropBox, kCGPDFContextCropBox), (.bleedBox, kCGPDFContextBleedBox),
                                              (.trimBox, kCGPDFContextTrimBox), (.artBox, kCGPDFContextArtBox)]
        for (box, key) in others {
            let r = page.getBoxRect(box)
            if r != media { boxes[key] = data(r) }
        }
        return (boxes, .identity)
    }

    static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        let ra = a.standardizedFileURL.resolvingSymlinksInPath()
        let rb = b.standardizedFileURL.resolvingSymlinksInPath()
        if ra.path == rb.path { return true }
        let fm = FileManager.default
        guard let ia = try? fm.attributesOfItem(atPath: ra.path)[.systemFileNumber] as? Int,
              let ib = try? fm.attributesOfItem(atPath: rb.path)[.systemFileNumber] as? Int,
              let da = try? fm.attributesOfItem(atPath: ra.path)[.systemNumber] as? Int,
              let db = try? fm.attributesOfItem(atPath: rb.path)[.systemNumber] as? Int
        else { return false }
        return ia == ib && da == db
    }
}
#endif
