import Foundation

/// Minimal binary PNM support: reads PBM (P4, 1-bit, returned as 0/255 gray), PGM (P5) and
/// PPM (P6); writes PGM and PPM. 8-bit only for PGM/PPM.
/// Used for tests and for the command-line tool on platforms without ImageIO.
public enum PNM {
    public enum Error: Swift.Error, CustomStringConvertible {
        case unsupported(String)
        case truncated
        public var description: String {
            switch self {
            case .unsupported(let s): return "unsupported PNM file: \(s)"
            case .truncated: return "PNM file is truncated"
            }
        }
    }

    public static func decode(_ bytes: [UInt8]) throws -> Raster {
        var i = 0
        func skipSpaceAndComments() {
            while i < bytes.count {
                if bytes[i] == UInt8(ascii: "#") {
                    while i < bytes.count && bytes[i] != 10 { i += 1 }
                } else if bytes[i] == 32 || bytes[i] == 9 || bytes[i] == 10 || bytes[i] == 13 {
                    i += 1
                } else { return }
            }
        }
        func token() -> String {
            skipSpaceAndComments()
            var s = ""
            while i < bytes.count && !(bytes[i] == 32 || bytes[i] == 9 || bytes[i] == 10 || bytes[i] == 13) {
                s.append(Character(UnicodeScalar(bytes[i]))); i += 1
            }
            return s
        }
        let magic = token()
        if magic == "P4" {
            guard let w = Int(token()), let h = Int(token()) else { throw Error.unsupported("bad header") }
            i += 1 // single whitespace after height
            let rowBytes = (w + 7) / 8
            guard bytes.count - i >= rowBytes * h else { throw Error.truncated }
            var data = [UInt8](repeating: 255, count: w * h)
            for y in 0..<h {
                let row = i + y * rowBytes
                for x in 0..<w where bytes[row + x / 8] & (0x80 >> UInt8(x % 8)) != 0 {
                    data[y * w + x] = 0 // PBM: 1 = black
                }
            }
            return Raster(width: w, height: h, channels: 1, data: data)
        }
        let channels: Int
        switch magic {
        case "P5": channels = 1
        case "P6": channels = 3
        default: throw Error.unsupported("magic \(magic)")
        }
        guard let w = Int(token()), let h = Int(token()), let maxVal = Int(token()) else {
            throw Error.unsupported("bad header")
        }
        guard maxVal == 255 else { throw Error.unsupported("maxval \(maxVal)") }
        i += 1 // single whitespace after maxval
        let count = w * h * channels
        guard bytes.count - i >= count else { throw Error.truncated }
        return Raster(width: w, height: h, channels: channels, data: Array(bytes[i..<(i + count)]))
    }

    public static func encode(_ raster: Raster) -> [UInt8] {
        let header = "\(raster.channels == 1 ? "P5" : "P6")\n\(raster.width) \(raster.height)\n255\n"
        return Array(header.utf8) + raster.data
    }

    public static func read(_ url: URL) throws -> Raster {
        try decode([UInt8](Data(contentsOf: url)))
    }

    public static func write(_ raster: Raster, to url: URL) throws {
        try Data(encode(raster)).write(to: url)
    }
}
