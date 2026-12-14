#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import ImageIO
import ScorePrepCore

public struct PDFStraightenSettings: Sendable {
    public var options = StraightenOptions()
    /// 1-based page numbers to straighten; nil means all. Other pages are copied unchanged.
    public var pages: Set<Int>?
    /// JPEG quality (0–1, ImageIO's scale) for re-encoded colour pages. 0.5 is about libjpeg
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
    /// Analysed, but nothing needed (or could safely be) changed, e.g. a text page.
    case unchanged
    /// Not in the `--pages` selection.
    case notSelected = "not-selected"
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
    public var page: Int
    public var status: PDFPageStatus
    public var reason: String?
    public var image: PageImageInfo?
    /// The straightening report (absent for pages that weren't analysed).
    public var report: PageReport?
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
        case .notSelected:
            s = "not selected, copied"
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
        public var description: String {
            switch self {
            case .outputIsInput: return "the output file must not be the input file"
            case .cannotWrite(let u): return "cannot write PDF to \(u.path)"
            }
        }
    }

    public static func run(
        input: URL, output: URL, settings: PDFStraightenSettings = .init(),
        progress: (PDFPageResult, _ done: Int, _ total: Int) -> Void = { _, _, _ in }
    ) async throws -> PDFStraightenResult {
        let start = Date()
        if isSameFile(input, output) { throw Error.outputIsInput }
        let pdf = try ScanPDF(url: input)
        let n = pdf.pageCount
        if let dir = settings.debugDirectory {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Collect page images (cheap: JPEG bytes are copied, not decoded).
        var results = [PDFPageResult?](repeating: nil, count: n + 1)
        var work: [(Int, PageImage)] = []
        for number in 1..<n + 1 {
            switch pdf.content(ofPage: number) {
            case .unsupported(let reason):
                results[number] = PDFPageResult(page: number, status: .unsupported, reason: reason)
            case .image(let image):
                if let pages = settings.pages, !pages.contains(number) {
                    results[number] = PDFPageResult(page: number, status: .notSelected, image: PageImageInfo(image))
                } else {
                    work.append((number, image))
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
                let (number, image) = work[next]
                next += 1
                group.addTask { processPage(number, image, settings: settings) }
            }
            for _ in 0..<jobs { addNext() }
            for await (result, image) in group {
                results[result.page] = result
                encoded[result.page] = image
                done += 1
                progress(result, done, n)
                addNext()
            }
        }

        let pageResults = (1..<n + 1).compactMap { results[$0] }
        try write(pdf, replacing: encoded, to: output)
        return PDFStraightenResult(input: input.path, output: output.path, pages: pageResults,
                                   warnings: pdf.droppedFeatures.map { "not carried over: \($0)" },
                                   seconds: Date().timeIntervalSince(start))
    }

    /// Decodes, straightens and re-encodes one page. Returns nil for the image if the page is
    /// to be copied unchanged.
    static func processPage(_ number: Int, _ image: PageImage, settings: PDFStraightenSettings)
        -> (PDFPageResult, EncodedPageImage?)
    {
        let start = Date()
        var result = PDFPageResult(page: number, status: .failed, image: PageImageInfo(image),
                                   inputBytes: image.data.count)
        defer { result.seconds = Date().timeIntervalSince(start) }
        do {
            let raster = try PageImageCodec.decode(image)
            let straightened = Straightener.straighten(raster, options: settings.options)
            result.report = straightened.report
            result.before = PageMeasurement(straightened.analysis)
            if let dir = settings.debugDirectory {
                let overlay = DebugOverlay.render(raster, analysis: straightened.analysis)
                try ImageFileIO.save(overlay, to: dir.appendingPathComponent(String(format: "page-%03d.jpg", number)),
                                     jpegQuality: 0.8)
            }
            switch straightened.report.action {
            case .unchanged:
                result.status = .unchanged
                result.seconds = Date().timeIntervalSince(start)
                return (result, nil)
            case .straightened: result.status = .straightened
            case .rotatedOnly: result.status = .rotatedOnly
            }
            let out = try PageImageCodec.encode(straightened.image, like: image, jpegQuality: settings.jpegQuality)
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

    /// Writes all pages of `pdf`, drawing `images[page]` in place of the original image where
    /// present. Writes to a temporary file first, so a failure never leaves a partial output.
    static func write(_ pdf: ScanPDF, replacing images: [EncodedPageImage?], to output: URL) throws {
        let dir = output.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".\(output.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temp) }

        var aux: [CFString: Any] = [:]
        let info = pdf.info
        let keys: [(String, CFString)] = [("Title", kCGPDFContextTitle), ("Author", kCGPDFContextAuthor),
                                          ("Subject", kCGPDFContextSubject), ("Keywords", kCGPDFContextKeywords),
                                          ("Creator", kCGPDFContextCreator)]
        for (key, cgKey) in keys { if let v = info[key] { aux[cgKey] = v } }
        guard let ctx = CGContext(temp as CFURL, mediaBox: nil, aux as CFDictionary) else {
            throw Error.cannotWrite(output)
        }
        for number in 1..<pdf.pageCount + 1 {
            guard let page = pdf.page(number) else { continue }
            let (boxes, transform) = pageSetup(page)
            ctx.beginPDFPage(boxes as CFDictionary)
            ctx.saveGState()
            ctx.concatenate(transform)
            if let replacement = images[number], let cg = replacement.cgImage() {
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

    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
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
