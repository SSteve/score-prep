import Testing
@testable import ScorePrepCore

@Suite struct PrintLayoutTests {
    /// Packet pages from runs: a song's page numbers (nil: no number), or `[]` for a page in no song.
    static func packet(_ runs: [[Int?]]) -> [ReviewedPage] {
        var pages: [ReviewedPage] = []
        var song = 0
        for run in runs {
            for number in run.isEmpty ? [nil] : run {
                pages.append(ReviewedPage(page: pages.count + 1, song: run.isEmpty ? nil : song, printed: nil,
                                          number: number, status: run.isEmpty ? .noMusic : .found, source: .automatic, change: .none))
            }
            if !run.isEmpty { song += 1 }
        }
        return pages
    }

    static func plan(_ runs: [[Int?]]) -> PrintLayout { PrintLayout.plan(packet(runs)) }

    /// Steve's table: what goes between two songs.
    @Test(arguments: [
        ([1, 2], [3, 4], []),
        ([1, 2], [2, 3], [PrintLayout.Page.cover(before: 2)]),
        ([1, 2, 3], [1, 2], [.blank(before: 3)]),
        ([1, 2, 3], [2, 3], [.blank(before: 3), .cover(before: 3)]),
    ] as [([Int?], [Int?], [PrintLayout.Page])])
    func addsPagesBetweenSongs(previous: [Int?], next: [Int?], added: [PrintLayout.Page]) {
        let layout = Self.plan([previous, next])
        #expect(layout.added(before: previous.count) == added)
        #expect(layout.addedCount == added.count)
        #expect(layout.problems.isEmpty)
    }

    @Test func firstSong() {
        #expect(Self.plan([[1, 2]]).addedCount == 0)
        #expect(Self.plan([[2, 3]]).pages == [.cover(before: 0), .packet(0), .packet(1)])
        // The program takes the place of the cover…
        #expect(Self.plan([[], [2, 3]]).addedCount == 0)
        // …unless it isn't on the front of that sheet.
        #expect(Self.plan([[], [], [2, 3]]).added(before: 2) == [.cover(before: 2)])
        #expect(Self.plan([[], [1, 2]]).added(before: 1) == [.blank(before: 1)])
    }

    /// A title page without a number counts as the number before the next page's.
    @Test func titlePages() {
        #expect(Self.plan([[nil, 2, 3]]).addedCount == 0)
        #expect(Self.plan([[nil, 3, 4]]).pages.first == .cover(before: 0))
        #expect(Self.plan([[nil, nil, 3]]).addedCount == 0)
    }

    @Test func neverAddsInsideASong() {
        // Page 3 is missing: 4 is on the right, and the next song still starts on the right side.
        let layout = Self.plan([[1, 2, 4, 5], [1, 2]])
        #expect(layout.addedCount == 0)
        #expect(layout.problems == [.wrongSide(song: 0, page: 2)])
        #expect(Self.plan([[1, 2, 2, 3], [2, 3]]).added(before: 4) == [.cover(before: 4)])
    }

    @Test func songWithoutNumbersStartsOnTheRight() {
        let layout = Self.plan([[1], [nil, nil]])
        #expect(layout.added(before: 1) == [.blank(before: 1)])
        #expect(layout.problems == [.noNumbers(song: 1)])
    }

    /// fa23-2 pp. 18–21, "Lo, How a Rose": music with only handwritten numbers is in no song.
    @Test func musicInNoSong() {
        var pages = Self.packet([[1, 2], [], [], [], [8, 9]])
        for i in 2...4 { pages[i].status = .unknown }
        let layout = PrintLayout.plan(pages)
        // Its last page is on the right but is no program page, so the next song still gets a cover.
        #expect(layout.added(before: 5) == [.blank(before: 5), .cover(before: 5)])
        #expect(layout.problems == [.notInSong(first: 2, last: 4)])
        // Once a person starts a song there, only its missing numbers are reported.
        for i in 2...4 { pages[i].song = 1 }
        for i in 5...6 { pages[i].song = 2 }
        #expect(PrintLayout.plan(pages).problems == [.noNumbers(song: 1)])
    }

    @Test func emptyPacket() { #expect(Self.plan([]) == PrintLayout()) }

    /// The packet Steve prepared by hand (Fall 2026): 148 pages, 160 printed.
    @Test func fall2026() {
        func song(_ first: Int, _ count: Int) -> [Int?] { (first..<first + count).map { $0 } }
        let layout = Self.plan([
            [], song(6, 10), song(3, 21), song(9, 6), song(4, 8), song(1, 11), song(61, 6), song(2, 7), song(3, 14),
            song(3, 9), song(2, 15), song(2, 7), song(5, 11), song(2, 11), song(2, 11),
        ])
        #expect(layout.pages.count == 160)
        #expect(layout.problems.isEmpty)
        let blanks = layout.pages.enumerated().filter { if case .blank = $1 { true } else { false } }.map { $0.offset + 1 }
        let covers = layout.pages.enumerated().filter { if case .cover = $1 { true } else { false } }.map { $0.offset + 1 }
        #expect(blanks == [12, 34, 50, 62, 100, 136])
        #expect(covers == [41, 69, 101, 117, 137, 149])
    }
}
