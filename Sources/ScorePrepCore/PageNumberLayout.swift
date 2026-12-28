import Foundation

/// A rectangle in image pixels, origin at the top left.
public struct PixelRect: Sendable, Codable, Equatable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public init(_ m: MarginMark) {
        self.init(x: Double(m.x), y: Double(m.y), width: Double(m.width), height: Double(m.height))
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }

    public func union(_ o: PixelRect) -> PixelRect {
        let x0 = min(x, o.x), y0 = min(y, o.y)
        return PixelRect(x: x0, y: y0, width: max(maxX, o.maxX) - x0, height: max(maxY, o.maxY) - y0)
    }

    public func contains(_ o: PixelRect) -> Bool {
        o.x >= x && o.y >= y && o.maxX <= maxX && o.maxY <= maxY
    }

    public func intersects(_ o: PixelRect) -> Bool {
        x < o.maxX && o.x < maxX && y < o.maxY && o.y < maxY
    }
}

/// Where a page's music is, as the page-number layout needs it. Measured on the original page.
public struct PageGeometry: Sendable, Codable, Equatable {
    public var width: Int
    public var height: Int
    /// Distance between staff lines plus a line's thickness; nil on a page without staves.
    public var staffUnit: Double?
    /// The top staff, whose top line numbers are placed above.
    public var firstStaff: StaffFit?
    /// Left and right ends of the traced staves.
    public var musicLeft: Double?
    public var musicRight: Double?

    public init(width: Int, height: Int, staffUnit: Double? = nil, firstStaff: StaffFit? = nil,
                musicLeft: Double? = nil, musicRight: Double? = nil) {
        self.width = width; self.height = height; self.staffUnit = staffUnit
        self.firstStaff = firstStaff; self.musicLeft = musicLeft; self.musicRight = musicRight
    }

    public init(_ analysis: PageAnalysis) {
        let fits = analysis.fits
        let first = fits.min { $0.y(line: 0, at: $0.xRef) < $1.y(line: 0, at: $1.xRef) }
        self.init(width: analysis.width, height: analysis.height,
                  staffUnit: analysis.metrics.map { Double($0.staffSpace + $0.lineThickness) },
                  firstStaff: first, musicLeft: fits.map(\.xMin).min(), musicRight: fits.map(\.xMax).max())
    }

    /// The top line of the first staff at x, if there are staves.
    func staffTop(at x: Double) -> Double? {
        guard let f = firstStaff, let unit = staffUnit else { return nil }
        return f.offsets[0] + f.extendedShape(at: x, limit: unit)
    }
}

/// Where there is ink near the top of a page, in cells of a few pixels: so an added number is
/// never drawn over anything (a printed number that wasn't read, a bar number, handwriting).
public struct InkGrid: Sendable, Codable, Equatable {
    /// Cell size in pixels.
    public var cell: Int
    /// Size in cells; the grid covers the page's top `rows × cell` pixels.
    public var columns: Int
    public var rows: Int
    /// One byte per cell, row by row: 1 where there is ink.
    public var cells: [UInt8]

    /// The grid of `ink`'s top `fraction` of rows. Specks of dust are left out.
    public init(ink: BitMask, fraction: Double = 0.3, cell: Int = 4, speck: Int = 10) {
        let w = ink.width, h = min(ink.height, Int(Double(ink.height) * fraction))
        self.cell = cell
        columns = (w + cell - 1) / cell
        rows = (h + cell - 1) / cell
        var cells = [UInt8](repeating: 0, count: columns * rows)
        var seen = [Bool](repeating: false, count: w * h)
        var stack: [Int] = [], members: [Int] = []
        for start in 0..<(w * h) where ink.bits[start] != 0 && !seen[start] {
            seen[start] = true
            stack.append(start)
            members.removeAll(keepingCapacity: true)
            while let i = stack.popLast() {
                members.append(i)
                let x = i % w, y = i / w
                for ny in max(0, y - 1)...min(h - 1, y + 1) {
                    for nx in max(0, x - 1)...min(w - 1, x + 1) {
                        let j = ny * w + nx
                        if ink.bits[j] != 0 && !seen[j] { seen[j] = true; stack.append(j) }
                    }
                }
            }
            guard members.count >= speck else { continue }
            for i in members { cells[(i / w / cell) * columns + (i % w) / cell] = 1 }
        }
        self.cells = cells
    }

    public init(cell: Int, columns: Int, rows: Int, cells: [UInt8]) {
        self.cell = cell; self.columns = columns; self.rows = rows; self.cells = cells
    }

