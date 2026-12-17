// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
@testable import LegacyCapture
@testable import MacBridge
import Synchronization
import TestSupport
import Testing

/// Live helpers for the masking tests. Everything here reads, captures or
/// drives only FixtureApp and the test apps of `MaskTestApps`; frames stay
/// in memory.
enum MaskLive {
    /// The frame of an accessibility element, Quartz global points.
    static func frame(_ e: AXUIElement) -> CGRect? {
        func value(_ name: String) -> AXValue? {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success, let v, CFGetTypeID(v) == AXValueGetTypeID()
            else { return nil }
            return unsafeDowncast(v, to: AXValue.self)
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let p = value(kAXPositionAttribute), let s = value(kAXSizeAttribute),
              AXValueGetValue(p, .cgPoint, &point), AXValueGetValue(s, .cgSize, &size), size.width > 0, size.height > 0
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    /// Share of the pixels inside `rect` (Quartz points, shrunk by `inset`
    /// points) that are black, and their mean luma.
    static func blackShare(_ frame: Frame, _ rect: CGRect, inset: Double = 2) -> (black: Double, mean: Double) {
        let l = Pixels.luma(frame.jpeg)
        let r = rect.insetBy(dx: inset, dy: inset)
        guard let a = frame.mapping.toShot(r.minX, r.minY), let b = frame.mapping.toShot(r.maxX, r.maxY) else { return (0, 255) }
        var black = 0, total = 0, sum = 0
        for y in max(0, a.y)..<max(max(0, a.y), min(l.h, b.y)) {
            for x in max(0, a.x)..<max(max(0, a.x), min(l.w, b.x)) {
                let v = Int(l.px[y * l.w + x])
                total += 1
                sum += v
                if v < 30 { black += 1 }
            }
        }
        return total == 0 ? (0, 255) : (Double(black) / Double(total), Double(sum) / Double(total))
    }

    /// A never-look guard with its own registry, so nothing else in this
    /// process (or another test) sees its changes.
    static func neverLook(_ bundleIDs: Set<String> = []) -> NeverLookGuard {
        NeverLookGuard(list: NeverLookList(bundleIDs: bundleIDs), registry: ExcludedProcesses())
    }

    /// The newest frame captured after `after` (session clock) in which every
    /// one of `fields` is black, waiting up to `seconds`.
    static func maskedFrame(_ log: EventLog, after: Double, fields: [CGRect], seconds: Double = 10) async -> Frame? {
        var good: Frame?
        _ = await eventually(seconds) {
            guard let f = log.lastFrame, f.capturedAt > after else { return false }
            if fields.allSatisfy({ blackShare(f, $0).black >= 0.98 }) { good = f }
            return good != nil
        }
        return good
    }
}

/// The password mask on real apps. Live: these tests open windows and
/// capture them, so they run only with `ZY_LIVE_TESTS=1` (scripts/e2e.sh).
@Suite(.serialized, .liveExclusive) struct PasswordMaskEndToEndTests {
    // MARK: FixtureApp's password fields in the JPEG

    /// FixtureApp's native password field and its web page's password field
    /// are black in the encoded frames, with FixtureApp the front app and
    /// with another app in front; the window around them is not black.
    @Test(.enabled(if: MaskTestApps.ready("PasswordMaskEndToEndTests.fixtureAppPasswordFieldsAreBlackInFrames", fixture: true)),
          arguments: [true, false])
    func fixtureAppPasswordFieldsAreBlackInFrames(front: Bool) async throws {
        let app = try #require(FixtureAppSession.appURL)
        // Normal windows: app capture takes only an app with a window at the
        // normal level, and a floating FixtureApp has none.
        let fixture = try await FixtureAppSession(
            app: app, section: "controls", floating: false, environment: front ? ["ZY_FIXTURE_ACTIVATE": "1"] : [:])
        defer { fixture.terminate() }
        let target = try #require(ProcessLookup.target(pid: fixture.pid))
        let ax = FixtureAX(pid: fixture.pid)
        #expect(try await ax.setValue("password-field", "hunter2hunter2") == .success)
        let native = try #require(MaskLive.frame(try await ax.waitForElement("password-field")))
        if front {
            #expect(await eventually(5) { NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.pid },
                    "FixtureApp is the front app")
        } else {
            #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier != fixture.pid, "another app is in front")
        }

        let mask = PasswordMask.live(neverLook: MaskLive.neverLook())
        mask.setTarget(target)
        defer { mask.endSession() }
        var settings = ScreenCaptureSettings()
        settings.appWait = 3
        let clock = SystemSessionClock()
        let capture = ScreenCapture(clock: clock, masker: mask, settings: settings)
        let log = EventLog(capture.events)
        try await capture.start(app: target)

        let first = try #require(await MaskLive.maskedFrame(log, after: 0, fields: [native]), "a frame with the native field black")
        // Next to the field the window is captured as it is (not black).
        let label = CGRect(x: native.minX, y: native.maxY + 6, width: native.width, height: 14)
        #expect(MaskLive.blackShare(first, label).mean > 80)

        // The web page's password field.
        #expect(try await ax.press("section-web") == .success)
        let webField = try await ax.waitForElement("web-password", web: true, timeout: 10)
        _ = AXUIElementSetAttributeValue(webField, kAXValueAttribute as CFString, "hunter2hunter2" as CFString)
        let web = try #require(MaskLive.frame(webField))
        let since = clock.now()
        let second = try #require(await MaskLive.maskedFrame(log, after: since, fields: [web]), "a frame with the web field black")
        let user = try #require(MaskLive.frame(try await ax.waitForElement("web-user", web: true)))
        #expect(MaskLive.blackShare(second, user).black < 0.5, "an ordinary field next to it is not black")
        if !front {
            #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier != fixture.pid, "still in the background")
        }
        await capture.stop()
    }

    // MARK: Whole screen: the target in the background

    /// On the whole screen a background target (FixtureApp, partly covered
    /// by another app's window) is scanned before frames flow, its password
    /// field is blacked out, and the front app is scanned too. Verdicts only:
    /// nothing is captured, and the window list is narrowed to the test's
    /// own apps, so no other app is read.
    @Test(.enabled(if: MaskTestApps.ready("PasswordMaskEndToEndTests.aBackgroundTargetsFieldsAreMaskedOnTheWholeScreen",
                                          capture: false, fixture: true)))
    func aBackgroundTargetsFieldsAreMaskedOnTheWholeScreen() async throws {
        MaskTestApps.quitAll()
        let app = try #require(FixtureAppSession.appURL)
        let fixture = try await FixtureAppSession(app: app, section: "controls", floating: false)
        defer { fixture.terminate() }
        let target = try #require(ProcessLookup.target(pid: fixture.pid))
        let ax = FixtureAX(pid: fixture.pid)
        let field = try #require(MaskLive.frame(try await ax.waitForElement("password-field")))
        let window = try #require(WindowStack.onScreen().first { $0.ownerPID == fixture.pid && $0.bounds.contains(field) }).bounds
        // The cover hides the top left of FixtureApp's main window, not the field.
        let coverFrame = CGRect(x: window.minX - 40, y: window.minY - 40, width: 160, height: 100)
        let cover = try MaskTestApps.launch(.cover, front: false, frame: coverFrame)
        defer { cover.quit() }
        let ours: Set<pid_t> = [fixture.pid, cover.pid]
        let scanned = Mutex<[pid_t]>([])
        var env = PasswordMask.Environment.live()
        env.windows = { WindowStack.onScreen().filter { ours.contains($0.ownerPID) } }
        env.scan = { pid in
            scanned.withLock { $0.append(pid) }
            return SecureFieldMask.scanSecure(pid: pid, maxNodes: 4000, deadline: 1)
        }
        let focus = SecureFieldMask()
        focus.focused = { _ in .none }  // the real focus is in the user's own app: not read here
        let mask = PasswordMask(focus: focus, neverLook: MaskLive.neverLook(), environment: env)
        mask.setTarget(target)

        guard case .hold(.cannotMask, _) = mask.verdict(.screen(front: cover.pid)) else {
            Issue.record("the first frame waits for the front and target scans")
            return
        }
        var rects: [CGRect] = []
        #expect(await eventually(10) {
            guard case .mask(let r) = mask.verdict(.screen(front: cover.pid)) else { return false }
            rects = r
            return true
        })
        #expect(rects.contains { $0.insetBy(dx: -1, dy: -1).contains(field) }, "the background target's field is masked")
        let all = scanned.withLock { $0 }
        #expect(all.contains(fixture.pid) && all.contains(cover.pid))
    }

    // MARK: A hung app

    /// The real Accessibility path against a test app that stops answering
    /// (SIGSTOP): neither the focus probe nor the scan stalls capture.
    @Test(.enabled(if: MaskTestApps.ready("PasswordMaskEndToEndTests.aStoppedAppNeverStallsCapture", capture: false)))
    func aStoppedAppNeverStallsCapture() throws {
        MaskTestApps.quitAll()
        let fields = try MaskTestApps.launch(.fields, front: false)
        defer { fields.quit() }
        let pid = fields.pid
        var found: [CGRect] = []
        _ = MaskTestApps.wait(15) {
            found = SecureFieldMask.scanSecure(pid: pid, maxNodes: 4000, deadline: 1).rects
            return !found.isEmpty
        }
        #expect(!found.isEmpty, "the test app's password field is found")
        #expect(found.allSatisfy { $0.width > 0 && $0.height > 0 && $0.minX.isFinite && $0.minY.isFinite })
        guard case .secure(let focused) = SecureFieldMask.probeFocused(.app(pid)) else {
            Issue.record("the focused native password field is not found")
            return
        }
        #expect(found.contains(focused))

        kill(pid, SIGSTOP)
        defer { kill(pid, SIGCONT) }
        var t = Date()
        let focus = SecureFieldMask.probeFocused(.app(pid))
        let probeTime = Date().timeIntervalSince(t)
        #expect(focus == .unknown, "a hung app cannot be checked, so the frame is held")
        #expect(probeTime < 0.25, "probe took \(probeTime) s")
        // The next frames while the old probe may still be stuck: held at once.
        let mask = SecureFieldMask()
        mask.background = { _ in }
        t = Date()
        for _ in 0..<10 { #expect(mask.verdict(.app(pid)) == .hold(.focusedUnknown)) }
        #expect(Date().timeIntervalSince(t) < 1.5)
        t = Date()
        _ = SecureFieldMask.scanSecure(pid: pid)
        #expect(Date().timeIntervalSince(t) < 1.0)
    }
}

