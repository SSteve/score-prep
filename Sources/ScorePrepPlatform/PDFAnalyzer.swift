#if canImport(ImageIO) && canImport(CoreGraphics)
import Foundation
import ScorePrepCore

/// The staff measurement of one PDF page (or why it couldn't be measured).
public struct PDFPageMeasurement: Sendable, Codable {
    public var page: Int
    public var image: PageImageInfo?
    public var metrics: StaffMetrics?
    public var measurement: PageMeasurement?
    /// Set if the page wasn't measured (not a single supported image, or decoding failed).
    public var skipped: String?
}

/// Measures staff tilt and bend on the pages of a PDF, without changing anything.
public enum PDFAnalyzer {
    public static func measure(
        _ url: URL, pages selection: Set<Int>? = nil,
        jobs: Int = ProcessInfo.processInfo.activeProcessorCount
    ) async throws -> [PDFPageMeasurement] {
        let pdf = try ScanPDF(url: url)
        var results: [PDFPageMeasurement] = []
        var work: [(Int, PageImage)] = []
        for number in 1..<pdf.pageCount + 1 where selection?.contains(number) ?? true {
            switch pdf.content(ofPage: number) {
            case .unsupported(let reason):
                results.append(PDFPageMeasurement(page: number, skipped: reason))
            case .image(let image):
                work.append((number, image))
            }
        }
        await withTaskGroup(of: PDFPageMeasurement.self) { group in
            var next = 0
            func addNext() {
                guard next < work.count else { return }
                let (number, image) = work[next]
                next += 1
                group.addTask {
                    var m = PDFPageMeasurement(page: number, image: PageImageInfo(image))
                    do {
                        let analysis = PageAnalyzer.analyze(try PageImageCodec.decode(image))
                        m.metrics = analysis.metrics
                        m.measurement = PageMeasurement(analysis)
                    } catch {
                        m.skipped = "\(error)"
                    }
                    return m
                }
            }
            for _ in 0..<max(1, jobs) { addNext() }
            for await m in group {
                results.append(m)
                addNext()
            }
        }
        return results.sorted { $0.page < $1.page }
    }
}
#endif
