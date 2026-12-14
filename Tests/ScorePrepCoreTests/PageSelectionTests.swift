import Testing
@testable import ScorePrepCore

@Suite struct PageSelectionTests {
    @Test func parsesRangesAndLists() throws {
        #expect(try PageSelection.parse("2-5", pageCount: 10) == [2, 3, 4, 5])
        #expect(try PageSelection.parse("1, 3,7-9", pageCount: 10) == [1, 3, 7, 8, 9])
        #expect(try PageSelection.parse("8-", pageCount: 10) == [8, 9, 10])
        #expect(try PageSelection.parse("-2", pageCount: 10) == [1, 2])
        #expect(try PageSelection.parse("4", pageCount: 4) == [4])
    }

    @Test(arguments: ["", "0", "3-2", "a", "1,,2", "1-2-3", "11", "5-11"])
    func rejectsInvalid(_ text: String) {
        #expect(throws: PageSelection.Error.self) { try PageSelection.parse(text, pageCount: 10) }
    }
}
