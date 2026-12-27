#if canImport(Vision) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ScorePrepCore
import Vision

/// Reads a song's title from its first page with Vision, to suggest it for the cover (Feature C).
public enum SongTitleReader {
    /// Vision blocks while it works, so requests run here, off Swift concurrency's thread pool
    /// (see `PageNumberReader`).
    private static let queue = DispatchQueue(label: "score-prep.song-title-reader", qos: .utility)

    /// The title of the song that starts on page `page` of the PDF at `url`; nil if none was found.
    public static func read(_ url: URL, page: Int) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try readNow(url, page: page) }) }
        }
    }

    /// Reads synchronously, on the caller's thread. Don't call it from a concurrency task.
    static func readNow(_ url: URL, page: Int) throws -> String? {
        guard case .image(let image) = try ScanPDF(url: url).content(ofPage: page) else { return nil }
        let gray = try PageImageCodec.decode(image).grayscale()
        // Only the top of the page: titles are there, and it's faster.
        let height = max(1, gray.height * 3 / 10)
        guard let provider = CGDataProvider(data: Data(gray.data[0..<gray.width * height]) as CFData),
              let top = CGImage(width: gray.width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                bytesPerRow: gray.width, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil,
                                shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: top, options: [:]).perform([request])
        let scale = Double(height) / Double(gray.height)
        return SongTitle.suggest((request.results ?? []).compactMap { o in
            o.topCandidates(1).first.map {
                SongTitle.Line(text: $0.string, midY: (1 - o.boundingBox.midY) * scale,
                               height: o.boundingBox.height * scale, confidence: Double($0.confidence))
            }
        })
    }
}
#endif