    /// Whether any ink lies in `r`, apart from what lies in `except`. Areas below the grid count
    /// as ink (unknown).
    public func hasInk(in r: PixelRect, except: [PixelRect] = []) -> Bool {
        let c = Double(cell)
        let x0 = max(0, Int((r.x / c).rounded(.down))), x1 = min(columns - 1, Int((r.maxX / c).rounded(.down)))
        let y0 = max(0, Int((r.y / c).rounded(.down))), y1 = Int((r.maxY / c).rounded(.down))
        if y1 >= rows { return true }
        guard x0 <= x1, y0 <= y1 else { return false }
        for y in y0...y1 {
            for x in x0...x1 where cells[y * columns + x] != 0 {
                let cellRect = PixelRect(x: Double(x) * c, y: Double(y) * c, width: c, height: c)
                if !except.contains(where: { $0.intersects(cellRect) }) { return true }
            }
        }
        return false
    }
}

extension InkGrid {
    /// Boxes of ink touching the top edge, lying wholly inside `area` (ink running out of it is
    /// music or text, not remains) and no bigger than `limit` (a cut-off number's remains, not a
    /// note or a title): what `PageNumberRenderer.cutOffRemains` whites out, as far as cells show
    /// it. Cells make boxes up to two cells bigger than the ink, so the limit is that much looser
    /// here, and anything the renderer whites out is among these.
    public func edgeRemains(in area: PixelRect, limit: (width: Double, height: Double)) -> [PixelRect] {
        let c = Double(cell)
        func inside(_ x: Int, _ y: Int) -> Bool {
            let cx = (Double(x) + 0.5) * c, cy = (Double(y) + 0.5) * c
            return cx >= area.x && cx < area.maxX && cy < area.maxY
        }
        func ink(_ x: Int, _ y: Int) -> Bool { x >= 0 && x < columns && y >= 0 && y < rows && cells[y * columns + x] != 0 }
        var seen = Set<Int>()
        var boxes: [PixelRect] = []
        for sx in 0..<columns where ink(sx, 0) && inside(sx, 0) && !seen.contains(sx) {
            var stack = [(sx, 0)], minX = sx, maxX = sx, maxY = 0, escaped = false
            seen.insert(sx)
            while let (x, y) = stack.popLast() {
                minX = min(minX, x); maxX = max(maxX, x); maxY = max(maxY, y)
                for dy in -1...1 {
                    for dx in -1...1 where ink(x + dx, y + dy) {
                        let nx = x + dx, ny = y + dy
                        if !inside(nx, ny) || ny >= rows - 1 { escaped = true; continue }
                        if seen.insert(ny * columns + nx).inserted { stack.append((nx, ny)) }
                    }
                }
            }
            let box = PixelRect(x: Double(minX) * c, y: 0, width: Double(maxX - minX + 1) * c, height: Double(maxY + 1) * c)
            if !escaped, box.width <= limit.width + 2 * c, box.height <= limit.height + 2 * c {
                boxes.append(box)
            }
        }
        return boxes
    }
}

/// How a printed number looks, measured on the scan so added numbers can match it.
public struct MarkStyle: Sendable, Codable, Equatable {
    /// How closely each candidate font matches the mark (0–1, higher is closer), by font name.
    public var fontScores: [String: Double]
    /// Gray level of the mark's ink (0 black – 255 white).
    public var ink: Double

    public init(fontScores: [String: Double], ink: Double) {
        self.fontScores = fontScores; self.ink = ink
    }
}

/// A mark in a page's top or bottom margin, as the layout sees it.
public struct LayoutMark: Sendable, Codable, Equatable {
    public var mark: MarginMark
    /// The number the mark reads as, if any.
    public var value: Int?
    /// The text read ("A" for a lone letter).
    public var text: String
    public var style: MarkStyle?

    public init(mark: MarginMark, value: Int?, text: String, style: MarkStyle? = nil) {
        self.mark = mark; self.value = value; self.text = text; self.style = style
    }
}

/// One page's input to the layout.
public struct PageLayoutInput: Sendable, Codable, Equatable {
    public var geometry: PageGeometry
    public var marks: [LayoutMark]
    /// Ink near the top of the page; without it, numbers aren't drawn (nothing is known to be clear).
    public var topInk: InkGrid?
    /// Crowded marks in the outer top corners, read (`MarginMarks.findCrowded`): one that reads as
    /// exactly the number to add, where it would go, is the page's own number.
    public var crowded: [LayoutMark]

