import Foundation

/// Parses page selections such as "2-55", "1,3,7-9" or "10-" (page 10 to the end).
public enum PageSelection {
    public struct Error: Swift.Error, CustomStringConvertible, Equatable {
        public var description: String
    }

    /// Returns the selected 1-based page numbers. Pages past `pageCount` are an error, so a
    /// typo doesn't silently select nothing.
    public static func parse(_ text: String, pageCount: Int) throws -> Set<Int> {
        var pages = Set<Int>()
        for part in text.split(separator: ",", omittingEmptySubsequences: false) {
            let item = String(part).trimmingCharacters(in: .whitespaces)
            let bounds = item.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            let first: Int?, last: Int?
            switch bounds.count {
            case 1:
                first = Int(bounds[0]); last = first
            default:
                first = bounds[0].isEmpty ? 1 : Int(bounds[0])
                last = bounds[1].isEmpty ? pageCount : Int(bounds[1])
            }
            guard !item.isEmpty, let first, let last, first >= 1, first <= last else {
                throw Error(description: "invalid page range '\(item)' in '\(text)'")
            }
            guard last <= pageCount else {
                throw Error(description: "page \(last) is past the end of the document (\(pageCount) pages)")
            }
            pages.formUnion(first...last)
        }
        return pages
    }
}
