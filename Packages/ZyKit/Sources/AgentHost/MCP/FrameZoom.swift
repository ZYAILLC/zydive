import AppCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// `zydive_look` with `zoom`: a part of the (already masked) frame, enlarged
/// so its long edge is at most `maxEdge` pixels and at most `maxScale`
/// times its size. Coordinates for actions stay those of the whole frame.
enum FrameZoom {
    static let maxEdge = 1280
    static let maxScale = 4.0

    /// The region inside the frame; nil when it is empty or outside.
    static func clamp(_ r: PixelRect, width: Int, height: Int) -> PixelRect? {
        let x0 = max(0, r.x)
        let y0 = max(0, r.y)
        let x1 = min(width, r.x + r.width)
        let y1 = min(height, r.y + r.height)
        guard x1 - x0 >= 8, y1 - y0 >= 8 else { return nil }
        return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// JPEG of `region` of the frame's image; nil when the image cannot be
    /// read or the region is outside it.
    static func crop(_ jpeg: Data, frameWidth: Int, frameHeight: Int, region: PixelRect) -> Data? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let r = clamp(region, width: frameWidth, height: frameHeight)
        else { return nil }
        // The image may be larger than the frame's pixel size; scale the region.
        let sx = Double(image.width) / Double(max(1, frameWidth))
        let sy = Double(image.height) / Double(max(1, frameHeight))
        let rect = CGRect(x: Double(r.x) * sx, y: Double(r.y) * sy, width: Double(r.width) * sx, height: Double(r.height) * sy)
            .integral
        guard let part = image.cropping(to: rect) else { return nil }
        let long = Double(max(part.width, part.height))
        let scale = min(maxScale, Double(maxEdge) / max(1, long))
        let w = max(1, Int((Double(part.width) * scale).rounded()))
        let h = max(1, Int((Double(part.height) * scale).rounded()))
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let scaled = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, scaled, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
