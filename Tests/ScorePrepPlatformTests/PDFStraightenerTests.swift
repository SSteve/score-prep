#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import ScorePrepCore
@testable import ScorePrepPlatform

/// End-to-end tests of PDF in → PDF out, on a PDF built in the test and (when the Git LFS
/// files are present) on a real scan.
@Suite struct PDFStraightenerTests {
    static let synthetic = SyntheticPage()

    /// Builds a 4-page PDF like a scanner's: (1) a tilted color JPEG page, (2) a blank JPEG
    /// page, (3) a tilted 1-bit page, (4) a page with vector content only.
    static func makeFixture(at url: URL) throws {
        let w = synthetic.width, h = synthetic.height
        var media = CGRect(x: 0, y: 0, width: Double(w) * 72 / 150, height: Double(h) * 72 / 150)
        let ctx = try #require(CGContext(url as CFURL, mediaBox: &media, nil))
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))

        func jpegImage(_ raster: Raster) throws -> CGImage {
            let rgb = raster.rgb()
            let image = try #require(CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: w * 3, space: srgb,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: CGDataProvider(data: Data(rgb.data) as CFData)!, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent))
            let data = NSMutableData()
            let dest = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            #expect(CGImageDestinationFinalize(dest))
            let source = try #require(CGImageSourceCreateWithData(data, nil))
            return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        }

        // 1: tilted music, color JPEG.
        ctx.beginPDFPage(nil)
        ctx.draw(try jpegImage(synthetic.render(.init(rotationDegrees: 0.8))), in: media)
        ctx.endPDFPage()
        // 2: blank page (a text-only page behaves the same: no staves, so unchanged).
        ctx.beginPDFPage(nil)
        ctx.draw(try jpegImage(Raster(width: w, height: h, channels: 1)), in: media)
        ctx.endPDFPage()
        // 3: tilted music, 1-bit.
        let gray = synthetic.render(.init(rotationDegrees: -0.6)).grayscale()
        let rowBytes = (w + 7) / 8
        var bits = [UInt8](repeating: 0, count: rowBytes * h)
        for y in 0..<h { for x in 0..<w where gray.data[y * w + x] >= 128 { bits[y * rowBytes + x / 8] |= 0x80 >> UInt8(x % 8) } }
        let oneBit = try #require(CGImage(
            width: w, height: h, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: rowBytes,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
            provider: CGDataProvider(data: Data(bits) as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        ctx.beginPDFPage(nil)
        ctx.draw(oneBit, in: media)
        ctx.endPDFPage()
        // 4: vector graphics only.
        ctx.beginPDFPage(nil)
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 50, y: 50, width: 100, height: 20))
        ctx.endPDFPage()
        ctx.closePDF()
    }

    static func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("score-prep-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func readsPageImages() throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.pdf")
        try Self.makeFixture(at: input)

        let pdf = try ScanPDF(url: input)
        #expect(pdf.pageCount == 4)
        guard case .image(let jpeg) = pdf.content(ofPage: 1) else { Issue.record("page 1 not an image"); return }
        #expect(jpeg.encoding == .jpeg)
        #expect(jpeg.width == Self.synthetic.width && jpeg.height == Self.synthetic.height)
        #expect(abs(jpeg.dpi - 150) < 0.01)
        guard case .image(let bilevel) = pdf.content(ofPage: 3) else { Issue.record("page 3 not an image"); return }
        #expect(bilevel.encoding == .raw && bilevel.bitsPerComponent == 1)
        let raster = try PageImageCodec.decode(bilevel)
        #expect(Set(raster.data) == [0, 255])
        guard case .unsupported = pdf.content(ofPage: 4) else { Issue.record("page 4 should be unsupported"); return }
    }

    @Test func straightensPDF() async throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.pdf"), output = dir.appendingPathComponent("out.pdf")
        try Self.makeFixture(at: input)
        let inputBytes = try Data(contentsOf: input)

        let result = try await PDFStraightener.run(input: input, output: output)
        #expect(result.pages.map(\.status) == [.straightened, .unchanged, .straightened, .unsupported])
        #expect(try Data(contentsOf: input) == inputBytes, "input must not be modified")

        let before = try ScanPDF(url: input), after = try ScanPDF(url: output)
        #expect(after.pageCount == 4)
        for n in 1...4 {
            #expect(after.page(n)?.getBoxRect(.mediaBox) == before.page(n)?.getBoxRect(.mediaBox))
        }
        // Straightened pages keep their format and size and are now level.
        guard case .image(let p1) = after.content(ofPage: 1), case .image(let p3) = after.content(ofPage: 3),
              case .image(let p2) = after.content(ofPage: 2), case .image(let orig2) = before.content(ofPage: 2)
        else { Issue.record("output pages are not images"); return }
        #expect(p1.encoding == .jpeg && p1.width == Self.synthetic.width)
        #expect(p3.encoding == .raw && p3.bitsPerComponent == 1)
        for page in [p1, p3] {
            let m = PageMeasurement(PageAnalyzer.analyze(try PageImageCodec.decode(page)))
            #expect(m.staffCount == Self.synthetic.staffTops.count)
            #expect(m.maxStaffAngleDegrees < 0.1)
            #expect(m.maxVerticalExcursionPixels < 1)
        }
        // The unchanged page's image data is copied byte for byte.
        #expect(p2.data == orig2.data)
        // The vector page is still there.
        guard case .unsupported = after.content(ofPage: 4) else { Issue.record("page 4 changed"); return }
    }

    @Test func honorsPageSelection() async throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.pdf"), output = dir.appendingPathComponent("out.pdf")
        try Self.makeFixture(at: input)
        var settings = PDFStraightenSettings()
        settings.pages = [3]
        let result = try await PDFStraightener.run(input: input, output: output, settings: settings)
        #expect(result.pages.map(\.status) == [.skipped, .skipped, .straightened, .unsupported])
        guard case .image(let a) = try ScanPDF(url: input).content(ofPage: 1),
              case .image(let b) = try ScanPDF(url: output).content(ofPage: 1)
        else { Issue.record("page 1 missing"); return }
        #expect(a.data == b.data)
    }

    /// Feature C: one run writes the printing version, with pages added, and the tablet version.
    @Test func writesPrintingAndTabletVersions() async throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.pdf")
        let printing = dir.appendingPathComponent("p.pdf"), tablets = dir.appendingPathComponent("t.pdf")
        try Self.makeFixture(at: input)
        let pages = [PacketPage(source: 0, page: 1), PacketPage(source: 0, page: 2)]
        let layout: [PrintLayout.Page] = [.packet(0), .blank(before: 1), .cover(before: 1), .packet(1)]
        let title = "A Long Title That Has to Wrap onto a Second Line to Fit"
        let result = try await PDFStraightener.runPacket(sources: [input], pages: pages, outputs: [
            PacketOutput(url: printing, layout: layout, titles: [1: title]), PacketOutput(url: tablets),
        ])
        #expect(result.pages.count == 2)

        let p = try ScanPDF(url: printing), t = try ScanPDF(url: tablets)
        #expect(p.pageCount == 4 && t.pageCount == 2)
        for n in 1...4 { #expect(p.page(n)?.getBoxRect(.mediaBox).size == t.page(1)?.getBoxRect(.mediaBox).size) }
        // The same image data in both.
        for (a, b) in [(1, 1), (4, 2)] {
            guard case .image(let x) = p.content(ofPage: a), case .image(let y) = t.content(ofPage: b)
            else { Issue.record("page \(a) is not an image"); return }
            #expect(x.data == y.data)
        }
        let text = try #require(PDFDocument(url: printing))
        let blank = try #require(text.page(at: 1)).string ?? "", cover = try #require(text.page(at: 2)).string ?? ""
        #expect(blank.isEmpty)
        let words = cover.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(words == title)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 3, "no temporary files left")

        // Never over a scan, and only with a layout that fits the packet.
        await #expect(throws: PDFStraightener.Error.self) {
            try await PDFStraightener.runPacket(sources: [input], pages: pages,
                                                outputs: [PacketOutput(url: tablets), PacketOutput(url: input)])
        }
        await #expect(throws: PDFStraightener.Error.self) {
            try await PDFStraightener.runPacket(sources: [input], pages: pages,
                                                outputs: [PacketOutput(url: tablets, layout: [.packet(2)])])
        }
    }

    @Test func buildsPacketFromSeveralSources() async throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.pdf"), b = dir.appendingPathComponent("b.pdf")
        let output = dir.appendingPathComponent("packet.pdf")
        try Self.makeFixture(at: a)
        try Self.makeFixture(at: b)
        let pages = [PacketPage(source: 1, page: 3), PacketPage(source: 0, page: 1, mode: .off),
                     PacketPage(source: 0, page: 1, mode: .rotateOnly)]
        let result = try await PDFStraightener.runPacket(sources: [a, b], pages: pages, output: output)
        #expect(result.pages.map(\.status) == [.straightened, .skipped, .rotatedOnly])
        #expect(result.pages.map(\.sourcePage) == [3, 1, 1])
        #expect(result.pages.map(\.source) == [1, 0, 0])

        let packet = try ScanPDF(url: output), source = try ScanPDF(url: a)
        #expect(packet.pageCount == 3)
        guard case .image(let first) = packet.content(ofPage: 1), case .image(let second) = packet.content(ofPage: 2),
              case .image(let original) = source.content(ofPage: 1)
        else { Issue.record("packet pages are not images"); return }
        #expect(first.bitsPerComponent == 1)
        #expect(second.data == original.data, "a page with straightening off is copied unchanged")
    }

    /// A one-page PDF at 150 dpi: a page with a copy edge (a dark line) half an inch above the
    /// bottom edge, as a JPEG; with `music`, staves in the middle, else nothing else.
    static func makeEdgeFixture(at url: URL, music: Bool = true) throws {
        let w = 1275, h = 1650
        var page = Raster(width: w, height: h, channels: 1, fill: 245)
        if music {
            let staves = SyntheticPage(width: 900, height: 1000).render(.init()).grayscale()
            for y in 0..<staves.height {
                for x in 0..<staves.width {
                    page.data[(y + 220) * w + x + 190] = min(245, staves.data[y * staves.width + x])
                }
            }
        }
        for y in 1574..<1578 { for x in 300..<1000 { page.data[y * w + x] = 30 } }
        var media = CGRect(x: 0, y: 0, width: Double(w) * 72 / 150, height: Double(h) * 72 / 150)
        let ctx = try #require(CGContext(url as CFURL, mediaBox: &media, nil))
        let image = try #require(CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: CGDataProvider(data: Data(page.data) as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        let source = try #require(CGImageSourceCreateWithData(data, nil))
        ctx.beginPDFPage(nil)
        ctx.draw(try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), in: media)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    /// Feature E: with `removeEdges` the copy edge is whited out, even with straightening off;
    /// without it the line stays.
    @Test(arguments: [StraightenMode.automatic, .off])
    func removesEdgesOnlyWhenAsked(_ mode: StraightenMode) async throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.pdf")
        let kept = dir.appendingPathComponent("kept.pdf"), cleaned = dir.appendingPathComponent("cleaned.pdf")
        try Self.makeEdgeFixture(at: input)
        let keep = try await PDFStraightener.runPacket(sources: [input], pages: [PacketPage(source: 0, page: 1, mode: mode)],
                                                       output: kept)
        #expect(keep.pages[0].edgesRemoved == nil)
        let clean = try await PDFStraightener.runPacket(
            sources: [input], pages: [PacketPage(source: 0, page: 1, mode: mode, removeEdges: true)], output: cleaned)
        #expect(clean.pages[0].edgesRemoved == 1)
        guard case .image(let original) = try ScanPDF(url: input).content(ofPage: 1),
              case .image(let a) = try ScanPDF(url: kept).content(ofPage: 1),
              case .image(let b) = try ScanPDF(url: cleaned).content(ofPage: 1)
        else { Issue.record("pages are not images"); return }
        if mode == .off { #expect(a.data == original.data, "without edge removal the page is copied unchanged") }
        let before = try PageImageCodec.decode(a).grayscale()
        #expect(before.data[1576 * before.width + 650] < 100, "without edge removal the line stays")
        let after = try PageImageCodec.decode(b).grayscale()
        #expect(after.data[1576 * after.width + 650] > 200, "the line is whited out")
    }

    /// Feature J: what was erased by hand is gone from the exported page, in every mode and on
    /// pages without staves, and erasing doesn't move the page.
    @Test(arguments: [StraightenMode.automatic, .off], [true, false])
    func erasesByHand(_ mode: StraightenMode, music: Bool) async throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.pdf"), output = dir.appendingPathComponent("out.pdf")
        try Self.makeEdgeFixture(at: input, music: music)
        let stroke = EraserStroke(points: [PagePoint(x: 600, y: 1576), PagePoint(x: 700, y: 1576)], radius: 10)
        let result = try await PDFStraightener.runPacket(
            sources: [input], pages: [PacketPage(source: 0, page: 1, mode: mode, erasures: [stroke])], output: output)
        #expect(result.pages[0].outputBytes != nil)
        guard case .image(let image) = try ScanPDF(url: output).content(ofPage: 1) else {
            Issue.record("the page is not an image"); return
        }
        let after = try PageImageCodec.decode(image).grayscale()
        #expect(after.data[1576 * after.width + 650] > 200, "erased")
        #expect(after.data[1576 * after.width + 500] < 100, "beside the stroke the line stays")
    }

    /// Erasures made on another image of the page (an earlier scan) are left out, and that is reported.
    @Test func holdsBackErasuresMadeOnAnotherScan() async throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.pdf"), output = dir.appendingPathComponent("out.pdf")
        let other = dir.appendingPathComponent("other.pdf")
        try Self.makeEdgeFixture(at: input, music: true)
        try Self.makeEdgeFixture(at: other, music: false)
        guard case .image(let image) = try ScanPDF(url: input).content(ofPage: 1),
              case .image(let otherImage) = try ScanPDF(url: other).content(ofPage: 1) else {
            Issue.record("the page is not an image"); return
        }
        #expect(image.fingerprint != otherImage.fingerprint)
        let stroke = EraserStroke(points: [PagePoint(x: 600, y: 1576), PagePoint(x: 700, y: 1576)], radius: 10)
        for (on, isErased) in [(image.fingerprint, true), (otherImage.fingerprint, false)] {
            let result = try await PDFStraightener.runPacket(
                sources: [input], pages: [PacketPage(source: 0, page: 1, mode: .off, erasures: [stroke], erasedOn: on)],
                output: output)
            #expect(result.pages[0].erasuresHeldBack == (isErased ? nil : true))
            #expect((result.pages[0].outputBytes != nil) == isErased)
        }
    }

    /// A page without staves is copied unchanged even with `removeEdges` on: with no music to
    /// keep clear of, nothing on it is taken for an edge mark.
    @Test func pageWithoutStavesKeepsItsEdges() async throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.pdf"), output = dir.appendingPathComponent("out.pdf")
        try Self.makeEdgeFixture(at: input, music: false)
        let result = try await PDFStraightener.runPacket(
            sources: [input], pages: [PacketPage(source: 0, page: 1, mode: .automatic, removeEdges: true)], output: output)
        #expect(result.pages[0].edgesRemoved == nil)
        guard case .image(let original) = try ScanPDF(url: input).content(ofPage: 1),
              case .image(let out) = try ScanPDF(url: output).content(ofPage: 1)
        else { Issue.record("pages are not images"); return }
        #expect(out.data == original.data)
    }

    @Test func refusesToOverwriteInput() async throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.pdf")
        try Self.makeFixture(at: input)
        let same = dir.appendingPathComponent("./sub/../in.pdf")
        await #expect(throws: PDFStraightener.Error.self) {
            try await PDFStraightener.run(input: input, output: same)
        }
    }

    /// Pavane p. 1 (music, tilted) and p. 10 (handwritten notes) from the real scans.
    /// Skipped when the Git LFS files haven't been downloaded.
    @Test(.enabled(if: realScan != nil)) func realScanPages() async throws {
        let input = try #require(realScan)
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let output = dir.appendingPathComponent("out.pdf")
        var settings = PDFStraightenSettings()
        settings.pages = [1, 10]
        let result = try await PDFStraightener.run(input: input, output: output, settings: settings)
        #expect(result.pages[0].status == .straightened)
        #expect(result.pages[9].status == .unchanged)
        let measured = try await PDFAnalyzer.measure(output, pages: [1])
        let m = try #require(measured.first?.measurement)
        #expect(m.staffCount >= 8)
        #expect(m.maxStaffAngleDegrees < 0.1)
        #expect(m.maxVerticalExcursionPixels < 1)
    }
}

/// The real Pavane scan, or nil if Git LFS hasn't downloaded it (the file is then a small
/// text pointer, not a PDF).
private let realScan: URL? = {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("TestData/SMC_Spring_2026_Pavane_re-marked.pdf")
    guard let handle = try? FileHandle(forReadingFrom: url),
          let head = try? handle.read(upToCount: 5), head == Data("%PDF-".utf8)
    else { return nil }
    return url
}()
#endif
