import Foundation

/// A horizontal run of pixels, `x0..<x1` on row `y`.
public struct PixelRun: Sendable, Codable, Equatable, Hashable {
    public var y: Int
    public var x0: Int
    public var x1: Int
    public init(y: Int, x0: Int, x1: Int) { self.y = y; self.x0 = x0; self.x1 = x1 }
}

/// A copy edge or scanner shadow along the page's edge, to be whited out (Feature E).
public struct EdgeArtifact: Sendable, Codable, Equatable, Hashable {
    public enum Kind: String, Sendable, Codable {
        /// A thin straight line (maybe dashed) running along an edge: the edge of the sheet that
        /// was copied.
        case line
        /// A gray or dark area reaching in from the page's edge: a scanner or copier shadow.
        case shadow
    }
    public enum Side: String, Sendable, Codable { case top, bottom, left, right }

    public var kind: Kind
    public var side: Side
    /// The pixels whited out, row by row, on the original page.
    public var runs: [PixelRun]
    /// The runs' bounding box.
    public var box: PixelRect

    public init(kind: Kind, side: Side, runs: [PixelRun]) {
        self.kind = kind
        self.side = side
        self.runs = runs
        let minX = runs.map(\.x0).min() ?? 0, maxX = runs.map(\.x1).max() ?? 0
        let minY = runs.map(\.y).min() ?? 0, maxY = runs.map(\.y).max() ?? -1
        box = PixelRect(x: Double(minX), y: Double(minY), width: Double(maxX - minX), height: Double(maxY - minY + 1))
    }
}

/// Finds copy edges and scanner shadows along a page's edges (Feature E).
///
/// Only the easy cases are taken, and anything in doubt is left alone, since a missed artifact
/// is erased by hand (Feature J) but a wrong removal loses music or a note. Everything found is
/// outside the music (the staves, with room for brackets and lyrics), and nothing that could be
/// writing is touched:
///
/// - **Lines**: thin, straight ink lines roughly parallel to the nearest edge and close to it,
///   at least an inch long in all (dashes in a row count together). Nothing else may lie
///   between the line and the edge, and nothing may run along the line (a row of lyric hyphens).
/// - **Shadows**: gray or dark areas touching the page's edge along at least half an inch,
///   reaching in no more than an inch, with no character-sized ink inside them.
public enum EdgeArtifacts {
    /// Tunables, in inches unless noted.
    public struct Parameters: Sendable, Equatable {
        /// Lines: the thickest allowed, and the shortest piece (dash) that counts.
        public var maxLineThickness = 0.12
        public var minDash = 0.08
        /// Lines: shortest total length, and the least of their span that must be ink.
        public var minLineLength = 1.0
        public var minLineCoverage = 0.5
        /// Lines: most slant from the edge's direction (degrees).
        public var maxSlantDegrees = 6.0
        /// Lines: furthest from the edge.
        public var maxLineDistance = 1.0
        /// Lines: half the width of the corridor along the line that must be clear of other ink,
        /// and how much other ink it may hold, as a fraction of the line's own.
        public var corridor = 0.08
        public var maxCorridorInk = 0.1
        /// Lines: how far past each end, in line with it, must be clear of other ink.
        public var endClearance = 0.3
        /// Bands (dark streaks near an edge, found like lines on the shadow mask): the thickest.
        public var maxBandThickness = 0.35
        /// Shadows: how much darker than the paper counts as shadow (gray levels), the least
        /// length along the edge, and the furthest reach into the page.
        public var shadowContrast = 40
        public var minShadowLength = 0.5
        public var maxShadowDepth = 1.0
        /// Room kept around the music, in staff spaces: beside the staves (brackets, braces) and
        /// above and below them (lyrics, dynamics, tempo marks).
        public var musicSide = 3.0
        public var musicAbove = 8.0
        /// Ink shapes smaller than this (pixels at 200 dpi) are specks and never block anything.
        public var speck = 30
        public init() {}
    }

    /// The page's resolution if not known: the short side taken as 8.5 inches (letter paper).
    public static func assumedDPI(width: Int, height: Int) -> Double { Double(min(width, height)) / 8.5 }

    /// The copy edges and shadows on `image`, the original page (before straightening).
    /// `analysis` is its staff analysis (`PageAnalyzer.analyze`), used to keep clear of the music.
    public static func find(_ image: Raster, analysis: PageAnalysis, dpi: Double? = nil,
                            parameters p: Parameters = Parameters(), trace: ((String) -> Void)? = nil) -> [EdgeArtifact] {
        let gray = image.grayscale()
        let w = gray.width, h = gray.height
        guard w > 50, h > 50 else { return [] }
        let dpi = dpi ?? assumedDPI(width: w, height: h)
        let paper = medianGray(gray)
        let inkThreshold = UInt8(min(max(Int(Binarizer.otsuThreshold(gray)), paper - 55), 215))
        let speck = max(8, Int(Double(p.speck) * (dpi / 200) * (dpi / 200)))
        // Pages without staves (title pages, text) are left exactly as they are: with no music
        // to keep clear of, a rule or a gray box near an edge could be taken for a copy edge.
        guard let music = musicBlock(analysis, parameters: p) else {
            trace?("no staves: edge marks are only removed on pages with music")
            return []
        }
        var ink = Components(gray: gray) { $0 <= inkThreshold }
        ink.splitFrames(around: music, dpi: dpi)

        var found = lines(ink, gray: gray, dpi: dpi, music: music, speck: speck, maxThickness: p.maxLineThickness,
                          kind: .line, fringeLimit: inkLimit(gray), parameters: p, trace: trace)
        let shadowLevel = UInt8(max(0, paper - p.shadowContrast))
        var shade = Components(gray: gray) { $0 < shadowLevel }
        shade.splitFrames(around: music, dpi: dpi)
        // Bands: the same rules as lines, on the shadow mask, for thick dark streaks and smudges
        // near an edge that don't touch it.
        let bands = lines(shade, gray: gray, dpi: dpi, music: music, speck: speck, maxThickness: p.maxBandThickness,
                          kind: .shadow, fringeLimit: UInt8(max(0, paper - p.shadowContrast / 2)), parameters: p, trace: trace)
        found = merged(found + bands)
        let touching = shadows(shade: shade, ink: ink, gray: gray, dpi: dpi, music: music, speck: speck, parameters: p, trace: trace)
        return merged(found + touching)
    }

