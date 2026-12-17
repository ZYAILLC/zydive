// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation
import MacBridge
import TestSupport
import Testing

/// The capture logic against a simulated Mac: which display and app are
/// captured, and what happens when windows move, Spaces switch, displays are
/// unplugged or the screen locks. Nothing is captured for real.
@Suite struct ScreenCaptureTests {
    let system = FakeCaptureSystem(displays: [Screens.builtIn, Screens.external])
    let backends = BackendLog()
    let clock = ManualClock()

    static let started = Date(timeIntervalSince1970: 1_800_000_000)
    let app = TargetProcess(pid: 501, startedAt: ScreenCaptureTests.started, bundleID: "com.example.notes")

    func capture(_ settings: ScreenCaptureSettings = testSettings()) -> (ScreenCapture, EventLog) {
        let backends = self.backends
        let c = ScreenCapture(clock: clock, system: system, settings: settings) { backends.make($0) }
        return (c, EventLog(c.events))
    }

    /// The app runs with one window at `rect`.
    func show(_ p: TargetProcess, at rect: CaptureSource.Rect) {
        system.update {
            $0.alive.insert(p)
            $0.windows[p.pid] = [rect]
            if let b = p.bundleID { $0.bundles[b, default: []].append(p) }
        }
    }

    // MARK: Whole screen

    @Test func wholeScreenCapturesTheDisplayUnderThePointer() async throws {
        system.update { $0.pointer = (-500, 300) }  // on the external display, negative coordinates
        let (c, log) = capture()
        try await c.start(.display(id: nil))
        let b = try #require(backends.last)
        #expect(b.request.display == Screens.external)
        #expect(b.request.app == nil)
        #expect(b.request.maxFPS == 4 && b.request.maxEdge == 1280 && b.request.jpegQuality == 0.7)
        b.deliver()
        #expect(await eventually { log.frameCount == 1 })
        let f = try #require(log.lastFrame)
        #expect(f.seq == 1 && f.mapping.display == Screens.external)
        // Frame pixels map back onto the external display, left of the main one.
        let g = f.mapping.toGlobal(0, 0)
        #expect(g.x < 0 && Screens.external.contains(g.x, g.y))
        await c.stop()
    }

    @Test func aFixedDisplayThatIsNotConnectedIsRefused() async throws {
        let (c, _) = capture()
        await #expect(throws: CaptureError.displayNotFound) { try await c.start(.display(id: 77)) }
        #expect(backends.count == 0)
        try await c.start(.display(id: Screens.external.id))
        #expect(backends.last?.request.display == Screens.external)
        await c.stop()
    }

    @Test func wholeScreenMovesToTheDisplayOfTheTargetApp() async throws {
        let (c, log) = capture()
        show(app, at: .init(x: -1500, y: 100, w: 800, h: 600))  // on the external display
        await c.setTarget(app)
        try await c.start(.display(id: nil))  // pointer on the built-in display
        #expect(backends.last?.request.display == Screens.external)

        // The user drags the window onto the built-in display: capture follows.
        system.update { $0.windows[501] = [.init(x: 200, y: 100, w: 800, h: 600)] }
        let old = try #require(backends.last)
        await c.checkNow()
        #expect(backends.count == 2 && !old.isRunning)
        #expect(backends.last?.request.display == Screens.builtIn)
        old.deliver()  // a late frame from the old stream
        backends.last?.deliver()
        #expect(await eventually { log.frameCount == 1 })
        await settle()
        #expect(log.frameCount == 1 && log.lastFrame?.mapping.display == Screens.builtIn)
        // Following a display is not a pause.
        #expect(log.states.isEmpty)

        // A window straddling both displays does not make it jump back.
        system.update { $0.windows[501] = [.init(x: -400, y: 100, w: 800, h: 600)] }
        await c.checkNow()
        #expect(backends.count == 2)
        await c.stop()
    }

    // MARK: One app

    @Test func sharingAnAppBindsItsProcessAndCapturesItsDisplay() async throws {
        show(app, at: .init(x: -1800, y: 0, w: 600, h: 400))
        let (c, log) = capture()
        try await c.start(app: app)
        let b = try #require(backends.last)
        #expect(b.request.app == app)  // pid and start time
        #expect(b.request.display == Screens.external)
        let crop = DisplayGeometry(id: 2, x: -1808, y: -8, widthPt: 616, heightPt: 416, scale: 1)
        b.deliver(area: crop, windows: 1)
        #expect(await eventually { log.frameCount == 1 })
        let f = try #require(log.lastFrame)
        #expect(f.windowCount == 1 && f.mapping.display == crop)
        await c.stop()
    }

