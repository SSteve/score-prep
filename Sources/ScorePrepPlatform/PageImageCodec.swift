#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import ImageIO
import ScorePrepCore
import UniformTypeIdentifiers

/// A processed page image, encoded the same way as the original and ready to draw into a PDF.
public struct EncodedPageImage: Sendable {
    public enum Payload: Sendable {
        /// JPEG file bytes. Quartz embeds these in the PDF unchanged.
        case jpeg(Data)
        /// Uncompressed samples (8-bit gray or RGB, or 1-bit gray with 1 = white). Quartz
        /// compresses them losslessly (Flate).
        case raw(bitsPerComponent: Int, data: Data)
    }

    public var width: Int
    public var height: Int
    public var colorSpace: PageImageColorSpace
    public var interpolate: Bool
    /// Maps the image's unit square to page space; the same as the original image's.
    public var placement: CGAffineTransform
    public var payload: Payload

    /// Size of the encoded data in bytes (before Flate compression for raw images).
    public var byteCount: Int {
        switch payload {
        case .jpeg(let d): return d.count
        case .raw(_, let d): return d.count
        }
    }

    public func cgImage() -> CGImage? {
        switch payload {
        case .jpeg(let data):
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        case .raw(let bpc, let data):
            let n = colorSpace.components
            guard let space = colorSpace.cgColorSpace(),
                  let provider = CGDataProvider(data: data as CFData)
            else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: bpc, bitsPerPixel: bpc * n,
                           bytesPerRow: (width * n * bpc + 7) / 8, space: space,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: interpolate,
                           intent: .defaultIntent)
        }
    }
}

public enum PageImageCodec {
    public enum Error: Swift.Error, CustomStringConvertible {
        case cannotDecode(String)
        case cannotEncode
        public var description: String {
            switch self {
            case .cannotDecode(let why): return "cannot decode page image: \(why)"
            case .cannotEncode: return "cannot encode page image"
            }
        }
    }

    /// Decodes a page image to an 8-bit raster with one channel per colour component (1 or 3).
    /// Sample values are kept as they are in the file (no colour conversion), so re-encoding
    /// with the same colour space reproduces the original colours. 1-bit images become 0/255.
    public static func decode(_ image: PageImage) throws -> Raster {
        let n = image.colorSpace.components
        let w = image.width, h = image.height
        var raster: Raster
        switch image.encoding {
        case .jpeg:
            raster = try decodeJPEG(image.data, components: n)
            guard raster.width == w, raster.height == h else {
                throw Error.cannotDecode("JPEG is \(raster.width)×\(raster.height), PDF says \(w)×\(h)")
            }
        case .raw where image.bitsPerComponent == 8:
            raster = Raster(width: w, height: h, channels: n, data: [UInt8](image.data.prefix(w * h * n)))
        case .raw where image.bitsPerComponent == 1 && n == 1:
            let rowBytes = (w + 7) / 8
            var out = [UInt8](repeating: 0, count: w * h)
            image.data.withUnsafeBytes { src in
                for y in 0..<h {
                    let row = y * rowBytes
                    for x in 0..<w {
                        let bit = (src[row + (x >> 3)] >> (7 - UInt8(x & 7))) & 1
                        out[y * w + x] = bit == 1 ? 255 : 0
                    }
                }
            }
            raster = Raster(width: w, height: h, channels: 1, data: out)
        default:
            throw Error.cannotDecode("\(image.bitsPerComponent)-bit samples")
        }
        if image.decodeInverted {
            for i in raster.data.indices { raster.data[i] = 255 - raster.data[i] }
        }
        return raster
    }

