import AppKit
import Foundation
import Observation
import ScorePrepCore
import ScorePrepPlatform
import UniformTypeIdentifiers

/// Exports the packet as one straightened PDF, in the background.
@Observable
final class ExportModel {
    enum State {
        case idle
        case running(done: Int, total: Int)
        case finished(URL, PDFStraightenResult)
        case failed(String)
    }

    var state: State = .idle
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    /// Asks where to save, then exports. `sources` must already be resolved. `numbering` holds the
    /// approved page-number changes, by page.
    func export(project: ProjectFile, sourceURLs: [UUID: URL], numbering: [UUID: PageNumberDrawing] = [:],
                suggestedName: String) {
        let missing = project.sources.filter { sourceURLs[$0.id] == nil }
        guard missing.isEmpty else {
            state = .failed("Can't find \(missing.map(\.name).joined(separator: ", ")). Locate the scans first.")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let output = panel.url else { return }

        let sources = project.sources.compactMap { sourceURLs[$0.id] }
        let index = Dictionary(uniqueKeysWithValues: project.sources.enumerated().map { ($1.id, $0) })
        let pages = project.pages.compactMap { entry in
            index[entry.sourceID].map {
                PacketPage(source: $0, page: entry.page, mode: entry.mode, numbering: numbering[entry.id],
                           removeEdges: entry.removeEdges, erasures: entry.erasures, erasedOn: entry.erasedOn)
            }
        }
        var settings = PDFStraightenSettings()
        settings.jpegQuality = Double(project.jpegQuality) / 100

        state = .running(done: 0, total: pages.count)
        task = Task {
            do {
                let result = try await Self.run(sources: sources, pages: pages, output: output, settings: settings) {
                    done, total in
                    Task { @MainActor in
                        if case .running = self.state { self.state = .running(done: done, total: total) }
                    }
                }
                state = .finished(output, result)
            } catch is CancellationError {
                state = .idle
            } catch {
                state = .failed("\(error)")
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        state = .idle
    }

    func dismiss() {
        state = .idle
    }

    @concurrent
    private nonisolated static func run(
        sources: [URL], pages: [PacketPage], output: URL, settings: PDFStraightenSettings,
        progress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> PDFStraightenResult {
        try await PDFStraightener.runPacket(sources: sources, pages: pages, output: output, settings: settings) {
            _, done, total in progress(done, total)
        }
    }
}