    /// Whites out `artifacts` on `image` (the original page). Lines are filled with the paper
    /// around them, shadows with the page's paper. Returns whether any pixel changed.
    @discardableResult
    public static func whiteOut(_ artifacts: [EdgeArtifact], in image: inout Raster) -> Bool {
        guard !artifacts.isEmpty else { return false }
        let ch = image.channels
        let pagePaper = paperColor(of: image)
        var changed = false
        for artifact in artifacts {
            let color: [UInt8]
            switch artifact.kind {
            case .line: color = paperColor(around: artifact, in: image) ?? pagePaper
            case .shadow: color = pagePaper
            }
            for run in artifact.runs where run.y >= 0 && run.y < image.height {
                let x0 = max(0, run.x0), x1 = min(image.width, run.x1)
                guard x0 < x1 else { continue }
                for x in x0..<x1 {
                    let i = (run.y * image.width + x) * ch
                    for c in 0..<ch where image.data[i + c] != color[c] {
                        image.data[i + c] = color[c]
                        changed = true
                    }
                }
            }
        }
        return changed
    }

    // MARK: Lines

    /// A straight, thin ink component: one dash of a line, or all of it.
    struct Segment {
        var component: Int
        var horizontal: Bool
        /// Along the line (x for horizontal) and across it (y): position = c + k · along.
        var k: Double
        var c: Double
        var u0: Int
        var u1: Int
        var thickness: Double
        var length: Double { Double(u1 - u0) }
        func position(at u: Double) -> Double { c + k * u }
    }

