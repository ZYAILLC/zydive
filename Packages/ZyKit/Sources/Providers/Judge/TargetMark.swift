import AppCore
import CoreGraphics
import Foundation
import ImageIO

/// Draws the target point of a risk question onto a copy of the frame: a red
/// ring with a white outline and a dot in the middle, so the judge sees
/// where the action lands. The frame is already masked; the mark is drawn on
/// top and never uncovers anything.
enum TargetMark {
    /// The frame with the mark at `point` (frame pixels), or nil when the
    /// point lies outside the frame or the image cannot be read or written.
    static func marked(_ frame: Frame, at point: (x: Int, y: Int)) -> Frame? {
        guard frame.width > 0, frame.height > 0, point.x >= 0, point.y >= 0, point.x < frame.width,
            point.y < frame.height,
            let jpeg = draw(on: frame.jpeg, at: point, frameWidth: frame.width, frameHeight: frame.height)
        else { return nil }
        return Frame(
            seq: frame.seq, jpeg: jpeg, width: frame.width, height: frame.height, capturedAt: frame.capturedAt,
            mapping: frame.mapping, changed: frame.changed, windowCount: frame.windowCount, frontApp: frame.frontApp)
    }

    /// Ring radius in image pixels for an image of this size.
    static func radius(width: Int, height: Int) -> CGFloat {
        max(10, CGFloat(min(width, height)) / 40)
    }

    static let jpegQuality = 0.8

    static func draw(on jpeg: Data, at point: (x: Int, y: Int), frameWidth: Int, frameHeight: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
            CGImageSourceGetCount(source) > 0,
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let w = image.width
        let h = image.height
        guard w > 0, h > 0,
            let context = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Frame pixels to image pixels (the same unless the image was scaled),
        // and top-left origin to Core Graphics' bottom-left.
        let x = (CGFloat(point.x) + 0.5) * CGFloat(w) / CGFloat(frameWidth)
        let y = CGFloat(h) - (CGFloat(point.y) + 0.5) * CGFloat(h) / CGFloat(frameHeight)
        let r = radius(width: w, height: h)
        let ring = CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let red = CGColor(srgbRed: 1, green: 0.1, blue: 0.1, alpha: 1)

        context.setStrokeColor(white)
        context.setLineWidth(max(5, r / 3))
        context.strokeEllipse(in: ring)
        context.setStrokeColor(red)
        context.setLineWidth(max(3, r / 5))
        context.strokeEllipse(in: ring)
        let dot = max(2, r / 5)
        context.setFillColor(red)
        context.fillEllipse(in: CGRect(x: x - dot, y: y - dot, width: 2 * dot, height: 2 * dot))

        guard let markedImage = context.makeImage() else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, markedImage, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }
}
