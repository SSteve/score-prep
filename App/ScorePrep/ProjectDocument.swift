import Foundation
import Observation
import ScorePrepCore
import ScorePrepPlatform
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A Score Prep project: a package containing `project.json`.
    static let scorePrepProject = UTType(exportedAs: "com.harmonyridgesoftware.score-prep.project")
}

/// The saved contents of a project (`project.json` inside the `.scoreprep` package).
///
/// A project is a *packet*: pages taken from one or more scanned PDFs, in packet order, with
/// per-page decisions. Scans are referenced, never copied or modified. Processing results are
/// not saved; they are recomputed when the project opens.
nonisolated struct ProjectFile: Codable, Sendable, Equatable {
    var formatVersion = 1
    var sources: [SourceFile] = []
    var pages: [PacketPageEntry] = []
    /// JPEG quality for re-encoded color pages, 1–100 on ImageIO's scale.
    var jpegQuality = 50
    /// The page-number changes Steve approved (Feature B), if any. Nothing is changed on a page
    /// unless it matches the current proposal.
    var approvedPageNumbers: ApprovedPageNumbers?

    func source(_ id: UUID) -> SourceFile? { sources.first { $0.id == id } }
}

/// A scanned PDF used by the packet.
nonisolated struct SourceFile: Codable, Sendable, Equatable, Identifiable {
    var id = UUID()
    /// File name when added, for display.
    var name: String
    /// A bookmark to the file, so it is found again if moved.
    var bookmark: Data?
    /// The path when last resolved; used if the bookmark fails.
    var lastKnownPath: String
    var pageCount: Int

    init(url: URL, pageCount: Int) {
        name = url.lastPathComponent
        bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        lastKnownPath = url.path
        self.pageCount = pageCount
    }

    /// Finds the file: via the bookmark, then the last known path. Nil if it's gone.
    func resolve() -> URL? {
        if let bookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI],
                                  relativeTo: nil, bookmarkDataIsStale: &stale),
               FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return FileManager.default.fileExists(atPath: lastKnownPath) ? URL(fileURLWithPath: lastKnownPath) : nil
    }
}

/// One page of the packet: page `page` (1-based) of the source `sourceID`.
nonisolated struct PacketPageEntry: Codable, Sendable, Hashable, Identifiable {
    var id = UUID()
    var sourceID: UUID
    var page: Int
    var mode: StraightenMode = .automatic
    /// A correction to the page's number or song start; nil to use what was found.
    var numbering: PageNumberEdit?
    /// Whether copy edges and scanner shadows along the page's edges are whited out (Feature E).
    /// On by default, also for pages of projects saved before there was a choice.
    var removeEdges = true
    /// What was erased by hand (Feature J), in the scan page's own pixels.
    var erasures: [EraserStroke] = []
    /// The page image they were made on (`PageImage.fingerprint`); nil if there are none, or if they
    /// were made before this was saved. On another image (a new scan of the page) they aren't applied.
    var erasedOn: String?
    /// The title of the song this page is in, for its cover page (Feature C). Kept on the song's
    /// first page when it is typed; a song's title is that of its first page that has one.
    var songTitle: String?

    /// Whether the erasures are held back because the page's image, `fingerprint`, isn't the one
    /// they were made on.
    func holdsBackErasures(on fingerprint: String?) -> Bool {
        guard !erasures.isEmpty, let erasedOn, let fingerprint else { return false }
        return erasedOn != fingerprint
    }
}

nonisolated extension PacketPageEntry {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        sourceID = try c.decode(UUID.self, forKey: .sourceID)
        page = try c.decode(Int.self, forKey: .page)
        mode = try c.decodeIfPresent(StraightenMode.self, forKey: .mode) ?? .automatic
        numbering = try c.decodeIfPresent(PageNumberEdit.self, forKey: .numbering)
        removeEdges = try c.decodeIfPresent(Bool.self, forKey: .removeEdges) ?? true
        erasures = try c.decodeIfPresent([EraserStroke].self, forKey: .erasures) ?? []
        erasedOn = try c.decodeIfPresent(String.self, forKey: .erasedOn)
        songTitle = try c.decodeIfPresent(String.self, forKey: .songTitle)
    }
}