    public init(geometry: PageGeometry, marks: [LayoutMark], topInk: InkGrid? = nil, crowded: [LayoutMark] = []) {
        self.geometry = geometry; self.marks = marks; self.topInk = topInk; self.crowded = crowded
    }
}

/// The layout's decision for one page.
public struct PageNumberLayoutResult: Sendable, Equatable {
    public enum Problem: String, Sendable, Codable {
        /// Something is printed or written where the number would go. Nothing is changed.
        case blocked
        /// A mark the size of a number is near where the number would go: most likely the
        /// page's number, printed but not read. Nothing is changed. (Only for a replace, move or
        /// letter removal; when a number would be added, such a mark is `printedUnread`.)
        case probablyPrinted
        /// The printed number to white out couldn't be found on the page. Nothing is changed.
        case oldNumberNotFound
        /// There is no room for the number above the music. Nothing is changed.
        case noRoom
    }

    /// What will be done to the page; nil if it is left as it is.
    public var drawing: PageNumberDrawing?
    /// Why a change the review proposes can't be made, if it can't.
    public var problem: Problem?
    /// For `.blocked` and `.noRoom`: the number that would have been drawn, to show where.
    public var blockedDrawing: PageNumberDrawing?
    /// A number was to be added, but a mark the size of a number is where it would go: the
    /// page's own number, printed but not read (B1 infers the number from its neighbors). The
    /// page is left as it is, and that's not a problem: in a check of 20 such pages, 19 had their
    /// number printed (Steve, 2026-12-17). The mark, in the original page's pixels.
    public var printedUnread: PixelRect?
    /// For a number that can't be added, moved or replaced by itself (`problem` is set): the best guess at its place,
    /// for a person to drag from (Feature I). Never drawn on the page until it has been placed,
    /// and until then an old number stays too (the guess has no white-outs).
    public var guess: PageNumberDrawing?
    /// With `printedUnread`: where the number would go if a person decides to add it anyway, e.g.
    /// because the printed one is mostly cut off (fa26-2 p. 23). Unlike `guess` it isn't shown
    /// until they ask for it, as nearly all of these pages do have their number.
    public var anyway: PageNumberDrawing?

    public init(drawing: PageNumberDrawing? = nil, problem: Problem? = nil, blockedDrawing: PageNumberDrawing? = nil,
                printedUnread: PixelRect? = nil, guess: PageNumberDrawing? = nil,
                anyway: PageNumberDrawing? = nil) {
        self.drawing = drawing; self.problem = problem; self.blockedDrawing = blockedDrawing
        self.printedUnread = printedUnread; self.guess = guess; self.anyway = anyway
    }
}

/// What to do to one page: areas to white out and the number to write. All coordinates are in
/// the original page's pixels (before straightening).
public struct PageNumberDrawing: Sendable, Codable, Equatable, Hashable {
    public enum Side: String, Sendable, Codable, Hashable { case left, right }

    /// The number to write; "" if nothing is written (only a letter removed).
    public var text: String
    public var font: String
    /// Height of the digits' ink, in pixels.
    public var digitHeight: Double
    /// Which corner; the number's ink is aligned to `outerX` on this side.
    public var side: Side
    /// The outer edge of the number's ink (its right edge for `.right`, left edge for `.left`).
    /// For a letter removal (`text` empty), the kept digits' right edge: white-outs are never
    /// padded left of it.
    public var outerX: Double
    /// The bottom of the digits' ink (the baseline).
    public var baselineY: Double
    /// Gray level to draw the number in (0 black – 255 white), matching the printed numbers.
    public var ink: Double
    /// Areas whose ink is removed (the old number, a hand-written letter), unpadded.
    public var whiteOuts: [PixelRect]
    /// If set, small ink touching the top edge of the page inside this area is removed: the
    /// remains of a number cut off by the scanner.
    public var cutOffArea: PixelRect?
    /// A person decides this number's place (Feature I). It may lie over ink, and
    /// nothing is whited out for it but the old number it replaces (`whiteOuts`) and, if the program
    /// could add it by itself, a cut-off number's remains (`cutOffArea`), and where it is put never moves the page (`automaticPlace`).
    public var manual: Bool
    /// For a number placed by hand that the program could add by itself: where it would have put it.
    /// The page is moved (`inkOffset`) as for that place, so that it stays still when the number is moved.
    public var automaticPlace: PageNumberPlacement?