    static func lines(_ ink: Components, gray: Raster, dpi: Double, music: PixelRect?, speck: Int, maxThickness inches: Double,
                      kind: EdgeArtifact.Kind, fringeLimit: UInt8, parameters p: Parameters,
                      trace: ((String) -> Void)? = nil) -> [EdgeArtifact] {
        let w = gray.width, h = gray.height
        let maxThickness = inches * dpi, minDash = p.minDash * dpi
        let maxSlope = tan(p.maxSlantDegrees * .pi / 180), maxDistance = p.maxLineDistance * dpi
        var segments: [Segment] = []
        for (id, box) in ink.boxes.enumerated() where ink.counts[id] >= 8 {
            let bw = box.x1 - box.x0, bh = box.y1 - box.y0
            let horizontal = bw >= bh
            guard Double(max(bw, bh)) >= minDash else { continue }
            let long = Double(max(bw, bh)) >= 0.5 * dpi
            func reject(_ why: String) {
                if long, let trace {
                    trace("\(kind == .line ? "ink" : "shade") piece at (\(inchText(box.x0, dpi)), \(inchText(box.y0, dpi))) "
                          + "\(inchText(bw, dpi)) × \(inchText(bh, dpi)) in: \(why)")
                }
            }
            if let music, intersects(box, music) { reject("in the music"); continue }
            // Thickness across the line and center line, one sample per step along it.
            var centers: [(u: Double, v: Double)] = [], widths: [Int] = []
            let (uRange, vRange) = horizontal ? (box.x0..<box.x1, box.y0..<box.y1) : (box.y0..<box.y1, box.x0..<box.x1)
            for u in uRange {
                var n = 0, sum = 0
                for v in vRange {
                    let (x, y) = horizontal ? (u, v) : (v, u)
                    if ink.labels[y * w + x] == Int32(id) { n += 1; sum += v }
                }
                guard n > 0 else { continue }
                widths.append(n)
                centers.append((Double(u), Double(sum) / Double(n)))
            }
            guard centers.count >= 4 else { continue }
            widths.sort()
            let thickness = Double(widths[widths.count * 9 / 10]), median = Double(widths[widths.count / 2])
            guard thickness <= maxThickness, Double(centers.count) >= 4 * thickness else {
                reject(String(format: "too thick (%.0f px)", thickness)); continue
            }
            // Even: no hook or tick anywhere along it (a pedal mark's ends, a bracket's corners).
            guard Double(widths.last!) <= max(3 * median, median + 0.03 * dpi) else {
                reject("uneven (\(widths.last!) px against \(Int(median)))"); continue
            }
            guard let (k, c) = fitLine(centers), abs(k) <= maxSlope else { reject("slanted"); continue }
            // Straight: no part bends away from the line (slurs, ties, hairpins).
            let residuals = centers.map { abs($0.v - (c + k * $0.u)) }.sorted()
            guard residuals[residuals.count * 95 / 100] <= max(thickness, 0.02 * dpi) else { reject("not straight"); continue }
            let seg = Segment(component: id, horizontal: horizontal, k: k, c: c,
                              u0: horizontal ? box.x0 : box.y0, u1: horizontal ? box.x1 : box.y1, thickness: thickness)
            // Near the edge it runs along.
            let mid = seg.position(at: Double(seg.u0 + seg.u1) / 2)
            let across = Double(horizontal ? h : w)
            guard min(mid, across - mid) <= maxDistance else { reject("far from the edge"); continue }
            segments.append(seg)
        }

        // Dashes in a row form one line. Two pieces belong together when they run the same way and
        // one carries on where the other leaves off: in line with it, or after a small sideways jog
        // (a copy edge that shifted on the copier), measured where they meet.
        segments.sort { $0.length > $1.length }
        let lineComponents = Set(segments.map(\.component))
        var parent = Array(segments.indices)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        for i in segments.indices {
            for j in segments.indices where j > i && continues(segments[i], segments[j], dpi: dpi) {
                parent[root(j)] = root(i)
            }
        }
        var byRoot: [Int: [Segment]] = [:]
        for i in segments.indices { byRoot[root(i), default: []].append(segments[i]) }
        // Longest piece first: it sets the line's direction.
        let groups = byRoot.values.map { $0.sorted { $0.length > $1.length } }.sorted { $0[0].u0 < $1[0].u0 }

        func judge(_ group: [Segment]) -> EdgeArtifact? {
            let seed = group[0]
            let total = group.reduce(0) { $0 + $1.length }
            let u0 = group.map(\.u0).min()!, u1 = group.map(\.u1).max()!
            func reject(_ why: String) {
                guard let trace, total >= 0.5 * dpi else { return }
                trace("\(kind == .line ? "line" : "band") \(seed.horizontal ? "across" : "down") "
                      + "\(inchText(u0, dpi))–\(inchText(u1, dpi)) in, \(group.count) pieces, \(inchText(total, dpi)) in of ink: \(why)")
            }
            guard total >= p.minLineLength * dpi, total >= p.minLineCoverage * Double(u1 - u0) else {
                reject("too short or sparse"); return nil
            }
            var members = Set(group.map(\.component))
            let thickness = group.map(\.thickness).max()!
            let track = Track(group)
            let mid = track.position(at: Double(u0 + u1) / 2)
            let across = Double(seed.horizontal ? h : w)
            let side: EdgeArtifact.Side = seed.horizontal ? (mid < across / 2 ? .top : .bottom)
                                                          : (mid < across / 2 ? .left : .right)
            // Clear along the line: nothing else in a corridor around it. Thin pieces lying along
            // the line inside the corridor are more of it (bits too short, faint or ragged to be
            // dashes of their own); anything else there is other ink.
            let half = p.corridor * dpi + thickness / 2
            var inCorridor: [Int: Int] = [:]
            var own = 0
            for u in u0..<u1 {
                let center = track.position(at: Double(u))
                let vLow = max(0, Int((center - half).rounded(.down))), vHigh = min(Int(across) - 1, Int((center + half).rounded(.up)))
                guard vLow <= vHigh else { continue }
                for v in vLow...vHigh {
                    let (x, y) = seed.horizontal ? (u, v) : (v, u)
                    let label = ink.labels[y * w + x]
                    guard label >= 0 else { continue }
                    if members.contains(Int(label)) { own += 1 } else if ink.counts[Int(label)] >= speck { inCorridor[Int(label), default: 0] += 1 }
                }
            }
            var other = 0
            var others: [(id: Int, n: Int)] = []
            for (id, n) in inCorridor {
                if liesAlong(track, component: id, ink: ink, inCorridor: n, maxThickness: maxThickness, thickness: thickness, dpi: dpi) {
                    members.insert(id); own += n
                } else {
                    other += n; others.append((id, n))
                }
            }
            guard own > 0, Double(other) <= p.maxCorridorInk * Double(own) else {
                let worst = others.sorted { $0.n > $1.n }.prefix(4).map { id, n in
                    let b = ink.boxes[id]
                    return "\(n) px at (\(inchText(b.x0, dpi)), \(inchText(b.y0, dpi))) \(inchText(b.x1 - b.x0, dpi)) × \(inchText(b.y1 - b.y0, dpi)) in"
                }
                reject("other ink along it (\(other) px against \(own); \(worst.joined(separator: "; ")))"); return nil
            }
            // Nothing carries on past its ends, in line with it: a pedal mark's "Ped." or its
            // dashes inside the music, a row of hyphens. Other line pieces (a frame's corner) may.
            let reach = Int((p.endClearance * dpi).rounded())
            // Ragged bits of the line itself just past its ends are more of it.
            let past = inkPastEnds(of: track, from: u0, to: u1, reach: reach, half: half, ink: ink,
                                   allowed: lineComponents.union(members), speck: speck, width: w, height: h)
            for (id, n) in past {
                guard liesAlong(track, component: id, ink: ink, inCorridor: n, maxThickness: maxThickness,
                                thickness: thickness, dpi: dpi) else { reject("ink past its ends"); return nil }
                members.insert(id)
            }
            // Outermost: no other ink between the line and the edge.
            if hasInk(beyond: track, side: side, from: u0, to: u1, thickness: thickness, ink: ink, members: members,
                      speck: speck, width: w, height: h) { reject("ink between it and the edge"); return nil }
            // The pixels: the members' ink, widened to take its soft edges.
            let pad = max(2, Int((0.012 * dpi).rounded()))
            let runs = paintedRuns(of: members, in: ink, pad: pad, gray: gray, limit: fringeLimit)
            guard !runs.isEmpty else { return nil }
            return EdgeArtifact(kind: kind, side: side, runs: runs)
        }

        var found: [EdgeArtifact] = []
        for group in groups {
            if let artifact = judge(group) { found.append(artifact); continue }
            // A joined line that fails as a whole (too sparse, or reaching other ink) may still
            // have parts that pass: its pieces grouped as before joining, in line with the longest.
            let parts = straightGroups(group, dpi: dpi)
            guard parts.count > 1 else { continue }
            for part in parts { if let artifact = judge(part) { found.append(artifact) } }
        }
        return found
    }