/// A snapshot of the proposed page-number changes taken when they were approved.
nonisolated struct ApprovedPageNumbers: Codable, Sendable, Equatable {
    var date: Date
    var pages: [ApprovedPageNumber]
}

/// One page of an approval: the number it gets and what is done to it.
nonisolated struct ApprovedPageNumber: Codable, Sendable, Equatable, Hashable {
    var pageID: UUID
    var number: Int?
    var change: PageNumberChange
    /// The printed number the change was worked out from, e.g. "25A"; nil if none was found.
    var printed: String?
    /// Exactly what is drawn and whited out (absent in approvals made before drawing existed,
    /// which then need approving again).
    var drawing: PageNumberDrawing?
}

/// The project document. Every change goes through `change(_:undoManager:_:)`, which registers
/// an undo action; SwiftUI relies on the undo stack to know the document needs saving.
@Observable
final class ProjectDocument: Document {
    static let readableContentTypes: [UTType] = [.scorePrepProject]

    var project: ProjectFile
    /// Where the document is saved; its file URL is nil until it has been.
    @ObservationIgnored let configuration: URLDocumentConfiguration?

    init(configuration: URLDocumentConfiguration? = nil) {
        project = ProjectFile()
        self.configuration = configuration
    }

    /// A new project that hasn't been saved or changed.
    var isPristine: Bool {
        configuration?.fileURL == nil && project == ProjectFile()
    }

    /// Applies `body` to the project as one undoable action named `actionName`.
    func change(_ actionName: String, undoManager: UndoManager?, _ body: (inout ProjectFile) -> Void) {
        let old = project
        body(&project)
        guard project != old else { return }
        guard let undoManager else { return }
        // Outside a mouse or key event (adding scans from the Open panel's or a drop's callback),
        // registering would open an automatic undo group that stays open until the next event;
        // until then AppKit doesn't count the change, so quitting didn't ask to save a new project
        // with only scans added. There, use a group of our own and close it at once.
        let ownGroup = undoManager.groupingLevel == 0 && undoManager.groupsByEvent
        if ownGroup {
            undoManager.groupsByEvent = false
            undoManager.beginUndoGrouping()
        }
        undoManager.registerUndo(withTarget: self) { document in
            document.change(actionName, undoManager: undoManager) { $0 = old }
        }
        undoManager.setActionName(actionName)
        if ownGroup {
            undoManager.endUndoGrouping()
            undoManager.groupsByEvent = true
        }
    }

    /// Like `change`, but in a project that has never been saved and has nothing to undo, applies
    /// `body` without an undo action, so it isn't an unsaved change: opening scans just to look at
    /// them shouldn't make Quit ask to save (Steve, 2026-12-17). The first real edit after it
    /// (reordering, page numbers, …) is undoable as usual, and saving then saves the scans too.
    ///
    /// Only with nothing to undo, because each undo action restores a whole earlier project and
    /// would drop what was added without one. The redo stack is cleared for the same reason.
    func changeUnlessOnlyLooking(_ actionName: String, undoManager: UndoManager?,
                                 _ body: (inout ProjectFile) -> Void) {
        guard configuration?.fileURL == nil, undoManager?.canUndo != true else {
            change(actionName, undoManager: undoManager, body)
            return
        }
        undoManager?.removeAllActions()
        body(&project)
    }

    // MARK: Reading and writing

    nonisolated func reader(configuration: sending ReadConfiguration) -> sending FileWrapperDocumentReader<ProjectFile> {
        FileWrapperDocumentReader(configuration) { directory in
            guard let data = directory.fileWrappers?["project.json"]?.regularFileContents else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return try JSONDecoder().decode(ProjectFile.self, from: data)
        }
    }

    func apply(snapshot: sending ProjectFile, previous: sending ProjectFile?) async throws {
        project = snapshot
    }

    nonisolated func writer(configuration: sending WriteConfiguration) -> sending FileWrapperDocumentWriter<ProjectFile> {
        FileWrapperDocumentWriter(configuration) { snapshot, _ in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let file = FileWrapper(regularFileWithContents: try encoder.encode(snapshot))
            file.preferredFilename = "project.json"
            return FileWrapper(directoryWithFileWrappers: ["project.json": file])
        }
    }

    func snapshot(contentType: UTType) async throws -> sending ProjectFile {
        project
    }
}
