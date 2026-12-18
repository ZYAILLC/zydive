import AppCore
import CoreGraphics
import Foundation
import Synchronization
import TestSupport

@testable import MacBridge

// Fakes for the drawing layer: displays, surfaces, followed windows and
// elements, the window locator, and an offscreen bitmap to read pixels from.

/// Three displays: the main one (Retina), one to its left (negative x) and
/// one above it (negative y), in Quartz global points.
enum FakeDisplays {
    static let main = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1512, heightPt: 982, scale: 2)
    static let left = DisplayGeometry(id: 2, x: -1920, y: -98, widthPt: 1920, heightPt: 1080, scale: 1)
    static let above = DisplayGeometry(id: 3, x: 200, y: -1440, widthPt: 2560, heightPt: 1440, scale: 2)
    static let all = [main, left, above]
}

@MainActor final class FakeScreens: DrawScreens {
    var list: [DisplayGeometry]
    init(_ list: [DisplayGeometry] = FakeDisplays.all) { self.list = list }
    func displays() -> [DisplayGeometry] { list }
    var mainHeight: Double { list.first?.heightPt ?? 0 }
}

@MainActor final class FakeSurface: DrawSurface {
    let display: DisplayGeometry
    let windowID: UInt32
    let appKitFrame: CGRect
    let scene: @MainActor () -> DrawScene?
    var shown = false
    var removed = false
    var redraws = 0

    init(display: DisplayGeometry, windowID: UInt32, appKitFrame: CGRect, scene: @escaping @MainActor () -> DrawScene?) {
        self.display = display
        self.windowID = windowID
        self.appKitFrame = appKitFrame
        self.scene = scene
    }

    func show() { shown = true }
    func redraw() { redraws += 1 }
    func remove() { removed = true }
}

@MainActor final class FakeSurfaceMaker: DrawSurfaceMaker {
    var made: [FakeSurface] = []
    private var next: UInt32 = 100

    func make(for display: DisplayGeometry, mainHeight: Double, scene: @escaping @MainActor () -> DrawScene?) -> any DrawSurface {
        next += 1
        let s = FakeSurface(
            display: display, windowID: next, appKitFrame: DrawPanel.frame(for: display, mainHeight: mainHeight), scene: scene)
        made.append(s)
        return s
    }

    var live: [FakeSurface] { made.filter { !$0.removed } }
}

/// A window or element whose frame the test moves (a fake window mover).
final class FakeFollow: DrawFollowTarget {
    let key: UInt32
    private let state: Mutex<FollowRead>
    private let count = Mutex(0)

    init(key: UInt32, frame: CGRect) {
        self.key = key
        state = Mutex(.frame(frame))
    }

    func read() -> FollowRead {
        count.withLock { $0 += 1 }
        return state.withLock { $0 }
    }

    var reads: Int { count.withLock { $0 } }

    func set(_ r: FollowRead) { state.withLock { $0 = r } }

    func move(dx: Double, dy: Double) {
        state.withLock { s in
            if case .frame(let f) = s { s = .frame(f.offsetBy(dx: dx, dy: dy)) }
        }
    }

    var frame: CGRect? {
        if case .frame(let f) = state.withLock({ $0 }) { return f }
        return nil
    }
}

/// Answers "which window is under this point" from a fixed list, and records the questions.
final class FakeLocator: DrawWindowLocator {
    private let windows: [(CGRect, FakeFollow)]
    private let asked = Mutex<[CGPoint]>([])

    init(_ windows: [(CGRect, FakeFollow)] = []) { self.windows = windows }

    func window(at p: CGPoint, pid: pid_t?) -> (any DrawFollowTarget)? {
        asked.withLock { $0.append(p) }
        return windows.first { $0.0.contains(p) }?.1
    }

    var questions: [CGPoint] { asked.withLock { $0 } }
}

@MainActor final class OverlayRig {
    let clock = ManualClock(start: 100)
    let screens: FakeScreens
    let maker = FakeSurfaceMaker()
    var reduce = false
    var pointer = CGPoint(x: 700, y: 400)
    var published: [([UInt32], Bool)] = []
    var notices: [DrawNotice] = []
    let overlay: DrawOverlay