    /// Pieces in line with the longest piece of their group (within 1.5°, and in line at their
    /// middle), longest first: dashes of one straight line.
    static func straightGroups(_ segments: [Segment], dpi: Double) -> [[Segment]] {
        var groups: [[Segment]] = []
        for seg in segments.sorted(by: { $0.length > $1.length }) {
            let mid = Double(seg.u0 + seg.u1) / 2
            if let g = groups.firstIndex(where: { group in
                let seed = group[0]
                return seed.horizontal == seg.horizontal && abs(seed.k - seg.k) <= tan(1.5 * .pi / 180)
                    && abs(seed.position(at: mid) - seg.position(at: mid)) <= max(0.04 * dpi, 2 * seed.thickness)
            }) {
                groups[g].append(seg)
            } else {
                groups.append([seg])
            }
        }
        return groups
    }

    /// A line made of pieces, possibly with small sideways jogs between them: across-position at
    /// each point along it, from the piece there, between pieces straight from one to the next,
    /// and past the ends along the end piece.
    struct Track {
        var horizontal: Bool
        /// Sorted along the line.
        var pieces: [Segment]

        init(_ group: [Segment]) {
            horizontal = group[0].horizontal
            pieces = group.sorted { $0.u0 < $1.u0 }
        }

        func position(at u: Double) -> Double {
            var best: Segment?
            for piece in pieces where Double(piece.u0) <= u && u <= Double(piece.u1) {
                if best == nil || piece.length > best!.length { best = piece }
            }
            if let best { return best.position(at: u) }
            guard let next = pieces.firstIndex(where: { Double($0.u0) > u }) else {
                let last = pieces.max { $0.u1 < $1.u1 }!
                return last.position(at: u)
            }
            let after = pieces[next]
            guard let before = pieces[..<next].max(by: { $0.u1 < $1.u1 }) else { return after.position(at: u) }
            let a = Double(before.u1), b = Double(after.u0)
            guard b > a else { return after.position(at: u) }
            let t = (u - a) / (b - a)
            return before.position(at: a) * (1 - t) + after.position(at: b) * t
        }
    }

    /// Whether `b` carries on `a`'s line: the same way (within 1.5°; 3° for pieces that touch or
    /// nearly do, as a short piece's slope is rough and copy edges wander), and where they meet (or
    /// halfway across the gap between them) no further apart sideways than a small jog.
    static func continues(_ a: Segment, _ b: Segment, dpi: Double) -> Bool {
        let lo = max(a.u0, b.u0), hi = min(a.u1, b.u1)
        let maxAngle = Double(lo - hi) <= 0.1 * dpi ? 3.0 : 1.5
        guard a.horizontal == b.horizontal, abs(a.k - b.k) <= tan(maxAngle * .pi / 180) else { return false }
        let meet = Double(lo + hi) / 2   // overlap middle, or gap middle
        let tolerance = max(0.04 * dpi, 2 * max(a.thickness, b.thickness))
        return abs(a.position(at: meet) - b.position(at: meet)) <= tolerance
    }

    /// Whether component `id` is a thin piece of the track itself: no thicker than a line, longer
    /// along the line than across it, (nearly) all of it inside the corridor, and centered on the
    /// line (a stroke beside it, such as a handwritten "1", is not).
    static func liesAlong(_ track: Track, component id: Int, ink: Components, inCorridor: Int, maxThickness: Double,
                          thickness: Double, dpi: Double) -> Bool {
        let b = ink.boxes[id]
        let along = Double(track.horizontal ? b.x1 - b.x0 : b.y1 - b.y0)
        let acrossExtent = Double(track.horizontal ? b.y1 - b.y0 : b.x1 - b.x0)
        guard acrossExtent <= maxThickness, along >= 2 * acrossExtent,
              Double(inCorridor) >= 0.9 * Double(ink.counts[id]) else { return false }
        let middle = Double(track.horizontal ? b.x0 + b.x1 : b.y0 + b.y1) / 2
        let center = Double(track.horizontal ? b.y0 + b.y1 : b.x0 + b.x1) / 2
        return abs(center - track.position(at: middle)) <= max(thickness, 0.03 * dpi)
    }

    /// Ink (not specks, not `allowed`) within `reach` past either end of the line, within `half`
    /// of it: how many of each component's pixels lie there.
    static func inkPastEnds(of seed: Track, from u0: Int, to u1: Int, reach: Int, half: Double, ink: Components,
                            allowed: Set<Int>, speck: Int, width w: Int, height h: Int) -> [Int: Int] {
        let along = seed.horizontal ? w : h, across = seed.horizontal ? h : w
        var found: [Int: Int] = [:]
        for u in Array(max(0, u0 - reach)..<u0) + Array(u1..<min(along, u1 + reach)) {
            let center = seed.position(at: Double(u))
            let vLow = max(0, Int((center - half).rounded(.down))), vHigh = min(across - 1, Int((center + half).rounded(.up)))
            guard vLow <= vHigh else { continue }
            for v in vLow...vHigh {
                let (x, y) = seed.horizontal ? (u, v) : (v, u)
                let label = ink.labels[y * w + x]
                if label >= 0, !allowed.contains(Int(label)), ink.counts[Int(label)] >= speck { found[Int(label), default: 0] += 1 }
            }
        }
        return found
    }