    public init(text: String, font: String, digitHeight: Double, side: Side, outerX: Double, baselineY: Double,
                ink: Double, whiteOuts: [PixelRect], cutOffArea: PixelRect? = nil, manual: Bool = false,
                automaticPlace: PageNumberPlacement? = nil) {
        self.text = text; self.font = font; self.digitHeight = digitHeight; self.side = side
        self.outerX = outerX; self.baselineY = baselineY; self.ink = ink
        self.whiteOuts = whiteOuts; self.cutOffArea = cutOffArea; self.manual = manual
        self.automaticPlace = automaticPlace
    }

    private enum CodingKeys: String, CodingKey {
        case text, font, digitHeight, side, outerX, baselineY, ink, whiteOuts, cutOffArea, manual, automaticPlace
    }

    // Approvals saved before `manual` and `automaticPlace` existed have no such keys.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        font = try c.decode(String.self, forKey: .font)
        digitHeight = try c.decode(Double.self, forKey: .digitHeight)
        side = try c.decode(Side.self, forKey: .side)
        outerX = try c.decode(Double.self, forKey: .outerX)
        baselineY = try c.decode(Double.self, forKey: .baselineY)
        ink = try c.decode(Double.self, forKey: .ink)
        whiteOuts = try c.decode([PixelRect].self, forKey: .whiteOuts)
        cutOffArea = try c.decodeIfPresent(PixelRect.self, forKey: .cutOffArea)
        manual = try c.decodeIfPresent(Bool.self, forKey: .manual) ?? false
        automaticPlace = try c.decodeIfPresent(PageNumberPlacement.self, forKey: .automaticPlace)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        try c.encode(font, forKey: .font)
        try c.encode(digitHeight, forKey: .digitHeight)
        try c.encode(side, forKey: .side)
        try c.encode(outerX, forKey: .outerX)
        try c.encode(baselineY, forKey: .baselineY)
        try c.encode(ink, forKey: .ink)
        try c.encode(whiteOuts, forKey: .whiteOuts)
        try c.encodeIfPresent(cutOffArea, forKey: .cutOffArea)
        if manual { try c.encode(true, forKey: .manual) }
        try c.encodeIfPresent(automaticPlace, forKey: .automaticPlace)
    }

    /// The biggest piece of ink at the top edge taken as the remains of a cut-off number: no
    /// taller than a digit and a fifth, no wider than the number and a digit.
    public static func remainsLimit(digitHeight: Double, digits: Int) -> (width: Double, height: Double) {
        (digitHeight * 0.62 * Double(digits) + digitHeight, 1.2 * digitHeight)
    }

    public var remainsLimit: (width: Double, height: Double) {
        Self.remainsLimit(digitHeight: digitHeight, digits: max(1, text.count))
    }

    /// A rough box for the new number, assuming digits about 0.6 of their height wide (the
    /// renderer knows the real width).
    public var approximateBox: PixelRect? {
        guard !text.isEmpty else { return nil }
        let w = digitHeight * 0.62 * Double(text.count)
        let x = side == .right ? outerX - w : outerX
        return PixelRect(x: x, y: baselineY - digitHeight, width: w, height: digitHeight)
    }
}

/// Works out where added numbers go and what is whited out (B2). Pure geometry: fonts are
/// named, measured and drawn on the platform side.
///
/// Size, position and font come from the song's own printed numbers in a top corner: their
/// digit height, how far their outer edge is from the end of the staves, and how far their
/// baseline is above the first staff. Measuring from the staves, not the paper's edges, keeps
/// numbers in place when a scan sits higher or lower on the glass. Songs without printed
/// numbers use the packet's.
public enum PageNumberLayout {
    /// Fonts tried for added numbers. The scans' digits are 15–25 px high, too small to tell
    /// serif faces apart reliably, but weight and serif against sans show.
    public static let fonts = ["TimesNewRomanPSMT", "TimesNewRomanPS-BoldMT", "Helvetica", "Helvetica-Bold"]
    public static let defaultFont = "TimesNewRomanPSMT"

    /// A printed number's size and place relative to the music.
    struct Reference {
        var digitHeight: Double
        /// From the end of the staves to the number's outer edge, inward positive.
        var inset: Double
        /// From the number's baseline up to the first staff's top line.
        var rise: Double
        /// Distance of the baseline from the top of the page, for pages without staves.
        var baselineY: Double
        /// Distance of the outer edge from the page's edge, for pages without staves.
        var edgeInset: Double
        var style: MarkStyle?
        /// From the top of the page to the top of the number.
        var topMargin: Double { baselineY - digitHeight }
    }

