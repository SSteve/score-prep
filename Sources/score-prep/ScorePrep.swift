import ArgumentParser
import Foundation
import ScorePrepCore
#if canImport(ImageIO)
import ScorePrepPlatform
#endif

@main
struct ScorePrep: AsyncParsableCommand {
    #if canImport(Vision) && canImport(ImageIO)
    static let pdfCommands: [any ParsableCommand.Type] = [Straighten.self, PageNumbers.self, Edges.self]
    #elseif canImport(ImageIO)
    static let pdfCommands: [any ParsableCommand.Type] = [Straighten.self, Edges.self]
    #else
    static let pdfCommands: [any ParsableCommand.Type] = []
    #endif

    static let configuration = CommandConfiguration(
        commandName: "score-prep",
        abstract: "Prepare scanned choir music for distribution.",
        subcommands: pdfCommands + [StraightenImage.self, Analyze.self, Synth.self]
    )
}

// MARK: - Image file helpers

enum ImageFiles {
    static func load(_ path: String) throws -> Raster {
        let url = URL(fileURLWithPath: path)
        switch url.pathExtension.lowercased() {
        case "pbm", "pgm", "ppm", "pnm":
            return try PNM.read(url)
        default:
            #if canImport(ImageIO)
            return try ImageFileIO.load(url)
            #else
            throw ValidationError("only .pbm/.pgm/.ppm images are supported on this platform: \(path)")
            #endif
        }
    }

    static func save(_ raster: Raster, _ path: String) throws {
        let url = URL(fileURLWithPath: path)
        switch url.pathExtension.lowercased() {
        case "pgm", "ppm", "pnm":
            try PNM.write(raster, to: url)
        default:
            #if canImport(ImageIO)
            try ImageFileIO.save(raster, to: url)
            #else
            throw ValidationError("only .pgm/.ppm output is supported on this platform: \(path)")
            #endif
        }
    }
}

func printJSON<T: Encodable>(_ value: T) throws {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try enc.encode(value), as: UTF8.self))
}

// MARK: - straighten-image

struct StraightenImage: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "straighten-image",
        abstract: "Straighten the staff lines in one image file."
    )

    @Argument(help: "Input image (.ppm/.pgm/.pbm everywhere; also .png/.jpg/.tiff on macOS).")
    var input: String

    @Option(name: .shortAndLong, help: "Output image path.")
    var output: String

    @Flag(help: "Only rotate; skip the residual warp.")
    var rotateOnly = false

    @Option(help: "Also write an image showing the detected staff lines.")
    var debugOverlay: String?

    @Flag(help: "Print the page report as JSON.")
    var json = false

    @Flag(help: "Also re-analyze the output and report staff angle and bend before and after.")
    var measure = false

    struct MeasuredReport: Encodable {
        var file: String
        var width: Int
        var height: Int
        var channels: Int
        var report: PageReport
        var before: PageMeasurement
        var after: PageMeasurement?
        var seconds: Double
    }

    func run() throws {
        let image = try ImageFiles.load(input)
        var options = StraightenOptions()
        options.rotateOnly = rotateOnly
        let start = Date()
        let result = Straightener.straighten(image, options: options)
        let seconds = Date().timeIntervalSince(start)
        try ImageFiles.save(result.image, output)
        if let debugOverlay {
            try ImageFiles.save(DebugOverlay.render(image, analysis: result.analysis), debugOverlay)
        }
        if measure {
            let after = result.report.action == .unchanged ? nil : PageMeasurement(PageAnalyzer.analyze(result.image))
            let m = MeasuredReport(file: input, width: image.width, height: image.height, channels: image.channels,
                                   report: result.report, before: PageMeasurement(result.analysis),
                                   after: after, seconds: seconds)
            if json {
                try printJSON(m)
            } else {
                var line = "\(input): \(result.report.summary)"
                if let after {
                    line += String(format: "; after: max angle %.3f°, max bend %.2f px",
                                   after.maxStaffAngleDegrees, after.maxVerticalExcursionPixels)
                }
                print(line)
            }
        } else if json {
            try printJSON(result.report)
        } else {
            print("\(input): \(result.report.summary)")
        }
    }
}