    /// Whether ink (not specks, not `members`) lies between the line and its edge, across its span.
    static func hasInk(beyond seed: Track, side: EdgeArtifact.Side, from u0: Int, to u1: Int, thickness: Double,
                       ink: Components, members: Set<Int>, speck: Int, width w: Int, height h: Int) -> Bool {
        for u in u0..<u1 {
            let center = seed.position(at: Double(u))
            let range: ClosedRange<Int>
            switch side {
            case .top, .left:
                let end = Int((center - thickness / 2 - 1).rounded(.down))
                guard end >= 0 else { continue }
                range = 0...end
            case .bottom, .right:
                let start = Int((center + thickness / 2 + 1).rounded(.up))
                let limit = (side == .bottom ? h : w) - 1
                guard start <= limit else { continue }
                range = start...limit
            }
            for v in range {
                let (x, y) = seed.horizontal ? (u, v) : (v, u)
                let label = ink.labels[y * w + x]
                if label >= 0, !members.contains(Int(label)), ink.counts[Int(label)] >= speck { return true }
            }
        }
        return false
    }

    // MARK: Shadows

    static func shadows(shade: Components, ink: Components, gray: Raster, dpi: Double, music: PixelRect?, speck: Int,
                        parameters p: Parameters, trace: ((String) -> Void)? = nil) -> [EdgeArtifact] {
        let w = shade.width, h = shade.height
        let strip = max(2, Int((0.015 * dpi).rounded()))
        let minLength = p.minShadowLength * dpi, maxDepth = p.maxShadowDepth * dpi
        // Components reaching the edge strip, and how far along each edge they touch it.
        var touching: [Int: [EdgeArtifact.Side: Int]] = [:]
        func note(_ x: Int, _ y: Int, _ side: EdgeArtifact.Side) {
            let label = shade.labels[y * w + x]
            guard label >= 0 else { return }
            touching[Int(label), default: [:]][side, default: 0] += 1
        }
        for x in 0..<w {
            var top = false, bottom = false
            for d in 0..<strip {
                if shade.labels[d * w + x] >= 0, !top { note(x, d, .top); top = true }
                if shade.labels[(h - 1 - d) * w + x] >= 0, !bottom { note(x, h - 1 - d, .bottom); bottom = true }
            }
        }
        for y in 0..<h {
            var left = false, right = false
            for d in 0..<strip {
                if shade.labels[y * w + d] >= 0, !left { note(d, y, .left); left = true }
                if shade.labels[y * w + w - 1 - d] >= 0, !right { note(w - 1 - d, y, .right); right = true }
            }
        }
        var found: [EdgeArtifact] = []
        for (id, sides) in touching {
            guard let (side, along) = sides.max(by: { $0.value < $1.value }) else { continue }
            let box = shade.boxes[id]
            func reject(_ why: String) {
                guard let trace, Double(along) >= 0.2 * dpi else { return }
                trace("shadow \(side.rawValue) at (\(inchText(box.x0, dpi)), \(inchText(box.y0, dpi))) "
                      + "\(inchText(box.x1 - box.x0, dpi)) × \(inchText(box.y1 - box.y0, dpi)) in, "
                      + "\(inchText(along, dpi)) in along the edge: \(why)")
            }
            guard Double(along) >= minLength else { reject("too short along the edge"); continue }
            if let music, intersects(box, music) { reject("reaches the music"); continue }
            let depth: Int
            switch side {
            case .top: depth = box.y1
            case .bottom: depth = h - box.y0
            case .left: depth = box.x1
            case .right: depth = w - box.x0
            }
            guard Double(depth) <= maxDepth else { reject("reaches too far in"); continue }
            // Nothing character-sized inside: ink shapes within the shadow, away from the edge,
            // the size of a letter or a note.
            if containsCharacters(shade: id, in: shade, ink: ink, side: side, strip: strip, dpi: dpi, speck: speck)
                || containsDarkerWriting(shade: id, in: shade, gray: gray, strip: strip, dpi: dpi, speck: speck) {
                reject("holds writing"); continue
            }
            let pad = max(2, Int((0.02 * dpi).rounded()))
            let runs = paintedRuns(of: [id], in: shade, pad: pad, gray: nil, limit: 255)
            guard !runs.isEmpty else { continue }
            found.append(EdgeArtifact(kind: .shadow, side: side, runs: runs))
        }
        return found
    }

    /// Whether the shadow `id` holds an ink shape that looks like writing: wholly inside the
    /// shadow, clear of the edge strip, a letter's size (0.04–0.5 in) and not a long thin line.
    static func containsCharacters(shade id: Int, in shade: Components, ink: Components, side: EdgeArtifact.Side,
                                   strip: Int, dpi: Double, speck: Int) -> Bool {
        let box = shade.boxes[id], w = shade.width, h = shade.height
        var checked = Set<Int32>()
        for y in box.y0..<box.y1 {
            for x in box.x0..<box.x1 where shade.labels[y * w + x] == Int32(id) {
                let label = ink.labels[y * w + x]
                guard label >= 0, checked.insert(label).inserted else { continue }
                let b = ink.boxes[Int(label)]
                guard ink.counts[Int(label)] >= speck else { continue }
                let touchesEdge = b.x0 < strip || b.y0 < strip || b.x1 > w - strip || b.y1 > h - strip
                if touchesEdge { continue }
                let bw = Double(b.x1 - b.x0), bh = Double(b.y1 - b.y0)
                let big = max(bw, bh), small = min(bw, bh)
                if big >= 0.04 * dpi, big <= 0.5 * dpi, small >= 0.2 * big { return true }
            }
        }
        return false
    }

