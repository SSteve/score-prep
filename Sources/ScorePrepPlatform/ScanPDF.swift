#if canImport(CoreGraphics)
import CoreGraphics
import CryptoKit
import Foundation

/// How a page image's samples are stored, as returned by Core Graphics.
public enum PageImageEncoding: String, Sendable, Codable {
    /// DCTDecode: `data` holds the JPEG file bytes, passed through unchanged.
    case jpeg
    /// Any other filter (usually FlateDecode): `data` holds the decoded samples, rows padded
    /// to whole bytes.
    case raw
}

/// The color space of a page image. Only the kinds score-prep can process are represented.
public enum PageImageColorSpace: Sendable, Equatable {
    case deviceGray
    case deviceRGB
    /// ICCBased with 1 or 3 components; `profile` is the embedded ICC profile.
    case iccBased(components: Int, profile: Data)

    public var components: Int {
        switch self {
        case .deviceGray: return 1
        case .deviceRGB: return 3
        case .iccBased(let n, _): return n
        }
    }

    /// The matching Core Graphics color space. Untagged RGB is treated as sRGB, which is what
    /// Quartz writes for it anyway.
    public func cgColorSpace() -> CGColorSpace? {
        switch self {
        case .deviceGray: return CGColorSpaceCreateDeviceGray()
        case .deviceRGB: return CGColorSpace(name: CGColorSpace.sRGB)
        case .iccBased(_, let profile): return CGColorSpace(iccData: profile as CFData)
        }
    }
}

/// The single scanned image that makes up a page, extracted without re-rendering.
public struct PageImage: Sendable {
    public var width: Int
    public var height: Int
    public var bitsPerComponent: Int
    public var colorSpace: PageImageColorSpace
    public var encoding: PageImageEncoding
    public var data: Data
    /// True if the image's /Decode array inverts the samples (e.g. [1 0] on a 1-bit image).
    public var decodeInverted: Bool
    /// The image's /Interpolate flag.
    public var interpolate: Bool
    /// Maps the image's unit square to page space (the CTM in effect at its `Do` operator).
    public var placement: CGAffineTransform

    /// Horizontal resolution in pixels per inch, from the placement.
    public var dpi: Double {
        let w = hypot(placement.a, placement.b)
        return w > 0 ? Double(width) * 72 / w : 0
    }

    /// Identifies the image by its size and content, to tell whether a scan was replaced by another.
    public var fingerprint: String {
        let digest = SHA256.hash(data: data).prefix(16).map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0" + hex : hex
        }
        return "\(width)x\(height)-" + digest.joined()
    }

    /// A short description such as "1648×2134 8-bit RGB JPEG, 200 dpi".
    public var summary: String {
        let kind = colorSpace.components == 1 ? (bitsPerComponent == 1 ? "1-bit" : "gray") : "RGB"
        let depth = bitsPerComponent == 1 ? "" : "\(bitsPerComponent)-bit "
        return "\(width)×\(height) \(depth)\(kind) \(encoding == .jpeg ? "JPEG" : "Flate"), \(Int(dpi.rounded())) dpi"
    }
}

/// What a page contains, as far as straightening is concerned.
public enum ScanPageContent: Sendable {
    /// The page draws exactly one image and nothing else.
    case image(PageImage)
    /// Anything else (text, vector art, several images, unsupported image formats). Such pages
    /// are copied through unchanged.
    case unsupported(reason: String)
}

/// Reads a scanner-produced PDF: page boxes, document info, and each page's image.
public final class ScanPDF {
    public enum Error: Swift.Error, CustomStringConvertible {
        case cannotOpen(URL)
        case encrypted(URL)
        public var description: String {
            switch self {
            case .cannotOpen(let u): return "cannot open PDF at \(u.path)"
            case .encrypted(let u): return "PDF is encrypted: \(u.path)"
            }
        }
    }

    public let url: URL
    public let document: CGPDFDocument

    public init(url: URL) throws {
        guard let doc = CGPDFDocument(url as CFURL) else { throw Error.cannotOpen(url) }
        guard !doc.isEncrypted || doc.isUnlocked else { throw Error.encrypted(url) }
        self.url = url
        self.document = doc
    }

    public var pageCount: Int { document.numberOfPages }

    /// Page `number` (1-based).
    public func page(_ number: Int) -> CGPDFPage? { document.page(at: number) }

