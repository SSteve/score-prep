import AppKit
import Foundation
import Observation
import ScorePrepCore
import ScorePrepPlatform

/// Exports the packet as two straightened PDFs, for printing and for tablets (Feature C), in the
/// background.
@Observable
final class ExportModel {
    enum State {
        case idle
        case running(done: Int, total: Int)
        case finished([URL], PDFStraightenResult)
        case failed(String)
    }

    var state: State = .idle
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    /// Asks where to save, then exports. `sources` must already be resolved. `numbering` holds the
    /// approved page-number changes, by page; `printLayout` and `coverTitles`, the printing version's
    /// pages.
    func export(project: ProjectFile, sourceURLs: [UUID: URL], numbering: [UUID: PageNumberDrawing] = [:],
                printLayout: PrintLayout, coverTitles: [Int: String], suggestedName: String) {
        let missing = project.sources.filter { sourceURLs[$0.id] == nil }
        guard missing.isEmpty else {
            state = .failed("Can't find \(missing.map(\.name).joined(separator: ", ")). Locate the scans first.")
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        panel.message = "Two PDFs are saved, with “for printing” and “for tablets” added to this name."
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        let (printing, tablets) = Self.outputs(for: chosen)
        guard confirmReplacing([printing, tablets]) else { return }

        let sources = project.sources.compactMap { sourceURLs[$0.id] }
        let index = Dictionary(uniqueKeysWithValues: project.sources.enumerated().map { ($1.id, $0) })
        let pages = project.pages.compactMap { entry in
            index[entry.sourceID].map {
                PacketPage(source: $0, page: entry.page, mode: entry.mode, numbering: numbering[entry.id],
                           removeEdges: entry.removeEdges, erasures: entry.erasures, erasedOn: entry.erasedOn)
            }
        }
        // The layout refers to pages by their place in the packet.
        guard pages.count == project.pages.count else {
            state = .failed("Some pages belong to a scan that isn't in the project.")
            return
        }
        let outputs = [PacketOutput(url: printing, layout: printLayout.pages, titles: coverTitles), PacketOutput(url: tablets)]
        var settings = PDFStraightenSettings()
        settings.jpegQuality = Double(project.jpegQuality) / 100

        state = .running(done: 0, total: pages.count)
        task = Task {
            do {
                let result = try await Self.run(sources: sources, pages: pages, outputs: outputs, settings: settings) {
                    done, total in
                    Task { @MainActor in
                        if case .running = self.state { self.state = .running(done: done, total: total) }
                    }
                }
                state = .finished(outputs.map(\.url), result)
            } catch is CancellationError {
                state = .idle
            } catch {
                state = .failed("\(error)")
            }
        }
    }

    /// The files to write for the name chosen in the Save panel, which may be that of an earlier export.
    nonisolated static func outputs(for chosen: URL) -> (printing: URL, tablets: URL) {
        var name = chosen.lastPathComponent
        for suffix in [".pdf", " for printing", " for tablets"] where name.lowercased().hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        let folder = chosen.deletingLastPathComponent()
        return (folder.appendingPathComponent("\(name) for printing.pdf"), folder.appendingPathComponent("\(name) for tablets.pdf"))
    }

    /// Asks before replacing files; the Save panel only knows the name typed, not the two written.
    private func confirmReplacing(_ urls: [URL]) -> Bool {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = existing.count == 1 ? "Replace the existing file?" : "Replace the existing files?"
        alert.informativeText = existing.map { "“\($0.lastPathComponent)”" }.joined(separator: " and ")
            + " already exist\(existing.count == 1 ? "s" : "") in “\(urls[0].deletingLastPathComponent().lastPathComponent)”."
        alert.addButton(withTitle: "Replace").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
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
        sources: [URL], pages: [PacketPage], outputs: [PacketOutput], settings: PDFStraightenSettings,
        progress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> PDFStraightenResult {
        try await PDFStraightener.runPacket(sources: sources, pages: pages, outputs: outputs, settings: settings) {
            _, done, total in progress(done, total)
        }
    }
}
