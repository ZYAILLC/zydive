// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
@testable import LegacyCapture
import ScreenCaptureKit
import TestSupport
import Testing

/// Mutable state shared with the capturer's callbacks.
final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

/// Synthetic pictures and their decoded luma. Nothing here touches the screen.
enum Pixels {
    /// A white 160x120 pixel frame of an 80x60 pt area at (-240, 40), scale 2.
    static let area = DisplayGeometry(id: 1, x: -240, y: 40, widthPt: 80, heightPt: 60, scale: 2)
    static let field = CGRect(x: -220, y: 45, width: 20, height: 12)

    static func buffer(_ w: Int = 160, _ h: Int = 120, value: Int32 = 255) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), value, CVPixelBufferGetBytesPerRow(pixels) * h)
        CVPixelBufferUnlockBaseAddress(pixels, [])
        return pixels
    }

    static func white() throws -> CVPixelBuffer { try buffer() }

    /// A gray capture of `w` x `h` pixels whose luma at (x, y) is `f(x, y)`.
    static func image(_ w: Int, _ h: Int, _ f: (Int, Int) -> UInt8) -> CIImage {
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let v = f(x, y), o = (y * w + x) * 4
                px[o] = v
                px[o + 1] = v
                px[o + 2] = v
            }
        }
        let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                         provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return CIImage(cgImage: cg)
    }

    /// Decoded luma of a JPEG.
    static func luma(_ jpeg: Data) -> (w: Int, h: Int, px: [UInt8]) {
        let src = CGImageSourceCreateWithData(jpeg as CFData, nil)!
        let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        let w = cg.width, h = cg.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var out = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            out[i] = UInt8((Int(rgba[i * 4]) * 77 + Int(rgba[i * 4 + 1]) * 150 + Int(rgba[i * 4 + 2]) * 29) >> 8)
        }
        return (w, h, out)
    }

    /// Pixels brighter than 40 outside the window's box grown by `slack`,
    /// and the size of that outside area.
    static func litOutside(_ l: (w: Int, h: Int, px: [UInt8]), box: (Int, Int, Int, Int), slack: Int) -> (lit: Int, area: Int) {
        var lit = 0, area = 0
        for y in 0..<l.h {
            for x in 0..<l.w {
                if x >= box.0 - slack, x < box.2 + slack, y >= box.1 - slack, y < box.3 + slack { continue }
                area += 1
                if l.px[y * l.w + x] > 40 { lit += 1 }
            }
        }
        return (lit, area)
    }

    /// A worst-case capture around a dark-mode window: a bright drop shadow
    /// fading out over 24 px, the pointer half over the border, and bright
    /// "other" content everywhere else.
    static func scene(_ w: Int, _ h: Int, box: (Int, Int, Int, Int)) -> CIImage {
        image(w, h) { x, y in
            let inside = x >= box.0 && x < box.2 && y >= box.1 && y < box.3
            if inside {
                if x == box.0 || x == box.2 - 1 || y == box.1 || y == box.3 - 1 { return 120 }  // window edge highlight
                if y > box.1 + 40 && y < box.1 + 60 && x > box.0 + 40 && x < box.0 + 200 { return 235 }  // text
                return 35
            }
            if x >= box.2 && x < box.2 + 20 && y >= box.3 - 40 && y < box.3 - 10 { return 250 }  // pointer
            let d = max(box.0 - x, x - box.2 + 1, box.1 - y, y - box.3 + 1)
            return d <= 24 ? UInt8(200 - d * 4) : 220  // shadow, then other content
        }
    }
}