    /// What to do to each page. `pages` and `inputs` are in packet order and the same length.
    public static func plan(_ pages: [ReviewedPage], inputs: [PageLayoutInput]) -> [PageNumberLayoutResult] {
        precondition(pages.count == inputs.count)
        var bySong: [Int: [Reference]] = [:]
        var all: [Reference] = []
        for (i, p) in pages.enumerated() {
            guard let printed = p.printed, printed.y < 0.5,
                  let ref = reference(printed, inputs[i]) else { continue }
            all.append(ref)
            if let s = p.song { bySong[s, default: []].append(ref) }
        }
        let packet = summarize(all)
        var songSummaries: [Int: Summary] = [:]
        for (s, refs) in bySong { songSummaries[s] = summarize(refs) }

        return pages.indices.map { i in
            let p = pages[i]
            guard p.change != .none, let number = p.number else { return PageNumberLayoutResult() }
            let summary = p.song.flatMap { songSummaries[$0] } ?? packet
            let decided = drawing(for: p, number: number, input: inputs[i], summary: summary, fallbackFont: packet?.font)
            // A person's place for a new number overrides everything: they can see the page. An old
            // number that it replaces is still whited out.
            if p.change != .removeLetter, let place = p.placement {
                switch decided {
                case .success(let d):
                    // Moving the program's own number doesn't bring back the remains it removes.
                    var moved = manual(d, at: place)
                    moved.whiteOuts = d.whiteOuts
                    moved.cutOffArea = d.cutOffArea
                    moved.automaticPlace = PageNumberPlacement(d)
                    return PageNumberLayoutResult(drawing: moved)
                case .failure(let e):
                    if let d = e.drawing {
                        var placed = manual(d, at: place)
                        placed.whiteOuts = d.whiteOuts
                        return PageNumberLayoutResult(drawing: placed)
                    }
                }
            }
            switch decided {
            case .success(let d): return PageNumberLayoutResult(drawing: d)
            case .failure(let e) where e.problem == .probablyPrinted && p.change == .add:
                return PageNumberLayoutResult(printedUnread: e.mark,
                                              anyway: e.drawing.flatMap { bestGuess($0, on: inputs[i].geometry) })
            case .failure(let e):
                let guess = e.drawing.flatMap { bestGuess($0, on: inputs[i].geometry) }
                return PageNumberLayoutResult(problem: e.problem, blockedDrawing: e.drawing, guess: guess)
            }
        }
    }

    /// `drawing`'s number, looking the same, where a person put it. Only the number, without
    /// anything whited out.
    static func manual(_ drawing: PageNumberDrawing, at place: PageNumberPlacement) -> PageNumberDrawing {
        var d = drawing
        d.side = place.side
        d.outerX = place.outerX
        d.baselineY = place.baselineY
        d.whiteOuts = []
        d.cutOffArea = nil
        d.manual = true
        return d
    }

    /// Where a number that can't be added by itself is offered to a person: where it would have
    /// gone, moved onto the page if need be.
    static func bestGuess(_ drawing: PageNumberDrawing, on page: PageGeometry) -> PageNumberDrawing? {
        guard let box = drawing.approximateBox, page.width > 0, page.height > 0 else { return nil }
        var place = PageNumberPlacement(drawing)
        let w = Double(page.width), h = Double(page.height), margin = 2.0
        place.outerX += max(0, margin - box.x) - max(0, box.maxX - (w - margin))
        place.baselineY = min(max(place.baselineY, drawing.digitHeight + margin), h - margin)
        return manual(drawing, at: place)
    }

    struct Summary {
        var digitHeight: Double
        var inset: Double
        var rise: Double
        var baselineY: Double
        var edgeInset: Double
        var font: String?
        var ink: Double?
        /// The usual gap between the top of the page and a printed number's top.
        var topMargin: Double
    }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func summarize(_ refs: [Reference]) -> Summary? {
        guard !refs.isEmpty else { return nil }
        var totals: [String: Double] = [:]
        for r in refs { for (f, s) in r.style?.fontScores ?? [:] where fonts.contains(f) { totals[f, default: 0] += s } }
        let font = totals.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
        let inks = refs.compactMap { $0.style?.ink }
        return Summary(digitHeight: median(refs.map(\.digitHeight)), inset: median(refs.map(\.inset)),
                       rise: median(refs.map(\.rise)), baselineY: median(refs.map(\.baselineY)),
                       edgeInset: median(refs.map(\.edgeInset)), font: font, ink: inks.isEmpty ? nil : median(inks),
                       topMargin: median(refs.map(\.topMargin)))
    }

