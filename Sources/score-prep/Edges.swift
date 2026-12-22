#if canImport(ImageIO)
import ArgumentParser
import Foundation
import ScorePrepCore
import ScorePrepPlatform

struct Edges: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "edges",
        abstract: "Find copy edges and scanner shadows along the page edges (Feature E).",
        discussion: """
            Changes nothing. Lists, per page, the lines and shadows that would be whited out. \
            With --overlays, also saves each page that has any, reduced, with them in red and \
            the music area that is kept clear outlined in blue.
            """
    )

    @Argument(help: "Input PDFs.")
    var inputs: [String]

    @Option(help: "Pages to include, e.g. 2-55 or 1,3,7-9 (default: all).")
    var pages: String?

    @Option(help: "Directory for overlays of pages with something found.")
    var overlays: String?

    @Option(help: "Number of pages to process at once (default: number of cores).")
    var jobs: Int?

    @Flag(help: "Print results as JSON.")
    var json = false

    @Flag(help: "Also say why each long piece or shadow near an edge was left alone.")
    var explain = false

    struct PageResult: Encodable {
        var file: String
        var page: Int
        var dpi: Double
        var reasons: [String]?
        var artifacts: [Found]
        /// Why the page couldn't be looked at (not a single image, or unreadable), if so.
        var skipped: String?
        /// Why the overlay couldn't be saved, if so.
        var overlayError: String?
    }

    struct Found: Encodable {
        var kind: EdgeArtifact.Kind
        var side: EdgeArtifact.Side
        /// Box in inches from the top left.
        var x: Double, y: Double, width: Double, height: Double
    }

    func run() async throws {
        let overlayDir = overlays.map { URL(fileURLWithPath: $0) }
        if let overlayDir { try FileManager.default.createDirectory(at: overlayDir, withIntermediateDirectories: true) }
        var all: [PageResult] = []
        for input in inputs {
            let url = URL(fileURLWithPath: input)
            let pdf = try ScanPDF(url: url)
            let selection = try pages.map { try PageSelection.parse($0, pageCount: pdf.pageCount) }
            let numbers = (1...max(1, pdf.pageCount)).filter { selection?.contains($0) ?? true }
            let name = url.deletingPathExtension().lastPathComponent
            var results: [PageResult] = []
            await withTaskGroup(of: PageResult.self) { group in
                var next = 0
                func addNext() {
                    guard next < numbers.count else { return }
                    let n = numbers[next]
                    next += 1
                    group.addTask { Self.process(url: url, name: name, page: n, overlayDir: overlayDir, explain: explain) }
                }
                for _ in 0..<(jobs ?? ProcessInfo.processInfo.activeProcessorCount) { addNext() }
                for await r in group {
                    results.append(r)
                    addNext()
                }
            }
            results.sort { $0.page < $1.page }
            all += results
            if !json {
                for r in results where r.skipped != nil {
                    print("\(name) p\(r.page): skipped: \(r.skipped!)")
                }
                for r in results where r.skipped == nil && (!r.artifacts.isEmpty || !(r.reasons ?? []).isEmpty) {
                    let list = r.artifacts.map {
                        String(format: "%@ %@ (%.2f, %.2f) %.2f × %.2f in", $0.kind.rawValue, $0.side.rawValue,
                               $0.x, $0.y, $0.width, $0.height)
                    }
                    print("\(name) p\(r.page): " + (list.isEmpty ? "nothing" : list.joined(separator: "; ")))
                    for why in r.reasons ?? [] { print("    left alone: \(why)") }
                    if let e = r.overlayError { print("    overlay not saved: \(e)") }
                }
                let pagesWith = results.filter { !$0.artifacts.isEmpty }.count
                let skipped = results.filter { $0.skipped != nil }.count
                let looked = results.count - skipped
                print("\(name): \(pagesWith) of \(looked) pages with edge artifacts"
                      + (skipped > 0 ? " (\(skipped) page\(skipped == 1 ? "" : "s") skipped)" : ""))
            }
        }
        if json { try printJSON(all) }
    }

    static func process(url: URL, name: String, page: Int, overlayDir: URL?, explain: Bool) -> PageResult {
        func skipped(_ why: String) -> PageResult {
            PageResult(file: name, page: page, dpi: 0, artifacts: [], skipped: why)
        }
        let image: PageImage, raster: Raster
        do {
            switch try ScanPDF(url: url).content(ofPage: page) {
            case .unsupported(let reason): return skipped(reason)
            case .image(let i): image = i
            }
            raster = try PageImageCodec.decode(image)
        } catch {
            return skipped("\(error)")
        }
        let analysis = PageAnalyzer.analyze(raster)
        let dpi = image.dpi > 0 ? image.dpi : EdgeArtifacts.assumedDPI(width: raster.width, height: raster.height)
        var reasons: [String] = []
        let found = EdgeArtifacts.find(raster, analysis: analysis, dpi: dpi, trace: explain ? { reasons.append($0) } : nil)
        var overlayError: String?
        if let overlayDir, !found.isEmpty {
            let overlay = render(raster, found: found, music: EdgeArtifacts.musicBlock(analysis, parameters: .init()))
            do {
                try ImageFileIO.save(overlay, to: overlayDir.appendingPathComponent(String(format: "%@-p%03d.jpg", name, page)),
                                     jpegQuality: 0.7)
            } catch {
                overlayError = "\(error)"
            }
        }
        return PageResult(file: name, page: page, dpi: dpi, reasons: explain ? reasons : nil, artifacts: found.map {
            Found(kind: $0.kind, side: $0.side, x: $0.box.x / dpi, y: $0.box.y / dpi,
                  width: $0.box.width / dpi, height: $0.box.height / dpi)
        }, overlayError: overlayError)
    }

    /// The page at half size, artifacts in red, the music block outlined in blue.
    static func render(_ raster: Raster, found: [EdgeArtifact], music: PixelRect?) -> Raster {
        var page = raster.rgb()
        for artifact in found {
            for run in artifact.runs {
                for x in max(0, run.x0)..<min(page.width, run.x1) {
                    let i = (run.y * page.width + x) * 3
                    // Red, darker where the ink is.
                    let v = page.data[i]
                    page.data[i] = 255; page.data[i + 1] = v / 3; page.data[i + 2] = v / 3
                }
            }
        }
        // A box around each, easy to see on a thumbnail.
        for artifact in found {
            let b = artifact.box, pad = 12
            let x0 = max(0, Int(b.x) - pad), x1 = min(page.width - 1, Int(b.maxX) + pad)
            let y0 = max(0, Int(b.y) - pad), y1 = min(page.height - 1, Int(b.maxY) + pad)
            for t in 0..<6 {
                for x in x0...x1 { for y in [y0 + t, y1 - t] { setColor(&page, x, y, artifact.kind == .line ? (240, 120, 0) : (200, 0, 200)) } }
                for y in y0...y1 { for x in [x0 + t, x1 - t] { setColor(&page, x, y, artifact.kind == .line ? (240, 120, 0) : (200, 0, 200)) } }
            }
        }
        if let music {
            let x0 = max(0, Int(music.x)), x1 = min(page.width - 1, Int(music.maxX))
            let y0 = max(0, Int(music.y)), y1 = min(page.height - 1, Int(music.maxY))
            if x0 < x1, y0 < y1 {
                for t in 0..<3 {
                    for x in x0...x1 { for y in [y0 + t, y1 - t] { setBlue(&page, x, y) } }
                    for y in y0...y1 { for x in [x0 + t, x1 - t] { setBlue(&page, x, y) } }
                }
            }
        }
        // Half size.
        let w = page.width / 2, h = page.height / 2
        var small = Raster(width: w, height: h, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<3 {
                    var s = 0
                    for dy in 0..<2 { for dx in 0..<2 { s += Int(page.data[((2 * y + dy) * page.width + 2 * x + dx) * 3 + c]) } }
                    small.data[(y * w + x) * 3 + c] = UInt8(s / 4)
                }
            }
        }
        return small
    }

    static func setBlue(_ page: inout Raster, _ x: Int, _ y: Int) { setColor(&page, x, y, (40, 90, 230)) }

    static func setColor(_ page: inout Raster, _ x: Int, _ y: Int, _ c: (UInt8, UInt8, UInt8)) {
        guard x >= 0, y >= 0, x < page.width, y < page.height else { return }
        let i = (y * page.width + x) * 3
        page.data[i] = c.0; page.data[i + 1] = c.1; page.data[i + 2] = c.2
    }
}
#endif