/// App-sharing masking on synthetic captures: whatever ScreenCaptureKit hands
/// over around the window (its drop shadow, the pointer, anything else), only
/// the window rectangles survive.
@Suite struct CaptureMaskTests {
    static let window = (x: 1052.0, y: 670.0, w: 420.0, h: 272.0)
    static let crop = DisplayGeometry(id: 1, x: 1044, y: 662, widthPt: 436, heightPt: 288, scale: 2)  // window + 8 pt
    static let full = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1512, heightPt: 982, scale: 2)

    @Test func shadowPointerAndEverythingElseAreMaskedInTheAppCrop() throws {
        let box = (16, 16, 856, 560)
        let out = try #require(ScreenCapturer.maskedJPEG(Pixels.scene(872, 576, box: box), windows: [Self.window], width: 872, height: 576,
                                                         area: Self.crop, quality: 0.7, context: CIContext()))
        #expect(out.windows == 1)
        let l = Pixels.luma(out.jpeg)
        #expect(l.w == 872 && l.h == 576)
        #expect(Pixels.litOutside(l, box: box, slack: 1).lit == 0)
        let g = Pixels.litOutside(l, box: box, slack: 4)
        #expect(g.lit == 0 && g.area > 0)
        #expect(l.px[66 * 872 + 100] > 200)  // the window itself survives
    }

    @Test func shadowPointerAndEverythingElseAreMaskedInTheFullFrame() throws {
        let k = 1280.0 / 1512.0
        let box = (Int(1052 * k), Int(670 * k), Int(1472 * k), Int(942 * k))
        let out = try #require(ScreenCapturer.maskedJPEG(Pixels.scene(1280, 831, box: box), windows: [Self.window], width: 1280, height: 831,
                                                         area: Self.full, quality: 0.7, context: CIContext()))
        #expect(Pixels.litOutside(Pixels.luma(out.jpeg), box: box, slack: 2).lit == 0)
    }

    @Test func noWindowInTheFrameMeansNoFrame() {
        let other = (x: 10.0, y: 10.0, w: 200.0, h: 100.0)  // far outside the crop
        #expect(ScreenCapturer.maskedJPEG(Pixels.image(872, 576) { _, _ in 220 }, windows: [other], width: 872, height: 576,
                                          area: Self.crop, quality: 0.7, context: CIContext()) == nil)
        #expect(ScreenCapturer.maskedJPEG(Pixels.image(872, 576) { _, _ in 220 }, windows: [], width: 872, height: 576,
                                          area: Self.crop, quality: 0.7, context: CIContext()) == nil)
    }

    /// A window 4 pt to the right of where a check measured it puts an 8 px
    /// strip of window into that check's border: the mask follows the window
    /// list it is given, nothing else.
    @Test func aWindowFourPointsOffTheMeasuredGeometryLightsAStrip() throws {
        let guardBox = (16, 16, 856, 560)
        let moved = (x: 1056.0, y: 670.0, w: 420.0, h: 272.0)
        let movedBox = (24, 16, 864, 560)
        let light = Pixels.image(872, 576) { x, y in
            x >= movedBox.0 && x < movedBox.2 && y >= movedBox.1 && y < movedBox.3 ? 230 : 220
        }
        let out = try #require(ScreenCapturer.maskedJPEG(light, windows: [moved], width: 872, height: 576, area: Self.crop, quality: 0.7,
                                                         context: CIContext()))
        let g = Pixels.litOutside(Pixels.luma(out.jpeg), box: guardBox, slack: 4)
        let share = Double(g.lit) / Double(g.area)
        #expect(share > 0.04 && share < 0.09)
        let dark = Pixels.image(872, 576) { x, y in x >= movedBox.0 && x < movedBox.2 && y >= movedBox.1 && y < movedBox.3 ? 35 : 220 }
        let d = try #require(ScreenCapturer.maskedJPEG(dark, windows: [moved], width: 872, height: 576, area: Self.crop, quality: 0.7,
                                                       context: CIContext()))
        #expect(Pixels.litOutside(Pixels.luma(d.jpeg), box: guardBox, slack: 4).lit < 50)
    }
}

/// The capturer's frame pipeline on synthetic pixel buffers: password-field
/// masking and holds, app binding, change gating and stream configuration.
@Suite struct CapturerPipelineTests {
    func capturer(_ options: CaptureOptions = CaptureOptions(), clock: any SessionClock = SystemSessionClock(),
                  frames: Box<[CapturedFrame]>) -> ScreenCapturer {
        let c = ScreenCapturer(options: options, clock: clock) { frames.value.append($0) }
        c.display = Pixels.area
        c.fullDisplay = Pixels.area
        return c
    }