    /// The Info dictionary's text entries (Title, Author, Subject, Keywords, Creator, Producer…).
    public var info: [String: String] {
        guard let dict = document.info else { return [:] }
        var out: [String: String] = [:]
        CGPDFDictionaryApplyBlock(dict, { key, obj, _ in
            var s: CGPDFStringRef?
            if CGPDFObjectGetValue(obj, .string, &s), let s, let text = CGPDFStringCopyTextString(s) {
                out[String(cString: key)] = text as String
            }
            return true
        }, nil)
        return out
    }

    /// Document-level features that the rewritten PDF does not carry over (bookmarks, forms…).
    public var droppedFeatures: [String] {
        guard let catalog = document.catalog else { return [] }
        let known = ["Outlines": "bookmarks", "AcroForm": "form fields", "PageLabels": "page labels",
                     "Names": "named destinations or attachments", "Metadata": "XMP metadata",
                     "StructTreeRoot": "tagged-PDF structure"]
        return known.compactMap { key, label in
            var obj: CGPDFObjectRef?
            return CGPDFDictionaryGetObject(catalog, key, &obj) ? label : nil
        }.sorted()
    }

    /// Finds the single image drawn on page `number`.
    public func content(ofPage number: Int) -> ScanPageContent {
        guard let page = page(number) else { return .unsupported(reason: "page \(number) not found") }
        let scan = PageContentScanner.scan(page)
        if let reason = scan.otherContent { return .unsupported(reason: reason) }
        guard scan.images.count == 1, let (stream, ctm) = scan.images.first else {
            return .unsupported(reason: scan.images.isEmpty ? "no image on page" : "\(scan.images.count) images on page")
        }
        return Self.pageImage(stream, placement: ctm)
    }

    private static func pageImage(_ stream: CGPDFStreamRef, placement: CGAffineTransform) -> ScanPageContent {
        guard let dict = CGPDFStreamGetDictionary(stream) else { return .unsupported(reason: "bad image") }
        if PDFValue.bool(dict, "ImageMask") == true { return .unsupported(reason: "image is a stencil mask") }
        if PDFValue.has(dict, "SMask") || PDFValue.has(dict, "Mask") {
            return .unsupported(reason: "image has a transparency mask")
        }
        guard let width = PDFValue.int(dict, "Width"), let height = PDFValue.int(dict, "Height"),
              width > 0, height > 0
        else { return .unsupported(reason: "image has no size") }
        let bpc = PDFValue.int(dict, "BitsPerComponent") ?? 8
        guard let colorSpace = colorSpace(dict) else {
            return .unsupported(reason: "unsupported image color space")
        }
        var format = CGPDFDataFormat.raw
        guard let cfData = CGPDFStreamCopyData(stream, &format) else {
            return .unsupported(reason: "cannot decode image data")
        }
        let data = cfData as Data
        let encoding: PageImageEncoding
        switch format {
        case .jpegEncoded:
            encoding = .jpeg
        case .raw:
            encoding = .raw
            guard bpc == 8 || (bpc == 1 && colorSpace.components == 1) else {
                return .unsupported(reason: "unsupported \(bpc)-bit image")
            }
            let rowBytes = (width * colorSpace.components * bpc + 7) / 8
            guard data.count >= rowBytes * height else { return .unsupported(reason: "image data too short") }
        default:
            return .unsupported(reason: "JPEG 2000 images are not supported")
        }
        // /Decode [1 0] (per component) inverts the samples; anything else non-default is rare.
        var decodeInverted = false
        if let decode = PDFValue.numbers(dict, "Decode") {
            let normal = Array(repeating: [0.0, 1.0], count: colorSpace.components).flatMap { $0 }
            let inverted = Array(repeating: [1.0, 0.0], count: colorSpace.components).flatMap { $0 }
            if decode == inverted { decodeInverted = true } else if decode != normal {
                return .unsupported(reason: "unsupported /Decode array")
            }
        }
        return .image(PageImage(width: width, height: height, bitsPerComponent: bpc,
                                colorSpace: colorSpace, encoding: encoding, data: data,
                                decodeInverted: decodeInverted,
                                interpolate: PDFValue.bool(dict, "Interpolate") ?? false,
                                placement: placement))
    }