    /// Whether the shadow `id` holds shapes clearly darker than the shadow itself (writing on a
    /// gray shadow merges with it into one ink shape): letter-sized, clear of the edge strip.
    static func containsDarkerWriting(shade id: Int, in shade: Components, gray: Raster, strip: Int, dpi: Double,
                                      speck: Int) -> Bool {
        let box = shade.boxes[id], w = shade.width, h = shade.height
        let bw = box.x1 - box.x0, bh = box.y1 - box.y0
        var levels = [Int](repeating: 0, count: 256), n = 0
        for y in box.y0..<box.y1 {
            for x in box.x0..<box.x1 where shade.labels[y * w + x] == Int32(id) { levels[Int(gray.data[y * w + x])] += 1; n += 1 }
        }
        var seen = 0, median = 0
        for v in 0..<256 { seen += levels[v]; if seen * 2 >= n { median = v; break } }
        let dark = median - 50
        guard dark > 0 else { return false }
        // Dark shapes within the shadow, flood-filled inside its box.
        var visited = [Bool](repeating: false, count: bw * bh)
        func isDark(_ x: Int, _ y: Int) -> Bool {
            shade.labels[y * w + x] == Int32(id) && Int(gray.data[y * w + x]) < dark
        }
        var stack: [(Int, Int)] = []
        for y0 in box.y0..<box.y1 {
            for x0 in box.x0..<box.x1 where !visited[(y0 - box.y0) * bw + x0 - box.x0] && isDark(x0, y0) {
                visited[(y0 - box.y0) * bw + x0 - box.x0] = true
                stack = [(x0, y0)]
                var minX = x0, maxX = x0, minY = y0, maxY = y0, count = 0
                while let (x, y) = stack.popLast() {
                    count += 1
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                    for ny in max(box.y0, y - 1)...min(box.y1 - 1, y + 1) {
                        for nx in max(box.x0, x - 1)...min(box.x1 - 1, x + 1) {
                            let k = (ny - box.y0) * bw + nx - box.x0
                            if !visited[k] && isDark(nx, ny) { visited[k] = true; stack.append((nx, ny)) }
                        }
                    }
                }
                guard count >= speck else { continue }
                if minX < strip || minY < strip || maxX >= w - strip || maxY >= h - strip { continue }
                let sw = Double(maxX - minX + 1), sh = Double(maxY - minY + 1)
                let big = max(sw, sh), small = min(sw, sh)
                if big >= 0.04 * dpi, big <= 0.5 * dpi, small >= 0.2 * big { return true }
            }
        }
        return false
    }

    // MARK: Helpers

    /// `pixels` in inches, to two places, for traces.
    static func inchText(_ pixels: Int, _ dpi: Double) -> String { inchText(Double(pixels), dpi) }
    static func inchText(_ pixels: Double, _ dpi: Double) -> String { String(format: "%.2f", pixels / dpi) }

    /// Connected components (8-connected) of the pixels passing `isOn`.
    struct Components {
        struct Box { var x0: Int; var y0: Int; var x1: Int; var y1: Int }

        /// Splits frames and corners into their straight arms. Lines along two or more edges that
        /// meet (a copy's corner or its whole frame) are one component whose box covers the music,
        /// so it is never taken for a line. A component at least 1 in each way whose box overlaps
        /// `music` but none of whose pixels are in it is split: each pixel goes to the horizontal
        /// or the vertical arm, by the longer of its row and column runs, and each arm's connected
        /// pieces become components of their own (the original keeps no pixels). The arms then
        /// pass or fail as lines like any other piece.
        mutating func splitFrames(around music: PixelRect?, dpi: Double) {
            guard let music else { return }
            let w = width, h = height
            let mx0 = Int(music.x), my0 = Int(music.y)
            let mx1 = Int(music.x + music.width), my1 = Int(music.y + music.height)
            let minSize = Int(dpi)
            var candidates = Set<Int32>()
            for (id, b) in boxes.enumerated()
            where b.x1 - b.x0 >= minSize && b.y1 - b.y0 >= minSize && b.x0 < mx1 && mx0 < b.x1 && b.y0 < my1 && my0 < b.y1 {
                candidates.insert(Int32(id))
            }
            guard !candidates.isEmpty else { return }
            // Any pixel in the music: not a frame.
            for y in max(0, my0)..<min(h, my1) {
                for x in max(0, mx0)..<min(w, mx1) where candidates.contains(labels[y * w + x]) {
                    candidates.remove(labels[y * w + x])
                    if candidates.isEmpty { return }
                }
            }
            // Row and column run lengths of the candidates' pixels.
            var hRun = [Int32](repeating: 0, count: w * h), vRun = [Int32](repeating: 0, count: w * h)
            for y in 0..<h {
                var x = 0
                while x < w {
                    let label = labels[y * w + x]
                    guard candidates.contains(label) else { x += 1; continue }
                    var end = x
                    while end < w, labels[y * w + end] == label { end += 1 }
                    for i in x..<end { hRun[y * w + i] = Int32(end - x) }
                    x = end
                }
            }
            for x in 0..<w {
                var y = 0
                while y < h {
                    let label = labels[y * w + x]
                    guard candidates.contains(label) else { y += 1; continue }
                    var end = y
                    while end < h, labels[end * w + x] == label { end += 1 }
                    for i in y..<end { vRun[i * w + x] = Int32(end - y) }
                    y = end
                }
            }
            // Relabel each arm's connected pieces.
            var split = [Int32](repeating: -1, count: w * h)
            var stack: [Int] = []
            for start in 0..<(w * h) where candidates.contains(labels[start]) && split[start] < 0 {
                let id = Int32(boxes.count)
                let original = labels[start], vertical = vRun[start] > hRun[start]
                split[start] = id
                stack.append(start)
                var box = Box(x0: start % w, y0: start / w, x1: start % w + 1, y1: start / w + 1), n = 0
                while let i = stack.popLast() {
                    n += 1
                    let x = i % w, y = i / w
                    box.x0 = min(box.x0, x); box.x1 = max(box.x1, x + 1)
                    box.y0 = min(box.y0, y); box.y1 = max(box.y1, y + 1)
                    for ny in max(0, y - 1)...min(h - 1, y + 1) {
                        for nx in max(0, x - 1)...min(w - 1, x + 1) {
                            let j = ny * w + nx
                            if labels[j] == original, split[j] < 0, (vRun[j] > hRun[j]) == vertical {
                                split[j] = id; stack.append(j)
                            }
                        }
                    }
                }
                boxes.append(box)
                counts.append(n)
            }
            for i in 0..<(w * h) where split[i] >= 0 { labels[i] = split[i] }
            for id in candidates { counts[Int(id)] = 0 }
        }
        let width: Int
        let height: Int
        /// Component of each pixel, or -1.
        var labels: [Int32]
        var boxes: [Box] = []
        var counts: [Int] = []