    func hold(_ detail: String) -> CaptureMaskVerdict { .hold(CaptureMaskHold(reason: .cannotMask, detail: detail)) }

    @Test func screenFramesHideThePasswordFields() throws {
        let frames = Box<[CapturedFrame]>([])
        let scopes = Box<[CaptureMaskScope]>([])
        let c = capturer(frames: frames)
        c.secureFields = { scope in
            scopes.value.append(scope)
            // One field inside the frame, one half off its left edge, one off the frame, one NaN.
            return .mask([Pixels.field, CGRect(x: -250, y: 80, width: 20, height: 15),
                          CGRect(x: 500, y: 500, width: 50, height: 20), CGRect(x: -230, y: 50, width: CGFloat.nan, height: 10)])
        }
        c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        let frame = try #require(frames.value.first)
        let luma = Pixels.luma(frame.jpeg)
        #expect(luma.px[20 * 160 + 60] < 10)  // (-220, 45) pt -> (40, 10) px, 40x24 px
        #expect(luma.px[96 * 160 + 8] < 10)  // the visible part of the half-off field
        #expect(luma.px[96 * 160 + 60] > 240 && luma.px[5 * 160 + 150] > 240)
        guard case .screen = try #require(scopes.value.first) else {
            Issue.record("whole-screen capture must ask with the screen scope")
            return
        }
    }

    @Test func noFieldsLeavesTheFrameAsIs() {
        let img = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 120))
        #expect(ScreenCapturer.redacted(img, fields: [], width: 160, height: 120, area: Pixels.area) === img)
        let off = ScreenCapturer.redacted(img, fields: [CGRect(x: 0, y: 0, width: 10, height: 10)], width: 160, height: 120, area: Pixels.area)
        #expect(off.extent == img.extent)
    }

    @Test func withoutAMaskInstalledEveryFrameIsHeld() throws {
        let frames = Box<[CapturedFrame]>([])
        let c = capturer(frames: frames)
        for _ in 0..<3 { c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area) }
        #expect(frames.value.isEmpty)
    }

    @Test func heldFramesAreNotSentAndSayWhyOnce() throws {
        let frames = Box<[CapturedFrame]>([])
        let logs = Box<[String]>([])
        let c = capturer(frames: frames)
        c.onLog = { logs.value.append($0) }
        let verdict = Box(hold("frame held: focused password field has no bounds"))
        c.secureFields = { _ in verdict.value }
        for _ in 0..<3 { c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area) }
        #expect(frames.value.isEmpty)
        #expect(logs.value == ["frame held: focused password field has no bounds"])
        verdict.value = .mask([Pixels.field])
        c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        let frame = try #require(frames.value.first)
        #expect(Pixels.luma(frame.jpeg).px[20 * 160 + 60] < 10)
    }

    @Test func aLastingHoldIsReportedOncePerReasonAndClearedWhenFramesFlow() throws {
        let clock = ManualClock()
        let c = capturer(clock: clock, frames: Box([]))
        let reports = Box<[HoldReason?]>([])
        c.onHold = { why, _ in reports.value.append(why?.reason) }
        let verdict = Box(hold("no bounds"))
        c.secureFields = { _ in verdict.value }
        // Under the threshold (2 s): nothing reported yet.
        c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        #expect(reports.value.isEmpty && c.holdSince != nil)
        clock.advance(by: 2)
        for _ in 0..<3 { c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area) }
        #expect(reports.value == [.cannotMask])
        verdict.value = .hold(CaptureMaskHold(reason: .excludedAppVisible, detail: "never-look app on screen"))
        c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        #expect(reports.value == [.cannotMask, .excludedAppVisible])
        verdict.value = .mask([])
        c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        #expect(reports.value == [.cannotMask, .excludedAppVisible, nil] && c.holdSince == nil)
    }

    // MARK: App sharing

    static let app = TargetProcess(pid: 4242, startedAt: Date(timeIntervalSince1970: 1_800_000_000), bundleID: "com.example.notes")

    func appCapturer(frames: Box<[CapturedFrame]>, alive: Box<Bool>) -> ScreenCapturer {
        var o = CaptureOptions()
        o.app = Self.app
        let c = capturer(o, frames: frames)
        c.bound = Self.app
        c.processAlive = { $0 == Self.app && alive.value }
        c.secureFields = { _ in .mask([]) }
        // A 40x30 pt window in the middle of the 80x60 pt area.
        c.appWindows = { pid in pid == Self.app.pid ? [(x: -220, y: 55, w: 40, h: 30)] : [] }
        return c
    }

    @Test func appFramesShowOnlyTheBoundAppsWindows() throws {
        let frames = Box<[CapturedFrame]>([])
        let c = appCapturer(frames: frames, alive: Box(true))
        let scopes = Box<[CaptureMaskScope]>([])
        c.secureFields = { scopes.value.append($0); return .mask([]) }
        c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        let frame = try #require(frames.value.first)
        #expect(frame.windows == 1 && scopes.value == [.app(Self.app.pid)])
        let l = Pixels.luma(frame.jpeg)
        #expect(l.px[50 * 160 + 80] > 240)  // inside the window: (40..120, 30..90) px
        #expect(l.px[10 * 160 + 10] < 10 && l.px[100 * 160 + 150] < 10)  // everything else is black
        // The window gone (minimised, another Space): nothing is sent, not the rest of the screen.
        c.appWindows = { _ in [] }
        c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        #expect(frames.value.count == 1)
    }

    @Test func appFramesStopForGoodOnceTheProcessIsGone() throws {
        let frames = Box<[CapturedFrame]>([])
        let alive = Box(true)
        let c = appCapturer(frames: frames, alive: alive)
        let stops = Box<[CaptureStop]>([])
        c.onStop = { stops.value.append($0) }
        alive.value = false
        for _ in 0..<2 { c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area) }
        alive.value = true  // a new process with the same pid would not be the bound one; either way capture stays stopped
        c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        #expect(frames.value.isEmpty && stops.value == [.targetExited] && c.stopped)
    }

    @Test func withoutALivenessCheckAppFramesAreNeverSent() throws {
        let frames = Box<[CapturedFrame]>([])
        var o = CaptureOptions()
        o.app = Self.app
        let c = capturer(o, frames: frames)
        c.bound = Self.app
        c.secureFields = { _ in .mask([]) }
        c.appWindows = { _ in [(x: -240, y: 40, w: 80, h: 60)] }
        c.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        #expect(frames.value.isEmpty && c.stopped)
    }

    // MARK: Change gating and heartbeat

    @Test func unchangedPicturesAreOnlyResentAsHeartbeats() throws {
        let clock = ManualClock(start: 10)
        let frames = Box<[CapturedFrame]>([])
        let c = capturer(clock: clock, frames: frames)
        c.secureFields = { _ in .mask([]) }
        let gray = try Pixels.buffer(value: 128)
        c.process(gray, status: nil, displayTime: nil, captured: nil)
        #expect(frames.value.map(\.changedRect) == [[0, 0, 160, 120]])
        clock.advance(by: 0.5)
        c.process(gray, status: nil, displayTime: nil, captured: nil)
        c.process(gray, status: .idle, displayTime: nil, captured: nil)
        #expect(frames.value.count == 1)
        clock.advance(by: 0.5)
        c.process(gray, status: .idle, displayTime: nil, captured: nil)
        #expect(frames.value.count == 2 && frames.value[1].changedRect == [])  // heartbeat: same picture, new time
        c.process(try Pixels.buffer(value: 250), status: nil, displayTime: nil, captured: nil)
        #expect(frames.value.count == 3 && frames.value[2].changedRect == [0, 0, 160, 120])
        #expect(frames.value.map(\.seq) == [1, 2, 3])
        #expect(frames.value.map(\.ts) == [10, 11, 11])
        // Blank and suspended frames carry no picture at all.
        clock.advance(by: 5)
        c.process(gray, status: .blank, displayTime: nil, captured: nil)
        c.process(gray, status: .suspended, displayTime: nil, captured: nil)
        #expect(frames.value.count == 3)
    }

    @Test func framesOfAnotherGeometryAreDropped() throws {
        let frames = Box<[CapturedFrame]>([])
        let c = capturer(frames: frames)
        c.secureFields = { _ in .mask([]) }
        c.process(try Pixels.buffer(320, 240), status: nil, displayTime: nil, captured: nil)  // the size of another configuration
        #expect(frames.value.isEmpty)
        c.regionPending = true  // a region switch is being applied
        c.process(try Pixels.white(), status: nil, displayTime: nil, captured: nil)
        #expect(frames.value.isEmpty)
        c.regionPending = false
        c.regionSince = 1_000
        c.process(try Pixels.white(), status: nil, displayTime: 999, captured: nil)  // captured before the switch
        #expect(frames.value.isEmpty)
        c.process(try Pixels.white(), status: nil, displayTime: 1_001, captured: nil)
        #expect(frames.value.count == 1 && frames.value[0].display == Pixels.area)
    }

    @Test func theStreamConfigurationFollowsTheSettings() {
        let c = capturer(frames: Box([]))
        let full = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1512, heightPt: 982, scale: 2)
        c.fullDisplay = full
        let cfg = c.configuration(for: full)
        #expect(cfg.width == 1280 && cfg.height == 831)  // long edge 1280
        #expect(cfg.minimumFrameInterval == CMTime(value: 1, timescale: 4))  // 4 frames a second at most
        #expect(cfg.showsCursor)
        #expect(cfg.sourceRect.isEmpty || cfg.sourceRect.isNull || cfg.sourceRect == CGRect(x: 0, y: 0, width: 1512, height: 982))
        let crop = DisplayGeometry(id: 1, x: 1044, y: 662, widthPt: 436, heightPt: 288, scale: 2)
        let cropped = c.configuration(for: crop)
        #expect(cropped.width == 872 && cropped.height == 576)
        #expect(cropped.sourceRect == CGRect(x: 1044, y: 662, width: 436, height: 288))
        c.setFrameRate(10)  // briefly faster after an action
        #expect(c.configuration(for: full).minimumFrameInterval == CMTime(value: 1, timescale: 10))
        c.setFrameRate(4)
        #expect(c.configuration(for: full).minimumFrameInterval == CMTime(value: 1, timescale: 4))
        c.queue.sync {}
    }

    @Test func aCropOnASecondaryDisplayIsRelativeToThatDisplay() {
        let c = capturer(frames: Box([]))
        let left = DisplayGeometry(id: 2, x: -1920, y: -100, widthPt: 1920, heightPt: 1080, scale: 1)
        c.fullDisplay = left
        let crop = DisplayGeometry(id: 2, x: -1808, y: -8, widthPt: 616, heightPt: 416, scale: 1)
        #expect(c.configuration(for: crop).sourceRect == CGRect(x: 112, y: 92, width: 616, height: 416))
    }
}

