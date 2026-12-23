import Foundation
import Testing
@testable import ScorePrepCore

/// Proposed page-number changes, and a person's edits applied on top of the sequencer's plan.
@Suite struct PageNumberReviewTests {
    static func candidate(_ v: Int, _ suffix: String = "", x: Double? = nil, y: Double = 0.03) -> PageNumberCandidate {
        PageNumberCandidate(value: v, suffix: suffix, x: x ?? (v % 2 == 1 ? 0.9 : 0.1), y: y)
    }

    static func page(_ n: Int, _ values: [Int] = [], staves: Int = 5) -> PageNumberInput {
        PageNumberInput(page: n, staffCount: staves, candidates: values.map { candidate($0) })
    }

    // MARK: - Changes

    @Test func changeKinds() {
        typealias R = PageNumberReview
        #expect(R.change(printed: Self.candidate(5), number: 5) == .none)
        #expect(R.change(printed: nil, number: 5) == .add)
        // Bottom numbers stay; a number is added at the top.
        #expect(R.change(printed: Self.candidate(5, x: 0.5, y: 0.95), number: 5) == .add)
        #expect(R.change(printed: Self.candidate(25, "A"), number: 26) == .replace)
        #expect(R.change(printed: Self.candidate(12), number: 13) == .replace)
        // Right number in the inner corner, or in the middle: moved to the outer corner.
        #expect(R.change(printed: Self.candidate(5, x: 0.1), number: 5) == .move)
        #expect(R.change(printed: Self.candidate(6, x: 0.5), number: 6) == .move)
        #expect(R.change(printed: Self.candidate(9, "A"), number: 9) == .removeLetter)
        #expect(R.change(printed: Self.candidate(9, "A", x: 0.1), number: 9) == .move)
        #expect(R.change(printed: Self.candidate(9), number: nil) == .none)
    }

    @Test func reviewWithoutEditsFollowsThePlan() {
        // Title page, then 2, (missing 3), 4.
        let plan = PageNumberSequencer.plan([Self.page(1), Self.page(2, [2]), Self.page(3), Self.page(4, [4]),
                                             Self.page(5, [5])])
        let r = PageNumberReview.review(plan)
        #expect(r.map(\.number) == [nil, 2, 3, 4, 5])
        #expect(r.map(\.change) == [.none, .none, .add, .none, .none])
        #expect(r.allSatisfy { $0.source == .automatic && $0.song == 0 })
    }

    @Test func numberEditCarriesOnThroughTheSong() {
        let plan = PageNumberSequencer.plan((1...5).map { Self.page($0, [$0]) })
        let r = PageNumberReview.review(plan, edits: [2: PageNumberEdit(number: .number(10))])
        #expect(r.map(\.number) == [1, 2, 10, 11, 12])
        #expect(r.map(\.source) == [.automatic, .automatic, .edited, .followsEdit, .followsEdit])
        #expect(r[2].change == .replace)
    }

    @Test func pageLeftAsIsKeepsItsNumberButIsNotChanged() {
        // Page 1's printed 1 wasn't found; Steve sets 1 and leaves the page as it is.
        let plan = PageNumberSequencer.plan([Self.page(1), Self.page(2, [2]), Self.page(3, [3])])
        let r = PageNumberReview.review(plan, edits: [0: PageNumberEdit(number: .number(1), leaveAsIs: true)])
        #expect(r[0].number == 1 && r[0].leftAsIs)
        #expect(r[0].change == .none && r[0].neededChange == .add)
        // Following pages still count on from it, and are changed as usual.
        let r2 = PageNumberReview.review(plan, edits: [0: PageNumberEdit(number: .number(4), leaveAsIs: true)])
        #expect(r2.map(\.number) == [4, 5, 6])
        #expect(r2.map(\.change) == [.none, .replace, .replace])
    }

    @Test func editDecodesWithoutLeaveAsIs() throws {
        let old = #"{"number":{"number":{"_0":4}}}"#.data(using: .utf8)!
        let edit = try JSONDecoder().decode(PageNumberEdit.self, from: old)
        #expect(edit == PageNumberEdit(number: .number(4)))
        let kept = PageNumberEdit(number: .automatic, leaveAsIs: true)
        #expect(try JSONDecoder().decode(PageNumberEdit.self, from: JSONEncoder().encode(kept)) == kept)
        #expect(!kept.isEmpty)
    }

