/// An 8-bit image with 1 (gray) or 3 (RGB, interleaved) channels, stored row by row.
/// 0 is black and 255 is white.
public struct Raster: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let channels: Int
    public var data: [UInt8]

    public init(width: Int, height: Int, channels: Int, data: [UInt8]) {
        precondition(channels == 1 || channels == 3, "Raster supports 1 or 3 channels")
        precondition(data.count == width * height * channels, "Raster data size mismatch")
        self.width = width
        self.height = height
        self.channels = channels
        self.data = data
    }

    public init(width: Int, height: Int, channels: Int, fill: UInt8 = 255) {
        self.init(width: width, height: height, channels: channels,
                  data: [UInt8](repeating: fill, count: width * height * channels))
    }

    /// Luma (Rec. 601) as a single-channel raster. Returns self if already gray.
    public func grayscale() -> Raster {
        if channels == 1 { return self }
        var out = [UInt8](repeating: 0, count: width * height)
        data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for i in 0..<(width * height) {
                    let r: Int = Int(src[3 * i]) * 299
                    let g: Int = Int(src[3 * i + 1]) * 587
                    let b: Int = Int(src[3 * i + 2]) * 114
                    dst[i] = UInt8((r + g + b + 500) / 1000)
                }
            }
        }
        return Raster(width: width, height: height, channels: 1, data: out)
    }

    /// A 3-channel copy (gray is replicated).
    public func rgb() -> Raster {
        if channels == 3 { return self }
        var out = [UInt8](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            out[3 * i] = data[i]; out[3 * i + 1] = data[i]; out[3 * i + 2] = data[i]
        }
        return Raster(width: width, height: height, channels: 3, data: out)
    }
}

/// A binary image: 1 = ink, 0 = background.
public struct BitMask: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public var bits: [UInt8]

    public init(width: Int, height: Int, bits: [UInt8]) {
        precondition(bits.count == width * height)
        self.width = width
        self.height = height
        self.bits = bits
    }

    public init(width: Int, height: Int) {
        self.init(width: width, height: height, bits: [UInt8](repeating: 0, count: width * height))
    }

    @inlinable public subscript(x: Int, y: Int) -> Bool {
        get { bits[y * width + x] != 0 }
        set { bits[y * width + x] = newValue ? 1 : 0 }
    }

    public var inkCount: Int { bits.reduce(0) { $0 + Int($1) } }
}