    @Test func anAppWithoutAWindowIsRefusedAndNothingElseIsCaptured() async throws {
        system.update { $0.alive.insert(app) }  // running, no window
        let (c, log) = capture()
        await #expect(throws: CaptureError.noCapturableWindow) { try await c.start(app: app) }
        #expect(backends.count == 0)  // no stream at all, not the whole display
        await settle()
        #expect(log.all.isEmpty)
    }

    @Test func aJustLaunchedAppGetsTimeToShowItsWindow() async throws {
        system.update { $0.alive.insert(app) }
        let (c, _) = capture(testSettings(appWait: 5))
        let app = self.app
        let start = Task { try await c.start(app: app) }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 0.25)
        #expect(await clock.waitForSleepers(1))
        show(app, at: .init(x: 100, y: 100, w: 400, h: 300))
        clock.advance(by: 0.25)
        try await start.value
        #expect(backends.last?.request.app == app)
        await c.stop()
    }

    @Test func refusesItselfAndAppsThatAreNotRunning() async throws {
        let (c, _) = capture()
        let me = TargetProcess(pid: system.ownPID, startedAt: Self.started, bundleID: nil)
        show(me, at: .init(x: 0, y: 0, w: 300, h: 200))
        await #expect(throws: CaptureError.ownProcess) { try await c.start(app: me) }
        await #expect(throws: CaptureError.appNotRunning) { try await c.start(app: app) }
        await #expect(throws: CaptureError.appNotRunning) { try await c.start(.app(bundleID: "com.example.absent")) }
        // Same pid, other start time: a different process that reused the pid.
        show(app, at: .init(x: 0, y: 0, w: 300, h: 200))
        let impostor = TargetProcess(pid: app.pid, startedAt: Self.started.addingTimeInterval(60), bundleID: app.bundleID)
        await #expect(throws: CaptureError.appNotRunning) { try await c.start(app: impostor) }
        #expect(backends.count == 0)
    }

    @Test func sharingByBundleIdPicksTheInstanceWithAWindow() async throws {
        let hidden = TargetProcess(pid: 600, startedAt: Self.started, bundleID: "com.example.notes")
        system.update {
            $0.alive.insert(hidden)
            $0.bundles["com.example.notes"] = [hidden]
        }
        show(app, at: .init(x: 100, y: 100, w: 400, h: 300))
        let (c, _) = capture()
        try await c.start(.app(bundleID: "com.example.notes"))
        #expect(backends.last?.request.app == app)
        await c.stop()
    }

    /// Start failures say what is wrong without naming the app, and the next
    /// start can succeed.
    @Test func startFailuresNameNoAppAndAllowARetry() async throws {
        let (c, log) = capture()
        let bundle = "com.example.PrivateTestTarget"
        var caught: (any Error)?
        do { try await c.start(.app(bundleID: bundle)) } catch { caught = error }
        let error = try #require(caught as? CaptureError)
        #expect(error == .appNotRunning)
        #expect(!String(describing: error).contains("PrivateTestTarget"))
        system.update { $0.permission = false }
        await #expect(throws: CaptureError.permissionMissing) { try await c.start(.display(id: nil)) }
        #expect(backends.count == 0)
        system.update { $0.permission = true }
        try await c.start(.display(id: nil))
        #expect(backends.last?.isRunning == true)
        backends.last?.deliver()
        #expect(await eventually { log.frameCount == 1 })
        await c.stop()
    }

    @Test func aStreamThatFailsToStartLeavesNothingRunning() async throws {
        let (c, _) = capture()
        backends.failNext(.streamFailed)
        await #expect(throws: CaptureError.streamFailed) { try await c.start(.display(id: nil)) }
        #expect(backends.last?.isRunning == false)
        await c.checkNow()  // nothing started: nothing to re-check
        #expect(backends.count == 1)
    }

    @Test func theAppQuittingEndsCapture() async throws {
        show(app, at: .init(x: 100, y: 100, w: 400, h: 300))
        let (c, log) = capture()
        try await c.start(app: app)
        let b = try #require(backends.last)
        system.update { $0.alive.remove(app) }
        await c.checkNow()
        #expect(await eventually { log.states == [.failed(.targetExited)] })
        #expect(!b.isRunning)
        b.deliver()
        b.end(.targetExited)  // the stream's own report comes late: not reported twice
        await settle()
        #expect(log.frameCount == 0 && log.states == [.failed(.targetExited)])
        // A relaunch is not captured until the user starts again.
        let relaunched = TargetProcess(pid: 777, startedAt: Self.started.addingTimeInterval(5), bundleID: app.bundleID)
        show(relaunched, at: .init(x: 100, y: 100, w: 400, h: 300))
        await c.checkNow()
        #expect(backends.count == 1)
    }

    @Test func theStreamReportingTheAppExitEndsCapture() async throws {
        show(app, at: .init(x: 100, y: 100, w: 400, h: 300))
        let (c, log) = capture()
        try await c.start(app: app)
        backends.last?.end(.targetExited)
        #expect(await eventually { log.states == [.failed(.targetExited)] })
        #expect(backends.last?.isRunning == false)
    }

    @Test func aMovedAppWindowIsFollowedToItsNewDisplay() async throws {
        show(app, at: .init(x: 100, y: 100, w: 400, h: 300))
        let (c, log) = capture()
        try await c.start(app: app)
        #expect(backends.last?.request.display == Screens.builtIn)
        // Moved within the display: the capturer re-crops by itself, the stream stays.
        system.update { $0.windows[501] = [.init(x: 700, y: 400, w: 400, h: 300)] }
        await c.checkNow()
        #expect(backends.count == 1)
        // Moved to the other display: a new stream there, still bound to the app.
        system.update { $0.windows[501] = [.init(x: -1000, y: 200, w: 400, h: 300)] }
        await c.checkNow()
        #expect(backends.count == 2 && backends.all[0].isRunning == false)
        #expect(backends.last?.request.display == Screens.external && backends.last?.request.app == app)
        #expect(log.states.isEmpty)
        await c.stop()
    }

    @Test func anAppWhoseWindowsAllDisappearIsHeldUntilOneIsBack() async throws {
        show(app, at: .init(x: 100, y: 100, w: 400, h: 300))
        let (c, log) = capture()
        try await c.start(app: app)
        let first = try #require(backends.last)
        system.update { $0.windows[501] = [] }  // minimised, or left on another Space
        await c.checkNow()
        #expect(await eventually { log.states == [.held(.sourceGone)] })
        #expect(!first.isRunning)
        first.deliver()
        await c.checkNow()
        #expect(backends.count == 1)  // still nothing to show
        system.update { $0.windows[501] = [.init(x: 100, y: 100, w: 400, h: 300)] }
        await c.checkNow()
        #expect(await eventually { log.states == [.held(.sourceGone), .resumed] })
        backends.last?.deliver()
        #expect(await eventually { log.frameCount == 1 })
        #expect(log.lastFrame?.seq == 1)
        await c.stop()
    }

    // MARK: Spaces, displays, lock

    @Test func aSpaceSwitchHoldsFramesUntilResumed() async throws {
        let (c, log) = capture()
        try await c.start(.display(id: nil))
        let first = try #require(backends.last)
        first.deliver()
        #expect(await eventually { log.frameCount == 1 })
        await c.handle(.spaceChanged)
        #expect(await eventually { log.states == [.held(.spaceChanged)] })
        #expect(!first.isRunning)
        first.deliver()
        await c.checkNow()  // does not lift it by itself
        await settle()
        #expect(log.frameCount == 1 && backends.count == 1)
        try await c.resume()
        #expect(await eventually { log.states == [.held(.spaceChanged), .resumed] })
        backends.last?.deliver()
        #expect(await eventually { log.frameCount == 2 })
        #expect(log.lastFrame?.seq == 2)  // numbering continues
        await c.stop()
    }

    @Test func lockingHoldsFramesAndUnlockingResumesThem() async throws {
        let (c, log) = capture()
        try await c.start(.display(id: nil))
        system.update { $0.locked = true }
        await c.handle(.locked)
        #expect(await eventually { log.states == [.held(.screenLocked)] })
        #expect(backends.last?.isRunning == false)
        // The state is checked too, not only the notification.
        await c.handle(.unlocked)
        #expect(backends.count == 1)
        system.update { $0.locked = false }
        await c.checkNow()
        #expect(await eventually { log.states == [.held(.screenLocked), .resumed] })
        #expect(backends.count == 2 && backends.last?.isRunning == true)
        // Waking up reports a Space change: not the user switching Spaces.
        await c.handle(.spaceChanged)
        clock.advance(by: 3)
        await c.handle(.spaceChanged)
        #expect(await eventually { log.states == [.held(.screenLocked), .resumed, .held(.spaceChanged)] })
        await c.stop()
    }

    @Test func closingTheLidHoldsFramesUntilTheDisplaysWake() async throws {
        let (c, log) = capture()
        try await c.start(.display(id: nil))
        await c.handle(.displaysSlept)
        #expect(await eventually { log.states == [.held(.screenLocked)] })
        await c.handle(.spaceChanged)  // while asleep: the sleep hold stays
        await c.handle(.displaysWoke)
        #expect(await eventually { log.states == [.held(.screenLocked), .resumed] })
        #expect(backends.last?.isRunning == true)
        await c.stop()
    }

    @Test func unpluggingTheSharedDisplayHoldsFramesUntilResumed() async throws {
        system.update { $0.pointer = (-500, 300) }
        let (c, log) = capture()
        try await c.start(.display(id: nil))
        let first = try #require(backends.last)
        #expect(first.request.display == Screens.external)
        system.update { $0.displays = [Screens.builtIn] }
        await c.handle(.displaysChanged)
        #expect(await eventually { log.states == [.held(.sourceGone)] })
        #expect(!first.isRunning)
        // Plugged back in: still held, the user decides when to go on.
        system.update { $0.displays = [Screens.builtIn, Screens.external] }
        await c.handle(.displaysChanged)
        #expect(backends.count == 1)
        system.update { $0.displays = [Screens.builtIn] }
        try await c.resume()  // the pointer's display is gone: the main display
        #expect(backends.last?.request.display == Screens.builtIn)
        #expect(await eventually { log.states == [.held(.sourceGone), .resumed] })
        await c.stop()
    }

    @Test func unpluggingTheDisplayOfASharedAppHoldsFramesToo() async throws {
        show(app, at: .init(x: -1000, y: 200, w: 400, h: 300))
        let (c, log) = capture()
        try await c.start(app: app)
        // macOS moves the window to the remaining display; the task still pauses.
        system.update {
            $0.displays = [Screens.builtIn]
            $0.windows[501] = [.init(x: 100, y: 100, w: 400, h: 300)]
        }
        await c.handle(.displaysChanged)
        #expect(await eventually { log.states == [.held(.sourceGone)] })
        try await c.resume()
        #expect(backends.last?.request.display == Screens.builtIn && backends.last?.request.app == app)
        await c.stop()
    }

    @Test func aStreamStoppedByAnUnpluggedDisplayIsAHoldNotAFailure() async throws {
        let (c, log) = capture()
        try await c.start(.display(id: Screens.builtIn.id))
        system.update { $0.displays = [Screens.external] }
        backends.last?.end(.streamFailed)
        #expect(await eventually { log.states == [.held(.sourceGone)] })
        await c.stop()

        let (d, log2) = capture()
        system.update { $0.displays = [Screens.builtIn, Screens.external] }
        try await d.start(.display(id: Screens.builtIn.id))
        backends.last?.end(.streamFailed)  // stopped from the menu bar
        #expect(await eventually { log2.states == [.failed(.streamFailed)] })
    }

    @Test func revokedPermissionHoldsFrames() async throws {
        let (c, log) = capture()
        try await c.start(.display(id: nil))
        system.update { $0.permission = false }
        await c.checkNow()
        #expect(await eventually { log.states == [.held(.permissionMissing)] })
        system.update { $0.permission = true }
        await c.checkNow()  // needs the user (and often a relaunch): not lifted by itself
        #expect(backends.count == 1)
        await c.stop()

        let (d, log2) = capture()
        try await d.start(.display(id: nil))
        backends.last?.end(.permissionRevoked)
        #expect(await eventually { log2.states == [.held(.permissionMissing)] })
        await d.stop()
    }

    @Test func startingWhileLockedWaitsForTheScreen() async throws {
        system.update { $0.locked = true }
        let (c, log) = capture()
        try await c.start(.display(id: nil))
        #expect(backends.count == 0)
        #expect(await eventually { log.states == [.held(.screenLocked)] })
        system.update { $0.locked = false }
        await c.checkNow()
        #expect(await eventually { log.states == [.held(.screenLocked), .resumed] })
        #expect(backends.last?.isRunning == true)
        await c.stop()
    }

    // MARK: Frames, holds, timing

    @Test func passwordMaskHoldsAreReportedAndCleared() async throws {
        let (c, log) = capture()
        try await c.start(.display(id: nil))
        let b = try #require(backends.last)
        b.maskHold(.cannotMask)
        b.maskHold(.cannotMask)
        b.maskHold(nil)
        b.deliver()
        #expect(await eventually { log.all.count == 3 })
        #expect(log.states == [.held(.cannotMask), .resumed] && log.frameCount == 1)
        await c.stop()
    }

    @Test func framesFromAReplacedStreamAreIgnored() async throws {
        let (c, log) = capture()
        try await c.start(.display(id: nil))
        let old = try #require(backends.last)
        try await c.start(.display(id: Screens.external.id))
        #expect(!old.isRunning)
        old.deliver()
        old.maskHold(.cannotMask)
        old.end(.targetExited)  // a late failure from the replaced stream
        backends.last?.deliver()
        #expect(await eventually { log.frameCount == 1 })
        await settle()
        #expect(log.states.isEmpty && log.lastFrame?.mapping.display == Screens.external)
        await c.stop()
    }

    @Test func nothingIsReportedAfterStop() async throws {
        let (c, log) = capture()
        try await c.start(.display(id: nil))
        let b = try #require(backends.last)
        b.maskHold(.cannotMask)
        #expect(await eventually { log.states == [.held(.cannotMask)] })
        await c.stop()
        b.deliver()
        b.maskHold(nil)
        await c.handle(.spaceChanged)
        await settle()
        #expect(log.states == [.held(.cannotMask)] && log.frameCount == 0)
        await #expect(throws: CaptureError.notStarted) { try await c.resume() }
    }

    @Test func anActionSpeedsUpFramesForAMoment() async throws {
        let (c, _) = capture()
        try await c.start(.display(id: nil))
        let b = try #require(backends.last)
        await c.actionPosted()
        #expect(b.rates == [10])
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 1.0)
        await c.actionPosted()  // a second action extends the fast period
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 1.0)
        await settle()
        #expect(b.rates == [10])
        clock.advance(by: 0.5)
        #expect(await eventually { b.rates == [10, 4] })
        await c.stop()
    }

    @Test func periodicChecksNoticeAnUnpluggedDisplayWithoutAnEvent() async throws {
        system.update { $0.pointer = (-500, 300) }
        let (c, log) = capture(testSettings(checkInterval: 1))
        try await c.start(.display(id: nil))
        #expect(await clock.waitForSleepers(1))
        system.update { $0.displays = [Screens.builtIn] }
        clock.advance(by: 1)
        #expect(await eventually { log.states == [.held(.sourceGone)] })
        await c.stop()
    }

    @Test func systemEventsReachTheCapture() async throws {
        let (c, log) = capture()
        try await c.start(.display(id: nil))
        #expect(await eventually { system.listenerCount == 1 })
        system.post(.spaceChanged)
        #expect(await eventually { log.states == [.held(.spaceChanged)] })
        await c.stop()
        #expect(await eventually { system.listenerCount == 0 })
    }
}