        init(gray: Raster, isOn: (UInt8) -> Bool) {
            width = gray.width
            height = gray.height
            let w = width, h = height
            labels = [Int32](repeating: -1, count: w * h)
            var on = [Bool](repeating: false, count: w * h)
            for i in 0..<(w * h) where isOn(gray.data[i]) { on[i] = true }
            var stack: [Int] = []
            for start in 0..<(w * h) where on[start] && labels[start] < 0 {
                let id = Int32(boxes.count)
                labels[start] = id
                stack.append(start)
                var box = Box(x0: start % w, y0: start / w, x1: start % w + 1, y1: start / w + 1), n = 0
                while let i = stack.popLast() {
                    n += 1
                    let x = i % w, y = i / w
                    box.x0 = min(box.x0, x); box.x1 = max(box.x1, x + 1)
                    box.y0 = min(box.y0, y); box.y1 = max(box.y1, y + 1)
                    for ny in max(0, y - 1)...min(h - 1, y + 1) {
                        for nx in max(0, x - 1)...min(w - 1, x + 1) {
                            let j = ny * w + nx
                            if on[j] && labels[j] < 0 { labels[j] = id; stack.append(j) }
                        }
                    }
                }
                boxes.append(box)
                counts.append(n)
            }
        }
    }

    /// The rows of `members`' pixels, widened by `pad` and by the lighter fringe next to them
    /// (pixels darker than `limit` adjoining the widened shape, within `pad` more).
    static func paintedRuns(of members: Set<Int>, in comps: Components, pad: Int, gray: Raster?, limit: UInt8) -> [PixelRun] {
        let w = comps.width, h = comps.height
        var x0 = w, y0 = h, x1 = 0, y1 = 0
        for m in members {
            let b = comps.boxes[m]
            x0 = min(x0, b.x0); y0 = min(y0, b.y0); x1 = max(x1, b.x1); y1 = max(y1, b.y1)
        }
        let reach = gray == nil ? pad : 2 * pad
        x0 = max(0, x0 - reach); y0 = max(0, y0 - reach); x1 = min(w, x1 + reach); y1 = min(h, y1 + reach)
        let bw = x1 - x0, bh = y1 - y0
        guard bw > 0, bh > 0 else { return [] }
        var mask = [Bool](repeating: false, count: bw * bh)
        for y in y0..<y1 {
            for x in x0..<x1 {
                let label = comps.labels[y * w + x]
                if label >= 0, members.contains(Int(label)) { mask[(y - y0) * bw + (x - x0)] = true }
            }
        }
        mask = dilate(mask, bw, bh, by: pad)
        if let gray {
            // The line's lighter fringe, beyond the pad, still darker than `limit`.
            var grown = mask
            let fringe = dilate(mask, bw, bh, by: pad)
            for y in 0..<bh {
                for x in 0..<bw where fringe[y * bw + x] && !mask[y * bw + x]
                    && gray.data[(y + y0) * w + x + x0] < limit {
                    grown[y * bw + x] = true
                }
            }
            mask = grown
        }
        var runs: [PixelRun] = []
        for y in 0..<bh {
            var x = 0
            while x < bw {
                guard mask[y * bw + x] else { x += 1; continue }
                let start = x
                while x < bw, mask[y * bw + x] { x += 1 }
                runs.append(PixelRun(y: y + y0, x0: start + x0, x1: x + x0))
            }
        }
        return runs
    }