    private static func colorSpace(_ dict: CGPDFDictionaryRef) -> PageImageColorSpace? {
        if let name = PDFValue.name(dict, "ColorSpace") {
            switch name {
            case "DeviceGray", "G": return .deviceGray
            case "DeviceRGB", "RGB": return .deviceRGB
            default: return nil
            }
        }
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dict, "ColorSpace", &array), let array else { return nil }
        var family: UnsafePointer<CChar>?
        guard CGPDFArrayGetName(array, 0, &family), let family, String(cString: family) == "ICCBased" else {
            return nil
        }
        var profileStream: CGPDFStreamRef?
        guard CGPDFArrayGetStream(array, 1, &profileStream), let profileStream,
              let profileDict = CGPDFStreamGetDictionary(profileStream),
              let n = PDFValue.int(profileDict, "N"), n == 1 || n == 3
        else { return nil }
        var format = CGPDFDataFormat.raw
        guard let profile = CGPDFStreamCopyData(profileStream, &format) else { return nil }
        return .iccBased(components: n, profile: profile as Data)
    }
}

// MARK: - Content stream scanning

/// Walks a page's content stream, tracking the CTM, and records every image drawn and whether
/// anything else (text, paths, shadings, forms, inline images) is painted.
private final class PageContentScanner {
    var ctm = CGAffineTransform.identity
    var stack: [CGAffineTransform] = []
    var images: [(CGPDFStreamRef, CGAffineTransform)] = []
    var otherContent: String?

    static func scan(_ page: CGPDFPage) -> PageContentScanner {
        let state = PageContentScanner()
        guard let table = CGPDFOperatorTableCreate() else {
            state.otherContent = "cannot scan page"
            return state
        }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let s = PageContentScanner.from(info)
            s.stack.append(s.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let s = PageContentScanner.from(info)
            if let top = s.stack.popLast() { s.ctm = top }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let s = PageContentScanner.from(info)
            var v = [CGPDFReal](repeating: 0, count: 6)
            for i in stride(from: 5, through: 0, by: -1) {
                guard CGPDFScannerPopNumber(scanner, &v[i]) else { return }
            }
            let m = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
            s.ctm = m.concatenating(s.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            let s = PageContentScanner.from(info)
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "XObject", name)
            else { s.otherContent = s.otherContent ?? "missing XObject"; return }
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dict = CGPDFStreamGetDictionary(stream)
            else { s.otherContent = s.otherContent ?? "bad XObject"; return }
            if PDFValue.name(dict, "Subtype") == "Image" {
                s.images.append((stream, s.ctm))
            } else {
                s.otherContent = s.otherContent ?? "page contains a form XObject"
            }
        }
        // Operators that paint something other than an image XObject: path painting, text
        // showing, shadings and inline images. (Clipping paths, `re W n`, paint nothing.)
        for op in ["f", "F", "f*", "B", "B*", "b", "b*", "S", "s", "Tj", "TJ", "'", "\"", "sh", "BI", "EI"] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in
                let s = PageContentScanner.from(info)
                s.otherContent = s.otherContent ?? "page contains text, vector graphics or other content"
            }
        }
        let stream = CGPDFContentStreamCreateWithPage(page)
        let unmanaged = Unmanaged.passRetained(state)
        let scanner = CGPDFScannerCreate(stream, table, unmanaged.toOpaque())
        if !CGPDFScannerScan(scanner) {
            state.otherContent = state.otherContent ?? "cannot parse page content"
        }
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(stream)
        CGPDFOperatorTableRelease(table)
        unmanaged.release()
        return state
    }

    static func from(_ info: UnsafeMutableRawPointer?) -> PageContentScanner {
        Unmanaged<PageContentScanner>.fromOpaque(info!).takeUnretainedValue()
    }
}

// MARK: - Dictionary helpers

enum PDFValue {
    static func has(_ d: CGPDFDictionaryRef, _ key: String) -> Bool {
        var obj: CGPDFObjectRef?
        return CGPDFDictionaryGetObject(d, key, &obj)
    }

    static func name(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
        var p: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(d, key, &p) ? p.map { String(cString: $0) } : nil
    }

    static func int(_ d: CGPDFDictionaryRef, _ key: String) -> Int? {
        var v: CGPDFInteger = 0
        return CGPDFDictionaryGetInteger(d, key, &v) ? Int(v) : nil
    }

    static func bool(_ d: CGPDFDictionaryRef, _ key: String) -> Bool? {
        var v: CGPDFBoolean = 0
        return CGPDFDictionaryGetBoolean(d, key, &v) ? v != 0 : nil
    }

    static func numbers(_ d: CGPDFDictionaryRef, _ key: String) -> [Double]? {
        var a: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(d, key, &a), let a else { return nil }
        return (0..<CGPDFArrayGetCount(a)).map { i in
            var v: CGPDFReal = 0
            return CGPDFArrayGetNumber(a, i, &v) ? Double(v) : .nan
        }
    }
}
#endif
