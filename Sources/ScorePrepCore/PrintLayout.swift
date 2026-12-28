import Foundation

/// The pages of the printing version (Feature C). Singers put tabs between songs, so in print every
/// song starts on a new sheet, with its odd pages on the right: a blank page fills the back of the
/// previous song's last sheet, and a cover page with the title goes before a song that starts on an
/// even page. Nothing is ever added inside a song.
public struct PrintLayout: Sendable, Equatable {
    public enum Page: Sendable, Codable, Equatable, Hashable {
        /// A page of the packet, by index.
        case packet(Int)
        /// An empty page before the song that starts at the given packet index.
        case blank(before: Int)
        /// A page with the title of the song that starts at the given packet index.
        case cover(before: Int)
    }

    public enum Problem: Sendable, Equatable {
        /// None of the song's pages has a number, so it is put on the right, like a page 1.
        case noNumbers(song: Int)
        /// The song's numbers skip or repeat, so from this page (packet index) on, odd numbers are
        /// on the left. Only the first such page of a song is reported.
        case wrongSide(song: Int, page: Int)
        /// Pages with music that are in no song (packet indices), e.g. a song whose numbers are only
        /// handwritten. Nothing is added before them, so a song may start in the wrong place.
        case notInSong(first: Int, last: Int)
    }

    public var pages: [Page] = []
    public var problems: [Problem] = []

    public init() {}

    /// How many pages are added to the packet.
    public var addedCount: Int {
        pages.count { if case .packet = $0 { false } else { true } }
    }

    /// The pages added before packet page `index`, in order.
    public func added(before index: Int) -> [Page] {
        pages.filter {
            switch $0 {
            case .packet: false
            case .blank(let i), .cover(let i): i == index
            }
        }
    }

    /// The number of the song's first page: its own, or counted back from the first page that has
    /// one (a scanned title page before p. 3 is p. 2). Nil if none has.
    static func startNumber(_ pages: [ReviewedPage], from start: Int) -> Int? {
        var i = start
        while i < pages.count, pages[i].song == pages[start].song {
            if let number = pages[i].number { return number - (i - start) }
            i += 1
        }
        return nil
    }

    /// Lays out `pages` (the whole packet, in order) by their numbers after review.
    public static func plan(_ pages: [ReviewedPage]) -> PrintLayout {
        var layout = PrintLayout()
        /// Whether the next page is printed on the right (the front of a sheet).
        var nextIsRight: Bool { layout.pages.count.isMultiple(of: 2) }
        var reported: Set<Int> = []
        for (i, page) in pages.enumerated() {
            if let song = page.song, i == 0 || pages[i - 1].song != song {
                let start = startNumber(pages, from: i)
                if start == nil { layout.problems.append(.noNumbers(song: song)) }
                if (start ?? 1).isMultiple(of: 2) {
                    // A page without music (the program) on the front of the sheet serves as the
                    // cover. Not one with music: that is the end of a song that wasn't recognized.
                    let hasFront = !nextIsRight && i > 0 && pages[i - 1].song == nil && pages[i - 1].status == .noMusic
                    if !hasFront {
                        if !nextIsRight { layout.pages.append(.blank(before: i)) }
                        layout.pages.append(.cover(before: i))
                    }
                } else if !nextIsRight {
                    layout.pages.append(.blank(before: i))
                }
            }
            if let song = page.song, let number = page.number, number.isMultiple(of: 2) == nextIsRight,
               reported.insert(song).inserted {
                layout.problems.append(.wrongSide(song: song, page: i))
            }
            if page.song == nil, page.status != .noMusic {
                if case .notInSong(let first, let last)? = layout.problems.last, last == i - 1 {
                    layout.problems[layout.problems.count - 1] = .notInSong(first: first, last: i)
                } else {
                    layout.problems.append(.notInSong(first: i, last: i))
                }
            }
            layout.pages.append(.packet(i))
        }
        return layout
    }
}
