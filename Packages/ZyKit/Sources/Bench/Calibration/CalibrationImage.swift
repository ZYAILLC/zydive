import AppCore
import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// The built-in calibration picture: 1280 × 800 pixels with nine numbered
/// buttons spread over it. It is drawn here, never captured, so calibrating
/// a model sends nothing of the user's screen.
///
/// The buttons sit at irregular places, none near the top-left corner, so
/// reading a reply as pixels or as a 0–1000 grid gives clearly different
/// points (at least 48 pixels apart for every button).
public enum CalibrationImage {
    public static let width = 1280
    public static let height = 800
    public static let buttonWidth = 132
    public static let buttonHeight = 60

    /// Centres of buttons 1 to 9, in pixels from the top-left.
    public static let centers: [(x: Int, y: Int)] = [
        (180, 120), (640, 90), (1100, 150),
        (300, 400), (760, 360), (1050, 470),
        (160, 690), (560, 640), (980, 700),
    ]

    /// Button `number` (1...9) as a rectangle.
    public static func rect(_ number: Int) -> PixelRect {
        let c = centers[number - 1]
        return PixelRect(x: c.x - buttonWidth / 2, y: c.y - buttonHeight / 2, width: buttonWidth, height: buttonHeight)
    }

    /// The picture as JPEG bytes.
    public static func jpeg(quality: Double = 0.85) -> Data? {
        guard let image = render() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// The picture as a frame: mapped one to one onto a display of the same
    /// size, no app in front.
    public static func frame(seq: UInt32 = 1) -> Frame? {
        guard let bytes = jpeg() else { return nil }
        let display = DisplayGeometry(id: 0, x: 0, y: 0, widthPt: Double(width), heightPt: Double(height), scale: 1)
        return Frame(
            seq: seq, jpeg: bytes, width: width, height: height, capturedAt: 0,
            mapping: Mapping(shotW: width, shotH: height, display: display), changed: nil, windowCount: 1,
            frontApp: nil)
    }

    /// Draws the picture.
    static func render() -> CGImage? {
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // Background.
        context.setFillColor(CGColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 30, nil)
        for number in 1...centers.count {
            let r = rect(number)
            // Core Graphics counts y from the bottom.
            let box = CGRect(x: r.x, y: height - r.y - r.height, width: r.width, height: r.height)
            context.setFillColor(CGColor(srgbRed: 0.18, green: 0.44, blue: 0.87, alpha: 1))
            context.addPath(CGPath(roundedRect: box, cornerWidth: 10, cornerHeight: 10, transform: nil))
            context.fillPath()
            let attributes: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
            ]
            let text = CFAttributedStringCreate(nil, "\(number)" as CFString, attributes as CFDictionary)!
            let line = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            context.textPosition = CGPoint(
                x: box.midX - bounds.width / 2 - bounds.minX, y: box.midY - bounds.height / 2 - bounds.minY)
            CTLineDraw(line, context)
        }
        return context.makeImage()
    }
}