// MARK: - analyze

struct Analyze: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Measure staff-line tilt and curvature without changing anything.",
        discussion: "Inputs can be images or (on macOS) PDFs; every page of a PDF is measured."
    )

    @Argument(help: "Input images or PDFs.")
    var inputs: [String]

    @Option(help: "Pages of PDF inputs to measure, e.g. 2-55 or 1,3,7-9 (default: all).")
    var pages: String?

    @Option(help: "Number of PDF pages to measure at once (default: number of cores).")
    var jobs: Int?

    @Flag(help: "Print results as JSON.")
    var json = false

    @Flag(help: "Also list every staff (image inputs only).")
    var staves = false

    struct Result: Encodable {
        var file: String
        var page: Int?
        var metrics: StaffMetrics?
        var staffCount: Int
        var maxStaffAngleDegrees: Double
        var maxVerticalExcursionPixels: Double
        var maxFitRMS: Double
        var skipped: String?

        init(file: String, page: Int?, metrics: StaffMetrics?, measurement m: PageMeasurement?, skipped: String?) {
            self.file = file
            self.page = page
            self.metrics = metrics
            staffCount = m?.staffCount ?? 0
            maxStaffAngleDegrees = m?.maxStaffAngleDegrees ?? 0
            maxVerticalExcursionPixels = m?.maxVerticalExcursionPixels ?? 0
            maxFitRMS = m?.maxFitRMS ?? 0
            self.skipped = skipped
        }

        var line: String {
            let name = page.map { "\(file) p\($0)" } ?? file
            if let skipped { return "\(name): skipped (\(skipped))" }
            return String(format: "%@: %d staves, max angle %.3f°, max excursion %.2f px, max rms %.2f px",
                          name, staffCount, maxStaffAngleDegrees, maxVerticalExcursionPixels, maxFitRMS)
        }
    }

    func run() async throws {
        var results: [Result] = []
        for path in inputs {
            if path.lowercased().hasSuffix(".pdf") {
                #if canImport(ImageIO)
                let url = URL(fileURLWithPath: path)
                let selection = try pages.map { try PageSelection.parse($0, pageCount: ScanPDF(url: url).pageCount) }
                let measured = try await PDFAnalyzer.measure(
                    url, pages: selection, jobs: jobs ?? ProcessInfo.processInfo.activeProcessorCount)
                for m in measured {
                    let r = Result(file: path, page: m.page, metrics: m.metrics, measurement: m.measurement,
                                   skipped: m.skipped)
                    results.append(r)
                    if !json { print(r.line) }
                }
                continue
                #else
                throw ValidationError("PDF input is only supported on macOS: \(path)")
                #endif
            }
            let a = PageAnalyzer.analyze(try ImageFiles.load(path))
            let r = Result(file: path, page: nil, metrics: a.metrics, measurement: PageMeasurement(a), skipped: nil)
            results.append(r)
            if !json {
                print(r.line)
                if staves {
                    for (i, f) in a.fits.enumerated() {
                        print(String(format: "  staff %2d: y %6.1f, x %4.0f–%4.0f, lines %d, angle %.3f°, excursion %.2f px, rms %.2f px",
                                     i + 1, f.offsets[0], f.xMin, f.xMax, f.offsets.count,
                                     f.maxAngleDegrees, f.verticalExcursion, f.rms))
                    }
                }
            }
        }
        if json { try printJSON(results) }
    }
}

// MARK: - synth

struct Synth: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Generate a synthetic distorted music page (for testing)."
    )

    @Option(name: .shortAndLong, help: "Output image path.")
    var output: String

    @Option(help: "Rotation in degrees.")
    var rotation = 0.0

    @Option(help: "Splay (top-to-bottom angle difference) in degrees.")
    var splay = 0.0

    @Option(help: "Bow at the page edges in pixels.")
    var bow = 0.0

    func run() throws {
        let page = SyntheticPage()
        let image = page.render(.init(rotationDegrees: rotation, splayDegrees: splay, bowPixels: bow))
        try ImageFiles.save(image, output)
    }
}
