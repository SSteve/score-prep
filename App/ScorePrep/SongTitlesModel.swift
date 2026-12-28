import Foundation
import Observation
import ScorePrepPlatform

/// The song title being typed in the inspector. Kept outside the text field, with the page it is
/// for, so that exporting or selecting another page can't lose it.
@Observable
final class SongTitleDraft {
    /// The first page of the song whose title is being typed; nil when none is.
    var page: UUID?
    var text = ""
}

/// Titles read from the songs' first pages, suggested until Steve types or confirms one
/// (Feature C). Read in the background, once per page; not saved with the project.
@Observable
final class SongTitlesModel {
    nonisolated struct Page: Hashable, Sendable {
        var url: URL
        var page: Int
    }

    /// What was read, by page; an empty string where no title was found.
    private var titles: [Page: String] = [:]
    @ObservationIgnored private var wanted: [Page] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    func suggestion(_ page: Page) -> String? {
        titles[page].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Reads the titles of `pages` that haven't been read, one at a time.
    func read(_ pages: [Page]) {
        wanted = pages.filter { titles[$0] == nil }
        guard task == nil, !wanted.isEmpty else { return }
        task = Task { [weak self] in
            while let page = self?.next() {
                // Only a suggestion: a page that can't be read just has none.
                let title = (try? await SongTitleReader.read(page.url, page: page.page)) ?? ""
                self?.titles[page] = title
            }
            self?.task = nil
        }
    }

    private func next() -> Page? {
        wanted.removeAll { titles[$0] != nil }
        return wanted.first
    }
}