    /// Encodes a processed raster like `original`: JPEG stays JPEG (at `jpegQuality`, 0–1),
    /// 1-bit stays 1-bit (thresholded at mid-gray), and other raw images stay lossless.
    public static func encode(_ raster: Raster, like original: PageImage, jpegQuality: Double) throws
        -> EncodedPageImage
    {
        let n = original.colorSpace.components
        guard raster.channels == n else { throw Error.cannotEncode }
        var result = EncodedPageImage(width: raster.width, height: raster.height,
                                      colorSpace: original.colorSpace, interpolate: original.interpolate,
                                      placement: original.placement, payload: .raw(bitsPerComponent: 8, data: Data(raster.data)))
        switch (original.encoding, original.bitsPerComponent) {
        case (.jpeg, _):
            result.payload = .jpeg(try encodeJPEG(raster, colorSpace: original.colorSpace, quality: jpegQuality))
        case (.raw, 1):
            let w = raster.width, rowBytes = (w + 7) / 8
            var packed = [UInt8](repeating: 0, count: rowBytes * raster.height)
            for y in 0..<raster.height {
                for x in 0..<w where raster.data[y * w + x] >= 128 {
                    packed[y * rowBytes + (x >> 3)] |= 0x80 >> UInt8(x & 7)
                }
            }
            result.payload = .raw(bitsPerComponent: 1, data: Data(packed))
        default:
            break  // 8-bit raw, already set
        }
        return result
    }

    // MARK: Display

    /// The page image as a `CGImage` for display, colour-managed with its own colour space.
    public static func cgImage(_ image: PageImage) -> CGImage? {
        switch image.encoding {
        case .jpeg:
            guard let source = CGImageSourceCreateWithData(image.data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        case .raw:
            let n = image.colorSpace.components, bpc = image.bitsPerComponent
            guard let space = image.colorSpace.cgColorSpace(),
                  let provider = CGDataProvider(data: image.data as CFData)
            else { return nil }
            let decode: [CGFloat]? = image.decodeInverted ? Array(repeating: [1, 0], count: n).flatMap { $0 } : nil
            return CGImage(width: image.width, height: image.height, bitsPerComponent: bpc,
                           bitsPerPixel: bpc * n, bytesPerRow: (image.width * n * bpc + 7) / 8, space: space,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                           provider: provider, decode: decode, shouldInterpolate: true,
                           intent: .defaultIntent)
        }
    }

    /// A small version of the page image whose longer side is at most `maxPixelSize`.
    public static func thumbnail(_ image: PageImage, maxPixelSize: Int) -> CGImage? {
        if image.encoding == .jpeg, let source = CGImageSourceCreateWithData(image.data as CFData, nil) {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                                            kCGImageSourceCreateThumbnailWithTransform: true]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        guard let full = cgImage(image) else { return nil }
        let scale = min(1, Double(maxPixelSize) / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(full, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    // MARK: JPEG

    private static func decodeJPEG(_ data: Data, components n: Int) throws -> Raster {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw Error.cannotDecode("not a JPEG") }
        guard let space = image.colorSpace else { throw Error.cannotDecode("JPEG has no colour space") }
        let model = space.model
        guard (n == 3 && model == .rgb) || (n == 1 && model == .monochrome) else {
            throw Error.cannotDecode("JPEG colour model doesn't match the PDF colour space")
        }
        // Drawing into a context in the image's own colour space copies samples unchanged.
        let w = image.width, h = image.height
        let bytesPerPixel = n == 3 ? 4 : 1
        var buffer = [UInt8](repeating: 255, count: w * h * bytesPerPixel)
        let info = n == 3 ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.none.rawValue
        let ok = buffer.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * bytesPerPixel, space: space, bitmapInfo: info)
            else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw Error.cannotDecode("cannot draw JPEG") }
        if n == 1 { return Raster(width: w, height: h, channels: 1, data: buffer) }
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            rgb[3 * i] = buffer[4 * i]; rgb[3 * i + 1] = buffer[4 * i + 1]; rgb[3 * i + 2] = buffer[4 * i + 2]
        }
        return Raster(width: w, height: h, channels: 3, data: rgb)
    }

    private static func encodeJPEG(_ raster: Raster, colorSpace: PageImageColorSpace, quality: Double) throws -> Data {
        let n = raster.channels
        guard let space = colorSpace.cgColorSpace(),
              let provider = CGDataProvider(data: Data(raster.data) as CFData),
              let image = CGImage(width: raster.width, height: raster.height, bitsPerComponent: 8,
                                  bitsPerPixel: 8 * n, bytesPerRow: raster.width * n, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent)
        else { throw Error.cannotEncode }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Error.cannotEncode }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Error.cannotEncode }
        return out as Data
    }
}
#endif
