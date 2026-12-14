import ArgumentParser
import Foundation
import ScorePrepCore
#if canImport(ImageIO)
import ScorePrepPlatform
#endif

@main
struct ScorePrep: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "score-prep",
        abstract: "Prepare scanned choir music for distribution.",
        subcommands: [StraightenImage.self, Analyze.self, Synth.self]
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

    @Flag(help: "Also re-analyse the output and report staff angle and bend before and after.")
    var measure = false

    struct Measurement: Encodable {
        var staffCount: Int
        var maxStaffAngleDegrees: Double
        var maxVerticalExcursionPixels: Double
        var maxFitRMS: Double
        init(_ a: PageAnalysis) {
            staffCount = a.fits.count
            maxStaffAngleDegrees = a.maxStaffAngleDegrees
            maxVerticalExcursionPixels = a.maxVerticalExcursion
            maxFitRMS = a.fits.map(\.rms).max() ?? 0
        }
    }

    struct MeasuredReport: Encodable {
        var file: String
        var width: Int
        var height: Int
        var channels: Int
        var report: PageReport
        var before: Measurement
        var after: Measurement?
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
            let after = result.report.action == .unchanged ? nil : Measurement(PageAnalyzer.analyze(result.image))
            let m = MeasuredReport(file: input, width: image.width, height: image.height, channels: image.channels,
                                   report: result.report, before: Measurement(result.analysis),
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

struct Analyze: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Measure staff-line tilt and curvature without changing anything."
    )

    @Argument(help: "Input images.")
    var inputs: [String]

    @Flag(help: "Print results as JSON.")
    var json = false

    @Flag(help: "Also list every staff.")
    var staves = false

    struct Result: Encodable {
        var file: String
        var metrics: StaffMetrics?
        var staffCount: Int
        var maxStaffAngleDegrees: Double
        var maxVerticalExcursionPixels: Double
        var maxFitRMS: Double
    }

    func run() throws {
        var results: [Result] = []
        for path in inputs {
            let a = PageAnalyzer.analyze(try ImageFiles.load(path))
            let r = Result(file: path, metrics: a.metrics, staffCount: a.fits.count,
                           maxStaffAngleDegrees: a.maxStaffAngleDegrees,
                           maxVerticalExcursionPixels: a.maxVerticalExcursion,
                           maxFitRMS: a.fits.map(\.rms).max() ?? 0)
            results.append(r)
            if !json {
                print(String(format: "%@: %d staves, max angle %.3f°, max excursion %.2f px, max rms %.2f px",
                             path, r.staffCount, r.maxStaffAngleDegrees, r.maxVerticalExcursionPixels, r.maxFitRMS))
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
