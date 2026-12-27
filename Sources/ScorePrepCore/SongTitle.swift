import Foundation

/// Picks a song's title from the text read on its first page, to suggest for its cover (Feature C).
public enum SongTitle {
    /// A line of text on the page. Positions are fractions of the page's height, from the top.
    public struct Line: Sendable, Equatable {
        public var text: String
        public var midY: Double
        public var height: Double
        public var confidence: Double

        public init(text: String, midY: Double, height: Double, confidence: Double) {
            self.text = text; self.midY = midY; self.height = height; self.confidence = confidence
        }
    }

    /// The largest clearly read line at the top of the page, or nil. Handwriting there can win over
    /// the title, so this is only ever a suggestion.
    public static func suggest(_ lines: [Line]) -> String? {
        let candidates = lines.filter { line in
            let letters = line.text.count(where: \.isLetter)
            let visible = line.text.count(where: { !$0.isWhitespace })
            return line.midY <= 0.14 && line.height >= 0.018 && line.confidence >= 0.9
                && letters >= 3 && Double(letters) >= 0.6 * Double(visible)
        }
        return candidates.max { $0.height < $1.height }.map { titleCased($0.text.trimmingCharacters(in: .whitespaces)) }
    }

    private static let smallWords: Set<String> = ["a", "an", "and", "at", "by", "for", "from", "in", "of", "on", "or", "the", "to", "with"]

    /// A title printed in capitals, in title case; any other title as it is.
    static func titleCased(_ title: String) -> String {
        guard title.contains(where: \.isLetter), !title.contains(where: \.isLowercase) else { return title }
        let words = title.split(separator: " ", omittingEmptySubsequences: true)
        return words.enumerated().map { i, word in
            let lower = word.lowercased()
            if i > 0, i < words.count - 1, smallWords.contains(lower) { return lower }
            // Abbreviations such as "RV" and "SATB"-like words without vowels stay as they are.
            guard lower.contains(where: { "aeiouyàáâäèéêëìíîïòóôöùúûü".contains($0) }) else { return String(word) }
            var result = "", startsPart = true
            for ch in lower {
                result += startsPart && ch.isLetter ? ch.uppercased() : String(ch)
                if ch.isLetter { startsPart = false } else if ch == "-" { startsPart = true }
            }
            return result
        }.joined(separator: " ")
    }
}
