import AppCore
import CoreGraphics
import CoreVideo
import Foundation
@testable import LegacyCapture
@testable import MacBridge
import TestSupport
import Testing

/// The capturer and the password mask together, on synthetic pictures and a
/// pretend Mac: a password field that appears between two pictures is black
/// on the first picture that shows it. Nothing here touches the screen.
@Suite struct MaskedPictureTests {
    static let app = TargetProcess(pid: 4242, startedAt: Date(timeIntervalSince1970: 1_800_000_000), bundleID: "com.example.browser")

    /// An app-sharing capturer on the 80x60 pt test area whose one window
    /// fills it, wired to `mask` the way the live backend wires it.
    func capturer(_ mask: PasswordMask, clock: ManualClock, frames: Box<[CapturedFrame]>) -> ScreenCapturer {
        var o = CaptureOptions()
        o.app = Self.app
        let c = ScreenCapturer(options: o, clock: clock) { frames.value.append($0) }
        c.display = Pixels.area
        c.fullDisplay = Pixels.area
        c.bound = Self.app
        c.processAlive = { $0 == Self.app }
        c.appWindows = { _ in [(x: -240, y: 40, w: 80, h: 60)] }
        c.contentChanged = { mask.contentChanged() }
        c.secureFields = { scope in
            switch mask.verdict(FrameMaskScope(scope)) {
            case .mask(let rects): .mask(rects)
            case .hold(let reason, let detail): .hold(CaptureMaskHold(reason: reason, detail: detail))
            }
        }
        return c
    }

    func passwordMask(_ mac: FakeMaskMac) -> PasswordMask {
        let focus = SecureFieldMask()
        focus.trusted = { true }
        focus.focused = { _ in .none }
        let guardian = NeverLookGuard(list: NeverLookList(bundleIDs: []), registry: ExcludedProcesses(), running: { [] },
                                      lookup: { _ in nil }, notifications: NotificationCenter())
        return PasswordMask(focus: focus, neverLook: guardian, environment: mac.environment)
    }

    /// The page in the shared app shows a password field a moment after the
    /// last picture; no time passes on the clock. The next picture is black
    /// over the field, because its new pixels make the mask scan again first.
    @Test func aPasswordFieldThatAppearsBetweenTwoPicturesIsBlackOnTheSecond() throws {
        let mac = FakeMaskMac()
        mac.run(Self.app.pid, [CGRect(x: -240, y: 40, width: 80, height: 60)])
        let mask = passwordMask(mac)
        let clock = ManualClock(start: 10)
        let frames = Box<[CapturedFrame]>([])
        let c = capturer(mask, clock: clock, frames: frames)

        c.process(try Pixels.white(), status: nil, displayTime: nil, captured: nil)
        let first = try #require(frames.value.first)
        #expect(Pixels.luma(first.jpeg).px[20 * 160 + 60] > 240, "no password field yet")

        mac.update { $0.fields[Self.app.pid] = [Pixels.field] }  // the page loaded its sign-in form
        c.process(try Pixels.buffer(value: 200), status: nil, displayTime: nil, captured: nil)
        #expect(frames.value.count == 2)
        let second = try #require(frames.value.last)
        let luma = Pixels.luma(second.jpeg)
        #expect(luma.px[20 * 160 + 60] < 10, "the field (40, 10) px, 40x24 px, is black")
        #expect(luma.px[96 * 160 + 120] > 180, "the rest of the page is not")
        #expect(mac.scanned == [Self.app.pid, Self.app.pid], "scanned again for the new picture")
    }

    /// The capturer tells the mask about new pixels before asking about the
    /// frame, and only then: a heartbeat (the same picture) does not.
    @Test func newPixelsAreReportedBeforeTheMaskIsAsked() throws {
        let clock = ManualClock(start: 10)
        let frames = Box<[CapturedFrame]>([])
        let calls = Box<[String]>([])
        let c = ScreenCapturer(options: CaptureOptions(), clock: clock) { frames.value.append($0) }
        c.display = Pixels.area
        c.fullDisplay = Pixels.area
        c.contentChanged = { calls.value.append("changed") }
        c.secureFields = { _ in
            calls.value.append("verdict")
            return .mask([])
        }
        let gray = try Pixels.buffer(value: 128)
        c.process(gray, status: nil, displayTime: nil, captured: nil)
        #expect(calls.value == ["changed", "verdict"])
        clock.advance(by: 1)
        c.process(gray, status: .idle, displayTime: nil, captured: nil)  // heartbeat
        #expect(calls.value == ["changed", "verdict", "verdict"])
        c.process(try Pixels.buffer(value: 250), status: nil, displayTime: nil, captured: nil)
        #expect(calls.value == ["changed", "verdict", "verdict", "changed", "verdict"])
        #expect(frames.value.count == 3)
    }

    /// A changed picture that is held before the mask is asked (a never-look
    /// app the filter does not leave out yet) still counts as new pixels, so
    /// the next, unchanged picture cannot reuse a scan made before it.
    @Test func aHeldChangedPictureStillCountsAsNewPixels() throws {
        let rig = CaptureExclusionTests.Rig()
        let changes = Box(0)
        rig.capturer.contentChanged = { changes.value += 1 }
        rig.registry.insert(80)
        rig.onScreen = [80]
        rig.capturer.emit(try Pixels.white(), width: 160, height: 120, changed: [0, 0, 160, 120], area: Pixels.area)
        #expect(rig.frames.value.isEmpty, "held")
        #expect(changes.value == 1)
        rig.capturer.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        #expect(changes.value == 1, "a heartbeat is not new pixels")
    }
}