    /// The mark of a printed candidate's digits: the mark it was read from, or, when that mark
    /// also holds a hand-written letter ("9A" read as one mark), the narrowest part of it reading
    /// as the same number (`MarginMarks.find` offers the digits on their own too).
    static func digitsMark(_ printed: PageNumberCandidate, _ input: PageLayoutInput) -> LayoutMark? {
        let g = input.geometry
        let cx = printed.x * Double(g.width), cy = printed.y * Double(g.height)
        let same = input.marks.filter { $0.value == printed.value }
        guard let read = same
            .min(by: { hypot(PixelRect($0.mark).midX - cx, PixelRect($0.mark).midY - cy)
                     < hypot(PixelRect($1.mark).midX - cx, PixelRect($1.mark).midY - cy) })
            .flatMap({ hypot(PixelRect($0.mark).midX - cx, PixelRect($0.mark).midY - cy) < 2 ? $0 : nil })
        else { return nil }
        return same.filter { PixelRect(read.mark).contains(PixelRect($0.mark)) }
            .min { $0.mark.width < $1.mark.width } ?? read
    }

    /// A lone letter just right of the digits (the "A" of "9A"), as `PDFPageNumbers.letterAfter`,
    /// or centered in the right half of a mark that holds both (no digits-only part was read).
    static func letterMark(after digits: MarginMark, _ input: PageLayoutInput) -> MarginMark? {
        for m in input.marks where m.mark != digits && m.text.count == 1 && "ABCDabcd".contains(m.text) {
            let o = m.mark
            let gap = o.x - (digits.x + digits.width)
            let overlap = min(digits.y + digits.height, o.y + o.height) - max(digits.y, o.y)
            if gap >= -digits.height / 4, gap <= 2 * digits.height, overlap > 0 { return o }
            if PixelRect(digits).contains(PixelRect(o)), PixelRect(o).midX > PixelRect(digits).midX { return o }
        }
        return nil
    }

    /// Size and place of a printed number in a top corner, if the page has staves.
    static func reference(_ printed: PageNumberCandidate, _ input: PageLayoutInput) -> Reference? {
        guard printed.x < 0.3 || printed.x > 0.7, let m = digitsMark(printed, input) else { return nil }
        let g = input.geometry
        let box = PixelRect(m.mark)
        let right = printed.x > 0.5
        guard let left = g.musicLeft, let rightEnd = g.musicRight,
              let top = g.staffTop(at: box.midX) else { return nil }
        let inset = right ? rightEnd - box.maxX : box.x - left
        let rise = top - box.maxY
        guard rise > 0 else { return nil }
        return Reference(digitHeight: box.height, inset: inset, rise: rise, baselineY: box.maxY,
                         edgeInset: right ? Double(g.width) - box.maxX : box.x, style: m.style)
    }

    struct Failure: Error {
        var problem: PageNumberLayoutResult.Problem
        var drawing: PageNumberDrawing? = nil
        /// For `.probablyPrinted`: the mark that looks like a number.
        var mark: PixelRect? = nil
    }

