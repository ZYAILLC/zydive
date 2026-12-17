import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct TestButton: Codable, Sendable {
    public var label: String
    public var x: Int, y: Int, w: Int, h: Int // top-left origin, pixels
    public var centerX: Int { x + w / 2 }
    public var centerY: Int { y + h / 2 }
    public func contains(_ px: Int, _ py: Int) -> Bool { px >= x && px < x + w && py >= y && py < y + h }
}

/// A synthetic app window rendered off-screen with CoreGraphics. It is used
/// instead of a real screenshot, so no part of the user's desktop is sent.
public struct TestWindow: Sendable {
    public let width: Int
    public let height: Int
    public let buttons: [TestButton]
    public let jpeg: Data

    public var dataURL: String { "data:image/jpeg;base64," + jpeg.base64EncodedString() }

    public static func render(width: Int = 1280, height: Int = 800, quality: Double = 0.8) -> TestWindow {
        let s = Double(width) / 1280.0
        func sc(_ v: Int) -> Int { Int((Double(v) * s).rounded()) }
        let spec: [(String, Int, Int, Int, Int)] = [
            ("New", 24, 64, 88, 34), ("Open", 124, 64, 88, 34), ("Save", 224, 64, 88, 34),
            ("Export", 324, 64, 100, 34), ("Share", 436, 64, 96, 34),
            ("Settings", 1120, 64, 132, 34),
            ("Help", 40, 720, 88, 36), ("Cancel", 960, 720, 120, 36), ("Print", 1096, 720, 156, 36),
        ]
        let buttons = spec.map { TestButton(label: $0.0, x: sc($0.1), y: sc($0.2), w: sc($0.3), h: sc($0.4)) }

        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        // CoreGraphics has a bottom-left origin; convert from top-left rects.
        func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> CGRect {
            CGRect(x: x, y: height - y - h, width: w, height: h)
        }
        func fill(_ r: CGRect, _ g: CGFloat, radius: CGFloat = 0) {
            ctx.setFillColor(CGColor(gray: g, alpha: 1))
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }
        func text(_ str: String, _ x: Int, _ y: Int, size: CGFloat, bold: Bool = false, gray: CGFloat = 0.1, centerIn w: Int? = nil) {
            let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size * CGFloat(s), nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: gray, alpha: 1),
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: str, attributes: attrs))
            let lw = CTLineGetTypographicBounds(line, nil, nil, nil)
            let ox = w.map { Double(x) + (Double($0) - lw) / 2 } ?? Double(x)
            ctx.textPosition = CGPoint(x: ox, y: Double(height - y))
            CTLineDraw(line, ctx)
        }

        fill(CGRect(x: 0, y: 0, width: width, height: height), 0.93)
        fill(rect(0, 0, width, sc(48)), 0.86) // title bar
        for (i, g) in [0.55, 0.65, 0.75].enumerated() {
            fill(rect(sc(18 + i * 22), sc(17), sc(14), sc(14)), CGFloat(g), radius: CGFloat(sc(7)))
        }
        text("Ledgerly — Q3 Report", sc(540), sc(30), size: 15, bold: true, gray: 0.25)
        fill(rect(0, sc(48), width, sc(66)), 0.97) // toolbar
        fill(rect(sc(24), sc(130), sc(1232), sc(570)), 1.0, radius: CGFloat(sc(8))) // document
        let rows = ["Revenue           1,204,330", "Cost of sales       612,040", "Gross margin        592,290",
                    "Operating costs     301,118", "Net income          291,172"]
        text("Quarterly summary", sc(60), sc(180), size: 22, bold: true)
        for (i, r) in rows.enumerated() { text(r, sc(60), sc(230 + i * 40), size: 17, gray: 0.3) }
        for b in buttons {
            fill(rect(b.x, b.y, b.w, b.h), 0.80, radius: CGFloat(sc(7)))
            fill(rect(b.x + 1, b.y + 1, b.w - 2, b.h - 2), 0.99, radius: CGFloat(sc(6)))
            text(b.label, b.x, b.y + b.h / 2 + sc(6), size: 15, centerIn: b.w)
        }

        let image = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return TestWindow(width: width, height: height, buttons: buttons, jpeg: out as Data)
    }
}
