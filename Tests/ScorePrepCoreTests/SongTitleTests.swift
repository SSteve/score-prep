import Testing
@testable import ScorePrepCore

@Suite struct SongTitleTests {
    @Test func picksTheLargestLineAtTheTop() {
        let lines = [
            SongTitle.Line(text: "for SATB and Piano", midY: 0.10, height: 0.021, confidence: 1),
            .init(text: "Glow", midY: 0.06, height: 0.024, confidence: 1),
            .init(text: "Moderato", midY: 0.2, height: 0.05, confidence: 1),      // too far down
            .init(text: "…..41", midY: 0.05, height: 0.06, confidence: 1),        // not words
            .init(text: "Dimic", midY: 0.05, height: 0.06, confidence: 0.3),      // badly read
        ]
        #expect(SongTitle.suggest(lines) == "Glow")
        #expect(SongTitle.suggest([]) == nil)
    }

    @Test(arguments: [
        ("WE NEED A LITTLE CHRISTMAS", "We Need a Little Christmas"),
        ("JESUS, OH WHAT A WONDERFUL CHILD", "Jesus, Oh What a Wonderful Child"),
        ("BEATUS VIR-RV 597", "Beatus Vir-Rv 597"),
        ("THE FIRST NOWELL", "The First Nowell"),
        ("I'LL BE HOME", "I'll Be Home"),
        ("O magnum mysterium", "O magnum mysterium"),
    ])
    func titleCase(printed: String, expected: String) { #expect(SongTitle.titleCased(printed) == expected) }
}
