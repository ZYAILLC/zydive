import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes a JPEG small enough for a service with a size limit: encoded
/// again at lower quality, then at a smaller size, until it fits.
enum JPEGFit {
    /// (longest edge in pixels; nil keeps the size, quality) in the order tried.
    static let steps: [(edge: Int?, quality: Double)] = [
        (nil, 0.6), (nil, 0.4), (1024, 0.5), (1024, 0.35), (768, 0.4), (640, 0.3),
    ]

    /// `jpeg` when it fits; otherwise the first smaller encoding that does;
    /// nil when it cannot be read or nothing fits.
    static func fit(_ jpeg: Data, maxBytes: Int) -> Data? {
        if jpeg.count <= maxBytes { return jpeg }
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        for step in steps {
            guard let image = image(source, edge: step.edge), let data = encode(image, quality: step.quality) else { continue }
            if data.count <= maxBytes { return data }
        }
        return nil
    }

    private static func image(_ source: CGImageSource, edge: Int?) -> CGImage? {
        guard let edge else { return CGImageSourceCreateImageAtIndex(source, 0, nil) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: edge,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func encode(_ image: CGImage, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
