#if canImport(Vision) && canImport(ImageIO)
import ArgumentParser
import Foundation
import ScorePrepCore
import ScorePrepPlatform

struct PageNumbers: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "page-numbers",
        abstract: "Find the page numbers printed on a scanned PDF, its songs, and missing numbers.",
        discussion: """
            Changes nothing. Reports, per page, the song it belongs to, the number printed on it \
            and where, and the number it should carry: found, inferred (missing or unreadable), \
            renumbered (inserted repeat pages and the pages after them), or a title page.
            """
    )

    @Argument(help: "Input PDF.")
    var input: String

    @Option(help: "Pages to include, e.g. 2-55 or 1,3,7-9 (default: all). Songs are only found within them.")
    var pages: String?

    @Option(help: "Number of pages to scan at once (default: number of cores).")
    var jobs: Int?

    @Flag(help: "Print results as JSON.")
    var json = false

    @Flag(help: "Also list every mark read in each page's margins.")
    var marks = false

    @Option(help: "Save the scanned marks to this JSON file, or reuse them if it exists (to tune without re-reading).")
    var scanCache: String?

    struct Output: Encodable {
        var file: String
        var plan: PageNumberPlan
        var scans: [PDFPageNumberScan]?
    }

    func run() async throws {
        let url = URL(fileURLWithPath: input)
        let scans: [PDFPageNumberScan]
        if let scanCache, FileManager.default.fileExists(atPath: scanCache) {
            scans = try JSONDecoder().decode([PDFPageNumberScan].self, from: Data(contentsOf: URL(fileURLWithPath: scanCache)))
        } else {
            let selection = try pages.map { try PageSelection.parse($0, pageCount: ScanPDF(url: url).pageCount) }
            scans = try await PDFPageNumbers.scan(url, pages: selection, jobs: jobs ?? ProcessInfo.processInfo.activeProcessorCount)
            if let scanCache {
                try JSONEncoder().encode(scans).write(to: URL(fileURLWithPath: scanCache))
            }
        }
        let plan = PageNumberSequencer.plan(PDFPageNumbers.inputs(scans))
        if json {
            try printJSON(Output(file: input, plan: plan, scans: marks ? scans : nil))
            return
        }
        let byPage = Dictionary(uniqueKeysWithValues: scans.map { ($0.page, $0) })
        var lastSong: Int? = -1
        for a in plan.pages {
            if a.song != lastSong, let s = a.song {
                let song = plan.songs[s]
                print("Song \(s + 1): pp. \(song.firstPage)–\(song.lastPage)")
            }
            lastSong = a.song
            var line = String(format: "  p%-4d ", a.page)
            switch a.status {
            case .titlePage: line += "title page"
            case .noMusic: line += "no music"
            case .unknown: line += "unknown"
            case .found, .inferred, .renumbered, .guessed:
                line += String(format: "%-4@", a.number.map(String.init) ?? "?")
                switch a.status {
                case .found: line += " found"
                case .inferred: line += " inferred"
                case .guessed: line += " guessed (check)"
                default: line += " renumbered"
                }
            }
            if let p = a.printed { line += " (printed \(p.label), \(p.position))" }
            if let skipped = byPage[a.page]?.skipped { line += " [skipped: \(skipped)]" }
            print(line)
            if marks, let s = byPage[a.page] {
                for r in s.readings {
                    let m = r.mark
                    print(String(format: "        mark %@ x%.2f y%.3f h%d \"%@\" %.0f%%", m.band.rawValue,
                                 (Double(m.x) + Double(m.width) / 2) / Double(max(1, s.width)),
                                 (Double(m.y) + Double(m.height) / 2) / Double(max(1, s.height)),
                                 m.height, r.text, r.confidence * 100))
                }
            }
        }
        let counts = Dictionary(grouping: plan.pages, by: \.status).mapValues(\.count)
        print("\(plan.songs.count) songs; " + PageNumberAssignment.Status.allCasesForReport
            .compactMap { s in counts[s].map { "\($0) \(s.rawValue)" } }.joined(separator: ", "))
    }
}

extension PageNumberAssignment.Status {
    static let allCasesForReport: [Self] = [.found, .inferred, .renumbered, .guessed, .titlePage, .noMusic, .unknown]
}
#endif