    static func drawing(for p: ReviewedPage, number: Int, input: PageLayoutInput, summary: Summary?,
                        fallbackFont: String?) -> Result<PageNumberDrawing, Failure> {
        let g = input.geometry
        let unit = g.staffUnit ?? Double(g.height) / 110
        let side: PageNumberDrawing.Side = number % 2 == 1 ? .right : .left

        // What is whited out.
        var whiteOuts: [PixelRect] = []
        let digits = p.printed.flatMap { $0.y < 0.5 ? digitsMark($0, input) : nil }
        switch p.change {
        case .replace, .move:
            guard let d = digits else { return .failure(Failure(problem: .oldNumberNotFound)) }
            var area = PixelRect(d.mark)
            if let letter = letterMark(after: d.mark, input) { area = area.union(PixelRect(letter)) }
            // Marks that contain the digits (the digits and letter read as one mark).
            for m in input.marks where PixelRect(m.mark).contains(PixelRect(d.mark)) {
                area = area.union(PixelRect(m.mark))
            }
            whiteOuts.append(area)
        case .removeLetter:
            guard let d = digits, let letter = letterMark(after: d.mark, input) else {
                return .failure(Failure(problem: .oldNumberNotFound))
            }
            // Only what lies right of the digits, in case the letter's mark overlaps them. When
            // one mark holds both, the digits end where the letter begins.
            let l = PixelRect(letter)
            let digitsEnd = PixelRect(d.mark).contains(l) ? l.x - 1 : PixelRect(d.mark).maxX
            let x0 = max(l.x, digitsEnd + 1)
            whiteOuts.append(PixelRect(x: x0, y: l.y, width: l.maxX - x0, height: l.height))
            return .success(PageNumberDrawing(text: "", font: summary?.font ?? fallbackFont ?? defaultFont,
                                              digitHeight: Double(d.mark.height), side: side,
                                              outerX: digitsEnd, baselineY: PixelRect(d.mark).maxY,
                                              ink: summary?.ink ?? 40, whiteOuts: whiteOuts))
        case .add, .none:
            break
        }

        // Where the new number goes.
        var digitHeight = summary?.digitHeight ?? 1.9 * unit
        let inset = summary?.inset ?? 0
        let rise = summary?.rise ?? 2.5 * unit
        var outerX: Double
        var baseline: Double
        if p.change == .replace, let d = digits, let printed = p.printed, printed.suffix.isEmpty,
           PageNumberReview.isOuterCorner(printed, for: number) {
            // Replacing a number in the right corner: the new one takes the old one's place.
            // (Not one with a hand-written letter, whose mark may include the letter.)
            let box = PixelRect(d.mark)
            digitHeight = box.height
            outerX = side == .right ? box.maxX : box.x
            baseline = box.maxY
        } else if let left = g.musicLeft, let right = g.musicRight {
            outerX = side == .right ? right - inset : left + inset
            let width = digitHeight * 0.62 * Double(String(number).count)
            let mid = side == .right ? outerX - width / 2 : outerX + width / 2
            baseline = (g.staffTop(at: mid) ?? Double(g.height) * 0.08) - rise
        } else {
            let edge = summary?.edgeInset ?? Double(g.width) * 0.12
            outerX = side == .right ? Double(g.width) - edge : edge
            baseline = summary?.baselineY ?? Double(g.height) * 0.05
        }
        // Keep the number on the page and clear of the music: no closer to the top edge than
        // the song's printed numbers come (and at most its own height), and half a staff space
        // above the first staff.
        let staffTop = g.staffTop(at: outerX)
        let topMargin = min(digitHeight, max(0.5 * digitHeight, summary?.topMargin ?? digitHeight))
        baseline = max(baseline, digitHeight + topMargin)
        if let t = staffTop { baseline = min(baseline, t - 0.5 * unit) }
        var cutOff: PixelRect? = nil
        if p.change == .add {
            // Remains of a number cut off at the top edge, around where the number goes.
            let w = digitHeight * 0.62 * Double(String(number).count)
            let x0 = (side == .right ? outerX - w : outerX) - 2 * digitHeight
            let bottom = (staffTop ?? baseline + digitHeight) - unit
            if bottom > 2 {
                cutOff = PixelRect(x: max(0, x0), y: 0, width: w + 4 * digitHeight, height: bottom)
            }
        }
        let result = PageNumberDrawing(text: String(number), font: summary?.font ?? fallbackFont ?? defaultFont,
                                       digitHeight: digitHeight, side: side, outerX: outerX, baselineY: baseline,
                                       ink: summary?.ink ?? 40, whiteOuts: whiteOuts, cutOffArea: cutOff)
        if baseline - digitHeight < 0 { return .failure(Failure(problem: .noRoom, drawing: result)) }
        // Never draw over ink (other than what is whited out), with room around the number, nor
        // beside a mark that looks like a number: unread printed numbers are common (faint,
        // unusual fonts, cut off, crowded by bar numbers), and a second number next to the
        // first would be worse than none.
        guard let grid = input.topInk, let box = result.approximateBox else {
            return .failure(Failure(problem: .blocked, drawing: result))
        }
        let replaced = Set(whiteOuts)
        let near = PixelRect(x: box.x - 3 * digitHeight, y: box.y - 1.5 * digitHeight,
                             width: box.width + 6 * digitHeight, height: box.height + 3 * digitHeight)
        func isBarNumber(_ r: PixelRect) -> Bool {
            // Bar numbers (and rehearsal marks) sit just above the first staff, over the music.
            guard let left = g.musicLeft, let right = g.musicRight, let top = g.staffTop(at: r.midX) else { return false }
            return top - r.maxY < 2.5 * unit && r.midX > left - unit && r.midX < right
        }
        // Crowded marks count only when they read as exactly this number: a hand-written letter
        // can look like any number, but rarely reads as the very number expected here.
        // Nor when they are part of a longer number ("18" of bar number "184", sp25-1 p. 31) or a
        // bar number themselves. At the top edge, it must be (nearly) whole: Vision reads numbers
        // missing a third of their height (fa26-1 pp. 10, 51), and those are redrawn below.
        let sameNumber = p.change == .add ? input.crowded.first { m in
            let r = PixelRect(m.mark)
            let atEdge = m.mark.y == 0
            guard m.value == number, r.intersects(near) || (atEdge && cutOff?.intersects(r) == true), !isBarNumber(r),
                  r.height >= (atEdge ? 0.8 : 0.6) * digitHeight, r.height <= 1.6 * digitHeight
            else { return false }
            let partOfLonger = (input.crowded + input.marks).contains { o in
                o.mark != m.mark && PixelRect(o.mark).contains(r) && o.value != nil && o.value != number
            }
            return !partOfLonger
        } : nil
        let numberLike = sameNumber ?? input.marks.first { m in
            let r = PixelRect(m.mark)
            return m.mark.band == .top && r.intersects(near) && !replaced.contains(where: { $0.intersects(r) })
                && !isBarNumber(r)
                && r.height >= 0.6 * digitHeight && r.height <= 1.6 * digitHeight
                && r.width <= 1.2 * digitHeight * Double(max(2, String(number).count))
        }
        if let numberLike {
            return .failure(Failure(problem: .probablyPrinted, drawing: result, mark: PixelRect(numberLike.mark)))
        }
        // A number at the top edge was cut off by the scanner (ink on the first row almost always
        // is; a 4 px grid can't tell a whole number from one missing its top few pixels, as on
        // fa26-1 p. 4). Its remains are whited out with `cutOffArea` and the number drawn again
        // (Steve, 2026-12-17), so they don't count as ink in the way.
        let remains = cutOff.map {
            grid.edgeRemains(in: $0, limit: PageNumberDrawing.remainsLimit(digitHeight: digitHeight,
                                                                           digits: String(number).count))
        } ?? []
        if !remains.isEmpty {
            // Redraw it where it was: in line with the remains, as near the top edge as the
            // scanner cut it. The song's usual place, lower down, often runs into what sat
            // beside the original (a bar number, a clef, the system's bracket: sp26 pp. 65, 81).
            // The page's number is known to have been here, so only the number's own box must be
            // clear: no wide zone for an unread neighbor.
            let x0 = remains.map(\.x).min()! + 2, x1 = remains.map(\.maxX).max()! - 2
            let margin = max(3, 0.12 * digitHeight)
            var redraw = result
            redraw.outerX = side == .right ? x1 : x0
            redraw.baselineY = margin + digitHeight
            if let t = staffTop, redraw.baselineY > t - 0.5 * unit { return .failure(Failure(problem: .noRoom, drawing: redraw)) }
            guard let newBox = redraw.approximateBox else { return .failure(Failure(problem: .blocked, drawing: redraw)) }
            let pad = 0.2 * digitHeight
            let clear = PixelRect(x: newBox.x - pad, y: 0, width: newBox.width + 2 * pad, height: newBox.maxY + pad)
            let removedHere = remains.map { PixelRect(x: $0.x - 2, y: 0, width: $0.width + 4, height: $0.height + 2) } + whiteOuts
            if grid.hasInk(in: clear, except: removedHere) {
                return .failure(Failure(problem: .blocked, drawing: redraw))
            }
            return .success(redraw)
        }
        // Clear around the number: wide on its own line (an unread number beside it), less so
        // above and below (bar numbers and words often sit just under the margin).
        let wide = PixelRect(x: box.x - 3 * digitHeight, y: box.y - 0.15 * digitHeight,
                             width: box.width + 6 * digitHeight, height: box.height * 1.3)
        var tall = PixelRect(x: box.x - 0.35 * digitHeight, y: box.y - 0.4 * digitHeight,
                             width: box.width + 0.7 * digitHeight, height: box.height * 2.4)
        // The music below is expected: the zone stops a quarter of a staff space above it.
        if let top = g.staffTop(at: box.midX) { tall.height = max(box.maxY - tall.y, min(tall.height, top - 0.25 * unit - tall.y)) }
        let removed = whiteOuts.map { PixelRect(x: $0.x - 0.2 * $0.height - 2, y: $0.y - 0.2 * $0.height - 2,
                                                width: $0.width + 0.4 * $0.height + 4, height: $0.height * 1.4 + 4) }
            + (cutOff.map { [PixelRect(x: $0.x, y: 0, width: $0.width, height: min($0.height, 3 * Double(grid.cell)))] } ?? [])
            + remains.map { PixelRect(x: $0.x - 2, y: 0, width: $0.width + 4, height: $0.height + 2) }
        if grid.hasInk(in: wide, except: removed) || grid.hasInk(in: tall, except: removed) {
            return .failure(Failure(problem: .blocked, drawing: result))
        }
        return .success(result)
    }
}