@Suite struct CaptureTargetingTests {
    let displays = [Screens.builtIn, Screens.external]

    @Test func thePointerPicksTheDisplayIncludingNegativeCoordinates() {
        #expect(CaptureTargeting.display(under: (-1, 0), in: displays) == Screens.external)
        #expect(CaptureTargeting.display(under: (0, 0), in: displays) == Screens.builtIn)
        #expect(CaptureTargeting.display(under: (5000, 0), in: displays) == nil)
    }

    @Test func windowsPickTheDisplayWithMostOfThemAndStayPut() {
        let straddling = CaptureSource.Rect(x: -300, y: 100, w: 1000, h: 500)  // 300 pt left, 700 pt right
        #expect(CaptureTargeting.display(for: [straddling], current: nil, in: displays) == Screens.builtIn)
        #expect(CaptureTargeting.display(for: [straddling], current: 2, in: displays) == Screens.external)
        let left = CaptureSource.Rect(x: -1000, y: 100, w: 400, h: 300)
        #expect(CaptureTargeting.display(for: [left], current: 1, in: displays) == Screens.external)
        // Slivers (under 8 pt) and windows off every display do not count.
        #expect(CaptureTargeting.display(for: [.init(x: 10, y: 10, w: 4, h: 400)], current: nil, in: displays) == nil)
        #expect(CaptureTargeting.display(for: [.init(x: 9000, y: 0, w: 400, h: 300)], current: nil, in: displays) == nil)
        #expect(CaptureTargeting.display(for: [], current: 1, in: displays) == nil)
    }
}
