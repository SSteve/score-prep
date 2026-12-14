#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import ImageIO
import ScorePrepCore
import UniformTypeIdentifiers

/// Reads and writes common image formats (PNG, JPEG, TIFF…) on macOS via ImageIO.
public enum ImageFileIO {
    public enum Error: Swift.Error, CustomStringConvertible {
        case cannotRead(URL)
        case cannotWrite(URL)
        public var description: String {
            switch self {
            case .cannotRead(let u): return "cannot read image at \(u.path)"
            case .cannotWrite(let u): return "cannot write image to \(u.path)"
            }
        }
    }

    /// Loads an image as an 8-bit RGB raster (in sRGB).
    public static func load(_ url: URL) throws -> Raster {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw Error.cannotRead(url) }
        return try raster(from: image)
    }

    public static func raster(from image: CGImage) throws -> Raster {
        let w = image.width, h = image.height
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        let ok = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw Error.cannotRead(URL(fileURLWithPath: "/")) }
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            rgb[3 * i] = rgba[4 * i]; rgb[3 * i + 1] = rgba[4 * i + 1]; rgb[3 * i + 2] = rgba[4 * i + 2]
        }
        return Raster(width: w, height: h, channels: 3, data: rgb)
    }

    public static func cgImage(from raster: Raster) -> CGImage? {
        let rgb = raster.rgb()
        let w = rgb.width, h = rgb.height
        guard let provider = CGDataProvider(data: Data(rgb.data) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 24,
                       bytesPerRow: w * 3, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)
    }

    /// Writes `raster`; the format follows the file extension (jpg/jpeg, png, tif/tiff).
    public static func save(_ raster: Raster, to url: URL, jpegQuality: Double = 0.9) throws {
        let ext = url.pathExtension.lowercased()
        let type: UTType = (ext == "jpg" || ext == "jpeg") ? .jpeg : (ext == "tif" || ext == "tiff") ? .tiff : .png
        guard let image = cgImage(from: raster),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { throw Error.cannotWrite(url) }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: jpegQuality]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Error.cannotWrite(url) }
    }
}
#endif