/// When the stream goes quiet, a watchdog asks for one fresh screenshot and
/// handles it like a stream frame.
@Suite struct QuietStreamTests {
    final class Record: @unchecked Sendable {
        var frames: [CapturedFrame] = []
        var asked = 0
        var pending: ((CVPixelBuffer?) -> Void)?
    }

    /// A capturer on the 80x60 pt area, nothing to mask, whose stream and
    /// last frame are both `quiet` seconds old.
    func capturer(quiet: Double, answer: Bool = true) throws -> (ScreenCapturer, Record) {
        let box = Record()
        let c = ScreenCapturer(options: CaptureOptions(), clock: SystemSessionClock()) { box.frames.append($0) }
        c.display = Pixels.area
        c.fullDisplay = Pixels.area
        c.secureFields = { _ in .mask([]) }
        let now = c.clock.now()
        c.lastCallback = now - quiet
        c.lastSent = now - quiet
        let pb = try Pixels.white()
        let sizes = Box<[Int]>([])
        c.snapshot = { cfg, done in
            box.asked += 1
            sizes.value.append(cfg.width * 1000 + cfg.height)
            if answer { done(pb) } else { box.pending = done }
        }
        return (c, box)
    }

    /// Wait until what the capture queue was given has run.
    func drain(_ c: ScreenCapturer) { c.queue.sync {} }

