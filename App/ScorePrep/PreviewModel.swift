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
    /// The page-number change drawn into the "after" image; not a number placed by hand, which is
    /// shown over it.
    var drawnNumbering: PageNumberDrawing?
    /// The changes marked on the "after" side (a page number, edge marks), if any.
    var numberMarks: PageNumberMarks?
    /// How many copy edges and shadows are whited out (Feature E); nil if not looked for.
    var edgeMarks: Int?
    /// What the page was straightened with, for placing a number on it by hand (`ManualNumber`).
    var corrections: [Correction] = []
    /// The strokes erased by hand that are part of the "after" image (Feature J); later ones are
    /// drawn over it until the next preview is ready.
    var erasures: [EraserStroke] = []
    /// Identifies the page's image (`PageImage.fingerprint`).
    var fingerprint = ""
    /// The page's paper color (gray or RGB), for drawing those.
    var paper: [UInt8] = [255]
    /// Finds the mark to erase at a point on the original page, as it is without the erasures.
    var marks: MarkPicker?
}

/// Loads previews for the selected page in the background and keeps a few recent ones.
@Observable
final class PreviewModel {
    nonisolated struct Key: Hashable, Sendable {
        var url: URL
        var page: Int
        var mode: StraightenMode
        var jpegQuality: Int
        /// The page-number change to show, if any. For a number placed by hand, only what is removed
        /// is shown, and its place is left out (`ContentView.previewNumbering`).
        var numbering: PageNumberDrawing?
        /// Whether copy edges and shadows are whited out (Feature E), and whether they're marked
        /// on the page (while reviewing page numbers) or only removed.
        var removeEdges = false
        var markEdges = false
        /// Show an "after" side even if nothing changes on the page: a number placed by hand is
        /// shown over it (and isn't part of the preview, so moving it doesn't make a new one), and
        /// the eraser works on it.
        var needsAfter = false
        /// What was erased by hand (Feature J), and whether it's marked on the page (in review).
        var erasures: [EraserStroke] = []
        var markErasures = false
        /// The page image the erasures were made on; on another they're left out, as in the export.
        var erasedOn: String?

        /// Whether `other` is the same page with the same changes but for the eraser's and the
        /// page number's: what is worked on by hand on the page itself.
        func differsOnlyInHandWork(from other: Key) -> Bool {
            var a = self, b = other
            a.numbering = nil; b.numbering = nil
            a.erasures = []; b.erasures = []
            a.markErasures = false; b.markErasures = false
            a.needsAfter = false; b.needsAfter = false
            a.erasedOn = nil; b.erasedOn = nil
            return a == b
        }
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
        let previous = self.key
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
        // Don't keep showing the previous page while this one loads. The same page stays after an
        // eraser stroke or when its number is moved, so the view keeps its place and work can go on.
        if previous.map({ key.differsOnlyInHandWork(from: $0) }) != true { preview = nil }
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
        preview.fingerprint = image.fingerprint
        preview.drawnNumbering = key.numbering.flatMap { $0.manual ? nil : $0 }
        let erasures = key.erasedOn == nil || key.erasedOn == preview.fingerprint ? key.erasures : []
        preview.erasures = erasures
        preview.paper = EdgeArtifacts.paperColor(of: raster)
        // As the export does it (PDFStraightener.processPage): edge marks found on the original,
        // the corrections, then the changes made with them.
        let original = PageAnalyzer.analyze(raster)
        let artifacts = key.removeEdges
            ? EdgeArtifacts.find(raster, analysis: original, dpi: image.dpi > 0 ? image.dpi : nil) : []
        if key.removeEdges { preview.edgeMarks = artifacts.count }
        guard key.mode != .off || key.numbering != nil || !artifacts.isEmpty || !erasures.isEmpty
                || key.needsAfter else {
            preview.beforeFits = original.fits
            return preview
        }
        try Task.checkCancellation()
        var corrections: [Correction] = []
        let analysis: PageAnalysis
        if key.mode == .off {
            analysis = original
        } else {
            var options = StraightenOptions()
            options.rotateOnly = key.mode == .rotateOnly
            let planned = PageNumberRenderer.corrections(for: raster, options: options, numbering: key.numbering,
                                                         artifacts: artifacts, analysis: original)
            corrections = planned.corrections
            analysis = planned.analysis
            preview.report = planned.report
        }
        preview.corrections = corrections
        preview.beforeFits = analysis.fits
        preview.hasStaves = !analysis.staves.isEmpty
        var cleaned = raster
        EdgeArtifacts.whiteOut(artifacts, in: &cleaned)
        if let numbering = key.numbering { PageNumberRenderer.whiteOut(numbering, in: &cleaned) }
        preview.marks = MarkPicker(cleaned, fits: original.fits)
        let plain = corrections.isEmpty ? raster : Straightener.apply(corrections, to: raster)
        var output = plain
        if key.numbering != nil || !artifacts.isEmpty || !erasures.isEmpty {
            try Task.checkCancellation()
            let stages = PageNumberRenderer.renderStages(raster, corrections: corrections, numbering: key.numbering,
                                                         artifacts: artifacts, erasures: erasures,
                                                         drawsNumber: key.numbering?.manual != true)
            output = stages.page
            let marked = key.markEdges ? artifacts : []
            let erased = key.markErasures ? erasures : []
            if key.numbering != nil || !marked.isEmpty || !erased.isEmpty {
                preview.numberMarks = PageNumberMarks(drawing: key.numbering, artifacts: marked, erasures: erased,
                                                      corrections: corrections, original: raster, plain: plain, cleaned: stages.cleaned,
                                                      numbered: output)
            }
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
