import CoreGraphics
import Foundation
import Observation
import ScorePrepCore
import ScorePrepPlatform

/// The before/after images of one page, with the staff lines detected on each.
nonisolated struct PagePreview: Sendable {
    var before: CGImage
    /// The page as it will be exported (re-encoded); nil if straightening is off.
    var after: CGImage?
    var pixelSize: CGSize
    var beforeFits: [StaffFit]
    var afterFits: [StaffFit]
    /// Staff angle and bend measured on the straightened page.
    var afterMeasurement: PageMeasurement?
    var report: PageReport?
    /// Bytes of the page image in the scan, and as it will be exported (nil if not re-encoded).
    var beforeBytes: Int
    var afterBytes: Int?
    var isJPEG: Bool
    /// The page's straightening mode when the preview was made.
    var mode: StraightenMode
    /// Whether staves were found on the original, i.e. the page has music.
    var hasStaves = false
    /// The page-number change shown on the "after" side, if any.
    var numberMarks: PageNumberMarks?
}

/// Loads previews for the selected page in the background and keeps a few recent ones.
@Observable
final class PreviewModel {
    nonisolated struct Key: Hashable, Sendable {
        var url: URL
        var page: Int
        var mode: StraightenMode
        var jpegQuality: Int
        /// The page-number change to show, if any.
        var numbering: PageNumberDrawing?
    }

    private(set) var preview: PagePreview?
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var key: Key?

    private var cache: [Key: PagePreview] = [:]
    private var recent: [Key] = []
    private var task: Task<Void, Never>?
    private let cacheSize = 6

    /// Shows the preview for `key`, or nothing if nil.
    func show(_ key: Key?) {
        guard key != self.key else { return }
        self.key = key
        task?.cancel()
        error = nil
        guard let key else {
            preview = nil
            isLoading = false
            return
        }
        if let cached = cache[key] {
            preview = cached
            isLoading = false
            touch(key)
            return
        }
        // Don't keep showing the previous page while this one loads.
        preview = nil
        isLoading = true
        task = Task {
            do {
                let result = try await Self.make(key)
                guard !Task.isCancelled, self.key == key else { return }
                cache[key] = result
                touch(key)
                preview = result
            } catch {
                guard !Task.isCancelled, self.key == key else { return }
                preview = nil
                self.error = "\(error)"
            }
            isLoading = false
        }
    }

    private func touch(_ key: Key) {
        recent.removeAll { $0 == key }
        recent.append(key)
        while recent.count > cacheSize {
            cache[recent.removeFirst()] = nil
        }
    }

    enum PreviewError: Error, CustomStringConvertible {
        case unsupported(String)
        case cannotDisplay
        var description: String {
            switch self {
            case .unsupported(let reason): return "This page can't be previewed: \(reason)."
            case .cannotDisplay: return "The page image can't be displayed."
            }
        }
    }

    @concurrent
    private nonisolated static func make(_ key: Key) async throws -> PagePreview {
        let pdf = try ScanPDF(url: key.url)
        guard case .image(let image) = pdf.content(ofPage: key.page) else {
            if case .unsupported(let reason) = pdf.content(ofPage: key.page) { throw PreviewError.unsupported(reason) }
            throw PreviewError.cannotDisplay
        }
        guard let before = PageImageCodec.cgImage(image) else { throw PreviewError.cannotDisplay }
        let raster = try PageImageCodec.decode(image)
        var preview = PagePreview(before: before, after: nil,
                                  pixelSize: CGSize(width: image.width, height: image.height),
                                  beforeFits: [], afterFits: [], afterMeasurement: nil, report: nil,
                                  beforeBytes: image.data.count, afterBytes: nil, isJPEG: image.encoding == .jpeg,
                                  mode: key.mode)
        guard key.mode != .off || key.numbering != nil else {
            preview.beforeFits = PageAnalyzer.analyze(raster).fits
            return preview
        }
        // As the export does it (PDFStraightener.processPage): the corrections, then the
        // page-number change made with them.
        var corrections: [Correction] = []
        let analysis: PageAnalysis
        if key.mode == .off {
            analysis = PageAnalyzer.analyze(raster)
        } else {
            var options = StraightenOptions()
            options.rotateOnly = key.mode == .rotateOnly
            let planned = PageNumberRenderer.corrections(for: raster, options: options, numbering: key.numbering)
            corrections = planned.corrections
            analysis = planned.analysis
            preview.report = planned.report
        }
        preview.beforeFits = analysis.fits
        preview.hasStaves = !analysis.staves.isEmpty
        let plain = corrections.isEmpty ? raster : Straightener.apply(corrections, to: raster)
        var output = plain
        if let numbering = key.numbering {
            try Task.checkCancellation()
            let stages = PageNumberRenderer.renderStages(raster, corrections: corrections, numbering: numbering)
            output = stages.page
            preview.numberMarks = PageNumberMarks(drawing: numbering, corrections: corrections, original: raster,
                                                  plain: plain, cleaned: stages.cleaned, numbered: output)
        }
        if output == raster {
            preview.after = before
            preview.afterFits = analysis.fits
            return preview
        }
        try Task.checkCancellation()
        let encoded = try PageImageCodec.encode(output, like: image, jpegQuality: Double(key.jpegQuality) / 100)
        preview.after = encoded.cgImage()
        preview.afterBytes = encoded.byteCount
        let after = PageAnalyzer.analyze(output)
        preview.afterFits = after.fits
        preview.afterMeasurement = PageMeasurement(after)
        return preview
    }
}