    @Test func aSilentStreamGetsAFreshPictureAsAHeartbeat() throws {
        let (c, box) = try capturer(quiet: 1.5)
        let before = c.clock.now()
        c.quietTick()
        drain(c)
        #expect(box.asked == 1)
        let frame = try #require(box.frames.first)
        // Dated no earlier than the request: new pixels, not an old frame re-stamped.
        let captured = try #require(frame.captured)
        #expect(captured >= before && captured <= frame.ts)
        #expect(c.framesSeen == 1 && c.framesSent == 1)
        c.quietTick()
        drain(c)
        #expect(box.asked == 1 && box.frames.count == 1)
    }

    @Test func aStreamThatCallsBackOrJustSentNeedsNoSnapshot() throws {
        let (c, box) = try capturer(quiet: 1.5)
        c.lastCallback = c.clock.now()
        c.quietTick()
        let (d, dbox) = try capturer(quiet: 1.5)
        d.lastSent = d.clock.now()
        d.quietTick()
        let (e, ebox) = try capturer(quiet: 0.2)
        e.quietTick()
        drain(c)
        drain(d)
        drain(e)
        #expect(box.asked == 0 && dbox.asked == 0 && ebox.asked == 0)
    }

    @Test func oneRequestAtATimeAndACallbackMeanwhileWins() throws {
        let (c, box) = try capturer(quiet: 1.5, answer: false)
        c.quietTick()
        c.quietTick()
        #expect(box.asked == 1)
        let pb = try Pixels.white()
        c.lastCallback = c.clock.now()
        box.pending?(pb)
        drain(c)
        #expect(box.frames.isEmpty && !c.snapshotPending)
    }

