// Portions derived from Freefall (MIT). See NOTICE.
import LegacyCapture
import Testing

@Suite struct FrameGateTests {
    @Test func reportsGradualChangesAgainstTheLastChangedFrame() {
        var gate = FrameGate(threshold: 6)
        var grid = [UInt8](repeating: 80, count: FrameGate.cols * FrameGate.rows)
        let changedCell = 10 * FrameGate.cols + 9
        #expect(gate.feed(grid, width: 1280, height: 800) == [0, 0, 1280, 800])

        grid[changedCell] = 84
        #expect(gate.feed(grid, width: 1280, height: 800) == nil)
        grid[changedCell] = 88
        #expect(gate.feed(grid, width: 1280, height: 800) == [45, 50, 5, 5])
        #expect(gate.feed(grid, width: 1280, height: 800) == nil)
    }

    @Test func findsTheChangedRegion() {
        var gate = FrameGate()
        let w = 64, h = 40
        var pixels = [UInt8](repeating: 128, count: w * h * 4)
        func grid() -> [UInt8] { pixels.withUnsafeBytes { FrameGate.grid(bytes: $0.baseAddress!, width: w, height: h, bytesPerRow: w * 4) } }
        #expect(gate.feed(grid(), width: 1280, height: 800) == [0, 0, 1280, 800])  // first frame: all
        #expect(gate.feed(grid(), width: 1280, height: 800) == nil)  // unchanged
        // Paint the bottom-right quarter white.
        for y in 20..<40 { for x in 32..<64 { let o = (y * w + x) * 4; pixels[o] = 255; pixels[o + 1] = 255; pixels[o + 2] = 255 } }
        let r = gate.feed(grid(), width: 1280, height: 800)
        #expect(r != nil)
        #expect(r![0] >= 600 && r![1] >= 380)
    }

    @Test func seesAFewTypedCharacters() {
        // An 872 x 576 crop; three dark 2 px strokes (about one typed word in
        // a field) must register, and only near where they were drawn.
        let w = 872, h = 576
        var gate = FrameGate()
        var pixels = [UInt8](repeating: 240, count: w * h * 4)
        func grid() -> [UInt8] { pixels.withUnsafeBytes { FrameGate.grid(bytes: $0.baseAddress!, width: w, height: h, bytesPerRow: w * 4) } }
        _ = gate.feed(grid(), width: w, height: h)
        #expect(gate.feed(grid(), width: w, height: h) == nil)
        for stroke in 0..<3 {
            for y in 130..<150 { for x in (60 + stroke * 8)..<(62 + stroke * 8) { let o = (y * w + x) * 4; pixels[o] = 20; pixels[o + 1] = 20; pixels[o + 2] = 20 } }
        }
        let r = gate.feed(grid(), width: w, height: h)
        #expect(r != nil)
        // Overlaps the strokes (some 2 px strokes fall between sample points) and stays small.
        if let r { #expect(r[0] <= 78 && r[0] + r[2] >= 60 && r[1] <= 150 && r[1] + r[3] >= 130 && r[2] < 60 && r[3] < 40) }
    }

    @Test func resetTreatsTheNextFrameAsNew() {
        var gate = FrameGate()
        let grid = [UInt8](repeating: 10, count: FrameGate.cols * FrameGate.rows)
        _ = gate.feed(grid, width: 640, height: 400)
        #expect(gate.feed(grid, width: 640, height: 400) == nil)
        gate.reset()
        #expect(gate.feed(grid, width: 640, height: 400) == [0, 0, 640, 400])
    }
}