    /// Square dilation by `r` pixels (separable).
    static func dilate(_ mask: [Bool], _ w: Int, _ h: Int, by r: Int) -> [Bool] {
        guard r > 0 else { return mask }
        var rowsDone = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            var last = -10 * r - 10
            for x in 0..<w { if mask[y * w + x] { last = x }; if x - last <= r { rowsDone[y * w + x] = true } }
            last = Int.max / 2
            for x in stride(from: w - 1, through: 0, by: -1) { if mask[y * w + x] { last = x }; if last - x <= r { rowsDone[y * w + x] = true } }
        }
        var out = [Bool](repeating: false, count: w * h)
        for x in 0..<w {
            var last = -10 * r - 10
            for y in 0..<h { if rowsDone[y * w + x] { last = y }; if y - last <= r { out[y * w + x] = true } }
            last = Int.max / 2
            for y in stride(from: h - 1, through: 0, by: -1) { if rowsDone[y * w + x] { last = y }; if last - y <= r { out[y * w + x] = true } }
        }
        return out
    }

    /// Gray level below which a pixel next to a line counts as its soft edge: halfway between
    /// the ink threshold and the paper.
    static func inkLimit(_ gray: Raster) -> UInt8 {
        let paper = medianGray(gray)
        let t = min(max(Int(Binarizer.otsuThreshold(gray)), paper - 55), 215)
        return UInt8((t + paper) / 2)
    }

    /// The area kept clear of: the staves' extent, with room for brackets beside them and for
    /// lyrics and marks above and below. Nil on a page without staves.
    public static func musicBlock(_ analysis: PageAnalysis, parameters p: Parameters) -> PixelRect? {
        guard let metrics = analysis.metrics, !analysis.fits.isEmpty else { return nil }
        let s = Double(metrics.staffSpace)
        var minX = Double.infinity, maxX = -Double.infinity, minY = Double.infinity, maxY = -Double.infinity
        for fit in analysis.fits {
            minX = min(minX, fit.xMin); maxX = max(maxX, fit.xMax)
            for x in [fit.xMin, (fit.xMin + fit.xMax) / 2, fit.xMax] {
                minY = min(minY, fit.y(line: 0, at: x))
                maxY = max(maxY, fit.y(line: fit.offsets.count - 1, at: x))
            }
        }
        let side = p.musicSide * s, above = p.musicAbove * s
        return PixelRect(x: minX - side, y: minY - above, width: maxX - minX + 2 * side, height: maxY - minY + 2 * above)
    }

    /// One artifact per thing: finds on the same side whose boxes overlap (a line, the band
    /// around it, the shadow it ends in) are joined; a line in it makes the whole a line.
    static func merged(_ artifacts: [EdgeArtifact]) -> [EdgeArtifact] {
        var out: [EdgeArtifact] = []
        for a in artifacts {
            var a = a
            while let i = out.firstIndex(where: { $0.side == a.side && overlaps($0.box, a.box, pad: 4) }) {
                let b = out.remove(at: i)
                let runs = Set(a.runs + b.runs).sorted { ($0.y, $0.x0, $0.x1) < ($1.y, $1.x0, $1.x1) }
                a = EdgeArtifact(kind: a.kind == .line || b.kind == .line ? .line : .shadow, side: a.side, runs: runs)
            }
            out.append(a)
        }
        return out.sorted { ($0.box.y, $0.box.x) < ($1.box.y, $1.box.x) }
    }

    static func overlaps(_ a: PixelRect, _ b: PixelRect, pad: Double) -> Bool {
        a.x - pad < b.maxX && b.x - pad < a.maxX && a.y - pad < b.maxY && b.y - pad < a.maxY
    }

    static func intersects(_ b: Components.Box, _ r: PixelRect) -> Bool {
        Double(b.x1) > r.x && Double(b.x0) < r.maxX && Double(b.y1) > r.y && Double(b.y0) < r.maxY
    }

    /// Least-squares line v = c + k·u.
    static func fitLine(_ points: [(u: Double, v: Double)]) -> (k: Double, c: Double)? {
        let n = Double(points.count)
        guard n >= 2 else { return nil }
        let mu = points.reduce(0) { $0 + $1.u } / n, mv = points.reduce(0) { $0 + $1.v } / n
        var suu = 0.0, suv = 0.0
        for p in points { suu += (p.u - mu) * (p.u - mu); suv += (p.u - mu) * (p.v - mv) }
        guard suu > 0 else { return nil }
        let k = suv / suu
        return (k, mv - k * mu)
    }

    static func medianGray(_ gray: Raster) -> Int {
        var hist = [Int](repeating: 0, count: 256)
        for v in gray.data { hist[Int(v)] += 1 }
        var seen = 0
        for v in 0..<256 { seen += hist[v]; if seen * 2 >= gray.data.count { return v } }
        return 255
    }

    /// The page's paper color: per channel, the median of the pixels at least as light as the
    /// page's median gray.
    public static func paperColor(of image: Raster) -> [UInt8] {
        let ch = image.channels
        var hists = [[Int]](repeating: [Int](repeating: 0, count: 256), count: ch)
        let gray = image.grayscale()
        let median = medianGray(gray)
        var n = 0
        for i in 0..<(image.width * image.height) where Int(gray.data[i]) >= median {
            n += 1
            for c in 0..<ch { hists[c][Int(image.data[i * ch + c])] += 1 }
        }
        return hists.map { hist in
            var seen = 0
            for v in 0..<256 { seen += hist[v]; if seen * 2 >= n { return UInt8(v) } }
            return 255
        }
    }

    /// The paper next to a line: per channel, the lighter quarter's edge (75th percentile) of
    /// a band just outside its pixels. Nil if there is no such band.
    static func paperColor(around artifact: EdgeArtifact, in image: Raster) -> [UInt8]? {
        let ch = image.channels, gap = 3
        var samples = [[UInt8]](repeating: [], count: ch)
        let horizontal = artifact.box.width >= artifact.box.height
        func sample(_ x: Int, _ y: Int) {
            guard x >= 0, y >= 0, x < image.width, y < image.height else { return }
            for c in 0..<ch { samples[c].append(image.data[(y * image.width + x) * ch + c]) }
        }
        if horizontal {
            // Above and below each column's run.
            var top: [Int: Int] = [:], bottom: [Int: Int] = [:]
            for r in artifact.runs {
                for x in stride(from: r.x0, to: r.x1, by: 4) {
                    top[x] = min(top[x] ?? r.y, r.y); bottom[x] = max(bottom[x] ?? r.y, r.y)
                }
            }
            for (x, y) in top { sample(x, y - gap) }
            for (x, y) in bottom { sample(x, y + gap) }
        } else {
            for r in artifact.runs where r.y % 4 == 0 {
                sample(r.x0 - gap, r.y)
                sample(r.x1 - 1 + gap, r.y)
            }
        }
        guard samples[0].count >= 8 else { return nil }
        return samples.map { s in
            let sorted = s.sorted()
            return sorted[sorted.count * 3 / 4]
        }
    }
}
