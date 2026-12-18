import AppCore
import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Providers

/// Small in-memory images for the target mark: a solid colour encoded as
/// JPEG, and the colour of one pixel of a JPEG. Nothing is captured.
enum SyntheticImage {
    struct RGB: CustomStringConvertible {
        let r: Int, g: Int, b: Int
        var description: String { "rgb(\(r), \(g), \(b))" }
    }

    /// A solid blue image of the given size.
    static func jpeg(width: Int, height: Int) -> Data? {
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    static func frame(_ jpeg: Data, width: Int, height: Int, seq: UInt32 = 9) -> Frame {
        let display = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: Double(width), heightPt: Double(height), scale: 1)
        return Frame(
            seq: seq, jpeg: jpeg, width: width, height: height, capturedAt: 0,
            mapping: Mapping(shotW: width, shotH: height, display: display), changed: nil, windowCount: 1,
            frontApp: nil)
    }

    /// The colour at (x, y), top-left origin.
    static func pixel(_ jpeg: Data, x: Int, y: Int) -> RGB? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let w = image.width
        let h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn, x >= 0, y >= 0, x < w, y < h else { return nil }
        let i = (y * w + x) * 4
        return RGB(r: Int(bytes[i]), g: Int(bytes[i + 1]), b: Int(bytes[i + 2]))
    }
}

@Suite struct TargetMarkTests {
    @Test func drawsARedRingAtThePointAndLeavesTheRest() throws {
        let jpeg = try #require(SyntheticImage.jpeg(width: 400, height: 300))
        let frame = SyntheticImage.frame(jpeg, width: 400, height: 300)
        let marked = try #require(TargetMark.marked(frame, at: (100, 200)))
        let r = Int(TargetMark.radius(width: 400, height: 300))
        let centre = try #require(SyntheticImage.pixel(marked.jpeg, x: 100, y: 200))
        #expect(centre.r > 180 && centre.b < 120, "dot in the middle: \(centre)")
        for (x, y) in [(100 + r, 200), (100 - r - 1, 200), (100, 200 - r - 1), (100, 200 + r)] {
            let p = try #require(SyntheticImage.pixel(marked.jpeg, x: x, y: y))
            #expect(p.r > 180 && p.b < 120, "ring at \(x),\(y): \(p)")
        }
        // Top-left origin: the mirrored point (100, 100) is untouched.
        let mirrored = try #require(SyntheticImage.pixel(marked.jpeg, x: 100, y: 100))
        #expect(mirrored.b > 180 && mirrored.r < 80, "\(mirrored)")
        let corner = try #require(SyntheticImage.pixel(marked.jpeg, x: 390, y: 10))
        #expect(corner.b > 180 && corner.r < 80, "\(corner)")
        #expect(marked.width == 400 && marked.height == 300 && marked.seq == frame.seq)
    }

    @Test(arguments: [(-1, 10), (10, -1), (400, 10), (10, 300)])
    func pointsOutsideTheFrameAreNotMarked(_ x: Int, _ y: Int) throws {
        let jpeg = try #require(SyntheticImage.jpeg(width: 400, height: 300))
        #expect(TargetMark.marked(SyntheticImage.frame(jpeg, width: 400, height: 300), at: (x, y)) == nil)
    }

    @Test func bytesThatAreNoImageAreNotMarked() {
        let frame = SyntheticImage.frame(Data("not an image".utf8), width: 400, height: 300)
        #expect(TargetMark.marked(frame, at: (10, 10)) == nil)
    }
}