    @Test func numberEditStopsAtTheNextSongAndAtTheNextEdit() {
        // Two songs: 1–3, then title page and 2–3.
        let plan = PageNumberSequencer.plan([Self.page(1, [1]), Self.page(2, [2]), Self.page(3, [3]),
                                             Self.page(4), Self.page(5, [2]), Self.page(6, [3])])
        #expect(plan.songs.count == 2)
        let r = PageNumberReview.review(plan, edits: [0: PageNumberEdit(number: .number(5))])
        #expect(r.map(\.number) == [5, 6, 7, nil, 2, 3])
        let r2 = PageNumberReview.review(plan, edits: [0: PageNumberEdit(number: .number(5)),
                                                        1: PageNumberEdit(number: .none)])
        #expect(r2.map(\.number) == [5, nil, 6, nil, 2, 3])
    }

    @Test func startingASongSplitsOne() {
        let plan = PageNumberSequencer.plan((1...6).map { Self.page($0, [$0]) })
        let r = PageNumberReview.review(plan, edits: [3: PageNumberEdit(number: .number(1), songStart: true)])
        #expect(r.map(\.song) == [0, 0, 0, 1, 1, 1])
        #expect(r.map(\.number) == [1, 2, 3, 1, 2, 3])
    }

    @Test func unknownPagesJoinASongAPersonStarts() {
        // fa23-2 pp. 18–21: four pages numbered by hand that the sequencer can't read.
        let plan = PageNumberSequencer.plan([Self.page(1, [2]), Self.page(2, [3]), Self.page(3), Self.page(4),
                                             Self.page(5), Self.page(6), Self.page(7), Self.page(8),
                                             Self.page(9, [8]), Self.page(10, [9])])
        let before = PageNumberReview.review(plan)
        #expect(before.contains { $0.needsAttention })
        let r = PageNumberReview.review(plan, edits: [3: PageNumberEdit(number: .number(1), songStart: true)])
        #expect(r[3].song != nil && r[3].song == r[6].song)
        #expect((3...6).map { r[$0].number } == [1, 2, 3, 4])
        #expect((3...6).allSatisfy { !r[$0].needsAttention })
        #expect(r[8].number == 8 && r[8].song != r[6].song)
    }

    @Test func joiningSongsMerges() {
        let plan = PageNumberSequencer.plan([Self.page(1, [1]), Self.page(2, [2]), Self.page(3),
                                             Self.page(4, [2]), Self.page(5, [3])])
        #expect(plan.songs.count == 2)
        let r = PageNumberReview.review(plan, edits: [2: PageNumberEdit(number: .number(3), songStart: false)])
        #expect(Set(r.map(\.song)) == [0])
        #expect(r.map(\.number) == [1, 2, 3, 4, 5])
        #expect(r[3].change == .replace && r[4].change == .replace)
    }

    @Test func editsEncodeAsJSON() throws {
        let edits = [PageNumberEdit(number: .number(4)), PageNumberEdit(number: .none, songStart: true),
                     PageNumberEdit(songStart: false)]
        let data = try JSONEncoder().encode(edits)
        #expect(try JSONDecoder().decode([PageNumberEdit].self, from: data) == edits)
    }

    @Test func placementIsSavedAndReachesThePage() throws {
        let place = PageNumberPlacement(side: .left, outerX: 120, baselineY: 88)
        let edit = PageNumberEdit(placement: place)
        #expect(!edit.isEmpty)
        #expect(try JSONDecoder().decode(PageNumberEdit.self, from: JSONEncoder().encode(edit)) == edit)
        let plan = PageNumberSequencer.plan([Self.page(1, [1]), Self.page(2), Self.page(3, [3])])
        let r = PageNumberReview.review(plan, edits: [1: edit])
        #expect(r[1].placement == place && r[1].change == .add && r[1].number == 2)
        #expect(r[0].placement == nil)
    }
}