    init(displays: [DisplayGeometry] = FakeDisplays.all, locator: FakeLocator = FakeLocator()) {
        let screens = FakeScreens(displays)
        self.screens = screens
        let box = RigBox()
        overlay = DrawOverlay(
            clock: clock, screens: screens, maker: maker, locator: locator,
            reduceMotion: { box.rig?.reduce ?? false }, pointerLocation: { box.rig?.pointer ?? .zero },
            publish: { ids, visible in box.rig?.published.append((ids, visible)) }, runsTimer: false)
        box.rig = self
        overlay.onNotice = { [weak self] n in self?.notices.append(n) }
    }

    func advance(_ s: Double) {
        clock.advance(by: s)
        overlay.tick()
    }
}

@MainActor final class RigBox {
    weak var rig: OverlayRig?
}

/// A drawing command with the given geometry.
func cmd(_ shape: DrawCommand.Shape, _ build: (inout DrawCommand) -> Void = { _ in }) -> DrawCommand {
    var d = DrawCommand(shape: shape)
    build(&d)
    return d
}

/// A one-to-one mapping (one screenshot pixel per point) for a display.
func unitMapping(_ d: DisplayGeometry) -> Mapping {
    Mapping(shotW: Int(d.widthPt), shotH: Int(d.heightPt), display: d)
}

// MARK: - Offscreen pixels

struct RGBA: Equatable, CustomStringConvertible {
    var r: Int, g: Int, b: Int, a: Int

    init(_ r: Int, _ g: Int, _ b: Int, _ a: Int = 255) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    init(hex: UInt32, a: Int = 255) {
        self.init(Int((hex >> 16) & 0xFF), Int((hex >> 8) & 0xFF), Int(hex & 0xFF), a)
    }

    var description: String { "(\(r), \(g), \(b), a \(a))" }

    /// Colour and alpha each within `tolerance`.
    func near(_ o: RGBA, _ tolerance: Int = 4) -> Bool {
        abs(r - o.r) <= tolerance && abs(g - o.g) <= tolerance && abs(b - o.b) <= tolerance && abs(a - o.a) <= tolerance
    }

    var clear: Bool { a <= 2 }
}

/// A scene rendered into an sRGB bitmap the way a panel draws it.
struct Bitmap {
    let width: Int
    let height: Int
    let scale: Double
    let bounds: CGRect
    let bytes: [UInt8]

    init(_ scene: DrawScene, scale: Double = 1) {
        self.scale = scale
        bounds = scene.bounds
        width = Int(scene.bounds.width * scale)
        height = Int(scene.bounds.height * scale)
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Y down, one unit per point, as the panel's flipped view.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        DrawRenderer.render(scene, in: ctx)
        let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
        bytes = Array(UnsafeBufferPointer(start: data, count: width * height * 4))
    }

    /// The pixel at global point (x, y), un-premultiplied.
    func at(_ x: Double, _ y: Double) -> RGBA {
        let px = Int(((x - bounds.minX) * scale).rounded(.down)), py = Int(((y - bounds.minY) * scale).rounded(.down))
        guard px >= 0, py >= 0, px < width, py < height else { return RGBA(0, 0, 0, 0) }
        let i = (py * width + px) * 4
        let a = Int(bytes[i + 3])
        guard a > 0 else { return RGBA(0, 0, 0, 0) }
        func un(_ v: UInt8) -> Int { min(255, Int((Double(v) * 255 / Double(a)).rounded())) }
        return RGBA(un(bytes[i]), un(bytes[i + 1]), un(bytes[i + 2]), a)
    }

    /// Pixels in `rect` (global points) that pass `test`.
    func count(in rect: CGRect, where test: (RGBA) -> Bool) -> Int {
        var n = 0
        var y = rect.minY
        while y < rect.maxY {
            var x = rect.minX
            while x < rect.maxX {
                if test(at(x, y)) { n += 1 }
                x += 1 / scale
            }
            y += 1 / scale
        }
        return n
    }
}

enum Ink {
    static let primary = RGBA(hex: DrawColor.primary)
    static let accent = RGBA(hex: DrawColor.accent)
    static let white = RGBA(255, 255, 255)
    static let red = RGBA(hex: 0xFF3B30)
}