/// The never-look apps on real windows: a test app stands in for a password
/// manager by putting its bundle id on the list. Live: run only with
/// `ZY_LIVE_TESTS=1` (scripts/e2e.sh).
@Suite(.serialized, .liveExclusive) struct NeverLookEndToEndTests {
    /// The password manager launches after the task started: the registry
    /// learns it at launch, a whole-display capture holds frames until its
    /// filter leaves it out, only its parts no other window covers are
    /// blacked out, it is never scanned, sharing it alone sends nothing, and
    /// it leaves the registry when it quits.
    @Test(.enabled(if: MaskTestApps.ready("NeverLookEndToEndTests.aPasswordManagerLaunchedLaterIsLeftOutAndBlackedOut")))
    func aPasswordManagerLaunchedLaterIsLeftOutAndBlackedOut() async throws {
        MaskTestApps.quitAll()
        _ = try MaskTestApps.apps()
        let guardian = MaskLive.neverLook([MaskTestApps.bundleID(.vault)])
        guardian.start()
        defer { guardian.stop() }
        #expect(guardian.registry.current.isEmpty)

        // A whole-display capturer that started before the app ran: its
        // filter left nothing out. Synthetic pictures, no stream.
        let frames = Box<[CapturedFrame]>([])
        let capturer = ScreenCapturer(options: CaptureOptions(), clock: SystemSessionClock()) { frames.value.append($0) }
        capturer.display = Pixels.area
        capturer.fullDisplay = Pixels.area
        capturer.excluded = guardian.registry
        capturer.secureFields = { _ in .mask([]) }
        capturer.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        #expect(frames.value.count == 1)

        let vault = try MaskTestApps.launch(.vault, front: false)
        defer { vault.quit() }
        #expect(await eventually(5) { guardian.registry.contains(vault.pid) }, "the launch is noticed")
        #expect(guardian.isNeverLook(pid: vault.pid) && guardian.refuses(vault.target))
        capturer.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        #expect(frames.value.count == 1, "held until the filter leaves it out")
        #expect(capturer.lastHold?.reason == .excludedAppVisible)
        capturer.filterExclusion = ScreenCapturer.ExclusionPlan(apps: [vault.pid])
        capturer.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
        #expect(frames.value.count == 2, "flows once the filter leaves it out")

        // Partly covered by another app's window.
        let cover = try MaskTestApps.launch(.cover, front: false)
        defer { cover.quit() }
        let ours: Set<pid_t> = [vault.pid, cover.pid]
        var env = PasswordMask.Environment.live()
        env.windows = { WindowStack.onScreen().filter { ours.contains($0.ownerPID) } }
        let vaultPID = vault.pid
        env.scan = { pid in
            if pid == vaultPID { Issue.record("a never-look app is never scanned") }
            return SecureFieldMask.scanSecure(pid: pid)
        }
        let focus = SecureFieldMask()
        focus.focused = { _ in .none }
        let mask = PasswordMask(focus: focus, neverLook: guardian, environment: env)
        var rects: [CGRect] = []
        #expect(MaskTestApps.wait(10) {
            guard case .mask(let r) = mask.verdict(.screen(front: cover.pid)) else { return false }
            rects = r
            return true
        })
        let vw = try #require(vault.windows.first).bounds, cw = try #require(cover.windows.first).bounds
        let covered = vw.intersection(cw)
        try #require(!covered.isEmpty, "the cover overlaps the vault")
        let black = { (p: CGPoint) in rects.contains { $0.contains(p) } }
        #expect(black(CGPoint(x: vw.minX + 5, y: vw.minY + 5)), "the uncovered part is blacked out")
        #expect(black(CGPoint(x: vw.minX + 5, y: vw.maxY - 5)))
        #expect(!black(CGPoint(x: covered.midX, y: covered.midY)), "the covered part shows the cover")
        let blackedArea = VisibleWindows.area(rects.map { $0.intersection(vw) }.filter { !$0.isNull })
        #expect(abs(blackedArea - (VisibleWindows.area([vw]) - VisibleWindows.area([covered]))) < 1)

        // Sharing the password manager alone: every frame is held.
        var settings = ScreenCaptureSettings()
        settings.appWait = 3
        let capture = ScreenCapture(clock: SystemSessionClock(), masker: PasswordMask.live(neverLook: guardian), settings: settings)
        let log = EventLog(capture.events)
        try await capture.start(app: vault.target)
        #expect(await eventually(6) { log.states.contains(.held(.excludedAppVisible)) })
        #expect(log.frameCount == 0)
        await capture.stop()

        vault.quit()
        #expect(await eventually(5) { !guardian.registry.contains(vault.pid) }, "it quit: no longer left out")
    }
}