    @Test func theSnapshotGoesThroughTheSameMaskAndHolds() throws {
        let (c, box) = try capturer(quiet: 1.5)
        c.secureFields = { _ in .hold(CaptureMaskHold(reason: .cannotMask, detail: "focused field unknown")) }
        c.quietTick()
        drain(c)
        #expect(box.asked == 1 && box.frames.isEmpty)
        let (s, sbox) = try capturer(quiet: 1.5)
        s.stop()
        s.quietTick()
        drain(s)
        #expect(sbox.asked == 0 && sbox.frames.isEmpty)
        let (f, fbox) = try capturer(quiet: 1.5)
        f.snapshot = { _, done in
            fbox.asked += 1
            done(nil)
        }
        f.quietTick()
        drain(f)
        #expect(fbox.asked == 1 && fbox.frames.isEmpty && !f.snapshotPending)
    }
}

/// This app's own windows in whole-display frames.
@Suite(.serialized) struct OwnWindowsTests {
    @Test func ownWindowsAreLeftOutAndDrawingsOnlyWhenAllowed() {
        let hidden = OwnWindowFilter.choose(includeOwn: false, drawVisible: false, drawWindows: [7, 8])
        #expect(hidden == .excludeApp(except: []))
        #expect(!hidden.shows(7, isOurs: true) && !hidden.shows(3, isOurs: true) && hidden.shows(3, isOurs: false))
        let explaining = OwnWindowFilter.choose(includeOwn: false, drawVisible: true, drawWindows: [7, 8])
        #expect(explaining == .excludeApp(except: [7, 8]))
        #expect(explaining.shows(7, isOurs: true) && !explaining.shows(3, isOurs: true))
    }

    @Test func drawingsAreHiddenFromTheModelUntilTheOverlaySaysOtherwise() async {
        #expect(OwnWindows.drawLayer().visible == false)
        let posts = Box(0)
        let token = NotificationCenter.default.addObserver(forName: OwnWindows.drawWindowsChanged, object: nil, queue: nil) { _ in
            posts.value += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }
        OwnWindows.setDrawWindows([5], visible: true)
        OwnWindows.setDrawWindows([5], visible: true)  // no change: no rebuild
        #expect(OwnWindows.drawLayer() == ([5], true))
        OwnWindows.setDrawWindows([], visible: false)
        #expect(posts.value == 2 && OwnWindows.drawLayer().visible == false)
    }
}
