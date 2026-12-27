import CoreGraphics
import Foundation
import Observation
import ScorePrepCore
import ScorePrepPlatform

/// What the app knows about one packet page after analyzing it. Not saved; recomputed when a
/// project opens.
nonisolated struct PageState: Sendable {
    enum Status: Sendable, Equatable {
        case waiting
        case missingSource
        case done(PDFPageStatus)
    }

    var status: Status = .waiting
    var reason: String?
    var image: PageImageInfo?
    /// Identifies the page's image (`PageImage.fingerprint`).
    var fingerprint: String?
    var report: PageReport?
    /// Staff angle and bend before straightening.
    var before: PageMeasurement?
    var thumbnail: CGImage?
    /// The page numbers read in the page's margins (Feature B); nil until read, or if the page
    /// couldn't be read.
    var numbers: PDFPageNumberScan?
    /// Why reading the page numbers failed (a Vision error), if it did.
    var numbersError: String?
    /// How many edge marks (Feature E) were found on the page, whether or not its switch is on.
    var edgeMarks = 0

    /// Reads the page numbers of `raster`, keeping the error if reading fails.
    /// `artifacts` are the page's edge marks, found with `analysis` at `dpi`.
    mutating func readNumbers(_ page: Int, _ raster: Raster, analysis: PageAnalysis, dpi: Double?,
                              artifacts: [EdgeArtifact]) async {
        do {
            numbers = try await PDFPageNumbers.scanPage(page, raster, analysis: analysis, dpi: dpi, artifacts: artifacts)
        } catch {
            numbers = nil
            numbersError = error.localizedDescription
        }
    }
}

/// Per-window runtime state for a project: where its scans are, and the analysis of each page.
/// Pages are analyzed in the background whenever they are added or their settings change.
@Observable
final class PacketSession {
    private(set) var pageStates: [UUID: PageState] = [:]
    /// Resolved locations of the project's scans.
    private(set) var sourceURLs: [UUID: URL] = [:]
    /// Sources whose file can't be found.
    private(set) var missingSources: [SourceFile] = []
    /// Pages analyzed so far in the current run, and the run's size; nil when idle.
    private(set) var progress: (done: Int, total: Int)?
    /// Goes up each time a page's analysis arrives, so views can recompute what depends on it.
    private(set) var revision = 0

    /// What each page was last analyzed with, so unchanged pages aren't redone.
    private var analyzedKeys: [UUID: Key] = [:]
    private var task: Task<Void, Never>?

    private nonisolated struct Key: Hashable, Sendable {
        var path: String
        var page: Int
        var mode: StraightenMode
    }

    private nonisolated struct Job: Sendable {
        var id: UUID
        var url: URL
        var key: Key
    }

    /// Brings the session up to date with the project: resolves scans and (re)analyses pages that
    /// are new or whose source or mode changed. Safe to call on every project change.
    func sync(with project: ProjectFile) {
        var urls: [UUID: URL] = [:]
        var missing: [SourceFile] = []
        for source in project.sources {
            if let url = sourceURLs[source.id], FileManager.default.fileExists(atPath: url.path) {
                urls[source.id] = url
            } else if let url = source.resolve() {
                urls[source.id] = url
            } else {
                missing.append(source)
            }
        }
        sourceURLs = urls
        missingSources = missing

        var jobs: [Job] = []
        var states: [UUID: PageState] = [:]
        for entry in project.pages {
            guard let url = urls[entry.sourceID] else {
                states[entry.id] = PageState(status: .missingSource)
                analyzedKeys[entry.id] = nil
                continue
            }
            let key = Key(path: url.path, page: entry.page, mode: entry.mode)
            var state = pageStates[entry.id] ?? PageState()
            if analyzedKeys[entry.id] != key {
                state.status = .waiting
                jobs.append(Job(id: entry.id, url: url, key: key))
            }
            states[entry.id] = state
        }
        pageStates = states
        let live = Set(project.pages.map(\.id))
        analyzedKeys = analyzedKeys.filter { live.contains($0.key) }

        // Restart processing with everything still waiting (including pages a canceled run
        // didn't reach).
        let waiting = project.pages.compactMap { entry -> Job? in
            guard states[entry.id]?.status == .waiting, let url = urls[entry.sourceID] else { return nil }
            return Job(id: entry.id, url: url, key: Key(path: url.path, page: entry.page, mode: entry.mode))
        }
        guard !jobs.isEmpty || (task == nil && !waiting.isEmpty) else { return }
        task?.cancel()
        task = Task { await run(waiting) }
    }

    /// Stops the current run. Pages not yet analyzed stay "waiting" until the next sync.
    func cancel() {
        task?.cancel()
        task = nil
        progress = nil
    }

    private func run(_ jobs: [Job]) async {
        progress = (0, jobs.count)
        let width = max(1, ProcessInfo.processInfo.activeProcessorCount)
        await withTaskGroup(of: (Job, PageState).self) { group in
            var next = 0
            func addNext() {
                guard next < jobs.count, !Task.isCancelled else { return }
                let job = jobs[next]
                next += 1
                group.addTask { (job, await Self.analyze(job)) }
            }
            for _ in 0..<width { addNext() }
            for await (job, state) in group {
                guard !Task.isCancelled else { break }
                // Ignore results for pages removed or changed since the job started.
                if pageStates[job.id] != nil {
                    pageStates[job.id] = state
                    analyzedKeys[job.id] = job.key
                    revision += 1
                }
                progress?.done += 1
                addNext()
            }
        }
        if !Task.isCancelled {
            progress = nil
            task = nil
        }
    }

    /// Reads and straightens one page (without encoding it) to find its status and report.
    @concurrent
    private nonisolated static func analyze(_ job: Job) async -> PageState {
        var state = PageState()
        do {
            let pdf = try ScanPDF(url: job.url)
            switch pdf.content(ofPage: job.key.page) {
            case .unsupported(let reason):
                state.status = .done(.unsupported)
                state.reason = reason
            case .image(let image):
                state.image = PageImageInfo(image)
                state.fingerprint = image.fingerprint
                state.thumbnail = PageImageCodec.thumbnail(image, maxPixelSize: 240)
                let raster = try PageImageCodec.decode(image)
                let dpi = image.dpi > 0 ? image.dpi : nil
                if job.key.mode == .off {
                    state.status = .done(.skipped)
                    let analysis = PageAnalyzer.analyze(raster)
                    let artifacts = EdgeArtifacts.find(raster, analysis: analysis, dpi: dpi)
                    state.edgeMarks = artifacts.count
                    await state.readNumbers(job.key.page, raster, analysis: analysis, dpi: dpi, artifacts: artifacts)
                    return state
                }
                var options = StraightenOptions()
                options.rotateOnly = job.key.mode == .rotateOnly
                let result = Straightener.straighten(raster, options: options)
                // Numbers and edge marks are found on the original page, using the straightener's
                // analysis of it.
                let artifacts = EdgeArtifacts.find(raster, analysis: result.analysis, dpi: dpi)
                state.edgeMarks = artifacts.count
                await state.readNumbers(job.key.page, raster, analysis: result.analysis, dpi: dpi, artifacts: artifacts)
                state.report = result.report
                state.before = PageMeasurement(result.analysis)
                state.reason = result.report.reason
                switch result.report.action {
                case .straightened: state.status = .done(.straightened)
                case .rotatedOnly: state.status = .done(.rotatedOnly)
                case .unchanged: state.status = .done(.unchanged)
                }
            }
        } catch {
            state.status = .done(.failed)
            state.reason = "\(error)"
        }
        return state
    }
}
