import AppCore
import Foundation
import Synchronization

/// Capture settings. The defaults are the product's; tests shorten the waits.
public struct ScreenCaptureSettings: Equatable, Sendable {
    /// Frames per second at most.
    public var maxFPS = 4.0
    /// Right after an action, frames per second at most for `boostSeconds`,
    /// so its result shows up sooner.
    public var boostFPS = 10.0
    public var boostSeconds = 1.5
    /// Long edge of a frame, pixels.
    public var maxEdge = 1280
    public var jpegQuality = 0.7
    /// At least one frame this often, even when nothing changed.
    public var heartbeat = 1.0
    /// How often displays, the shared app and the lock state are re-checked
    /// (session clock seconds). Nil: only on `checkNow()` and system events.
    public var checkInterval: Double? = 1.0
    /// How long a just-launched shared app gets to show a window, and how
    /// often it is looked for meanwhile.
    public var appWait = 5.0
    public var appWaitStep = 0.25
    /// A Space change reported this soon after the screen was unlocked or
    /// woke is part of waking up, not the user switching Spaces.
    public var settleAfterWake = 2.0

    public init() {}
}

/// Screen capture for one share scope, producing masked frames with their
/// `Mapping` and pausing (`.held`) whenever the picture cannot be trusted.
///
/// - Whole screen: the display under the pointer when started; when the
///   target app (`setTarget`) has no window there, the display that shows it,
///   following it when its windows move. This app's own windows are always
///   left out.
/// - One app: bound to one process (pid and start time). Only its windows,
///   cropped to them and black elsewhere; never anything else. No window: the
///   start fails, or during capture frames are held until one is back.
/// - A Space switch, a removed display or revoked permission hold frames
///   until `resume()` (or a new `start`). Locking or sleeping holds them until
///   the screen is back, then capture resumes by itself.
public actor ScreenCapture: ScreenSource {
    public nonisolated let events: AsyncStream<ScreenEvent>
    private nonisolated let output: CaptureOutput

    private let system: any CaptureSystem
    private let clock: any SessionClock
    private let settings: ScreenCaptureSettings
    private let makeBackend: @Sendable (CaptureRequest) -> any CaptureBackend

    /// What a start asked for; resolved again by `resume()`.
    private enum Asked: Equatable {
        case display(id: UInt32?)
        case app(TargetProcess)
        case appBundle(String)
    }

    private struct Hold {
        var reason: HoldReason
        /// Lifted by itself once the cause is gone (unlocked, window back);
        /// otherwise only by `resume()` or a new start.
        var resumesItself: Bool
    }

    private var asked: Asked?
    private var lastAsked: Asked?
    /// App sharing: the process frames are bound to.
    private var bound: TargetProcess?
    /// The stream last launched; kept while held.
    private var request: CaptureRequest?
    private var backend: (any CaptureBackend)?
    private var hold: Hold?
    /// Whole-screen sharing follows this app's display.
    private var follow: TargetProcess?
    /// A lock or sleep notification came and no unlock or wake since.
    private var lockedByEvent = false
    /// When a lock or sleep hold last ended (session clock).
    private var lastWake: Double?
    private var startToken: UInt64 = 0
    private var busy = 0
    private var recheck = false
    private var monitor: Task<Void, Never>?
    private var listener: Task<Void, Never>?
    private var boostUntil: Double?
    private var boostTask: Task<Void, Never>?

    /// The real Mac and ScreenCaptureKit. `masker` decides, for every frame,
    /// which password fields to black out or whether to hold it.
    public init(clock: any SessionClock, masker: any FrameMasker, system: any CaptureSystem = LiveCaptureSystem(),
                settings: ScreenCaptureSettings = ScreenCaptureSettings()) {
        self.init(clock: clock, system: system, settings: settings) { request in
            LiveCaptureBackend(request: request, clock: clock, masker: masker, system: system)
        }
    }

    /// With a custom backend (tests).
    public init(clock: any SessionClock, system: any CaptureSystem, settings: ScreenCaptureSettings = ScreenCaptureSettings(),
                makeBackend: @escaping @Sendable (CaptureRequest) -> any CaptureBackend) {
        let (stream, continuation) = AsyncStream<ScreenEvent>.makeStream()
        self.events = stream
        self.output = CaptureOutput(continuation)
        self.system = system
        self.clock = clock
        self.settings = settings
        self.makeBackend = makeBackend
    }

    // MARK: Starting and stopping

    public func start(_ scope: ShareScope) async throws {
        switch scope {
        case .display(let id): try await begin(.display(id: id))
        case .app(let bundleID): try await begin(.appBundle(bundleID))
        }
    }

    /// Share one app, bound to exactly this process instance.
    public func start(app process: TargetProcess) async throws {
        try await begin(.app(process))
    }

    /// Start again with what was last started (after a Space switch, a
    /// removed display, or when the user continues a paused task). The app
    /// and display are looked up anew.
    public func resume() async throws {
        guard let what = lastAsked else { throw CaptureError.notStarted }
        try await begin(what)
    }

    public func stop() async {
        startToken &+= 1
        asked = nil
        lastAsked = nil
        bound = nil
        request = nil
        hold = nil
        lockedByEvent = false
        cancelTasks()
        boostTask?.cancel()
        boostTask = nil
        boostUntil = nil
        output.reset()
        let b = backend
        backend = nil
        await b?.stop()
    }

    /// The app the task acts on. Whole-screen sharing moves to its display
    /// when it has no window on the current one.
    public func setTarget(_ process: TargetProcess?) async {
        follow = process
        await checkNow()
    }

    /// An action was just performed: deliver frames faster for a moment.
    public func actionPosted() async {
        guard asked != nil else { return }
        if boostUntil == nil { backend?.setFrameRate(settings.boostFPS) }
        boostUntil = clock.now() + settings.boostSeconds
        boostTask?.cancel()
        let seconds = settings.boostSeconds
        boostTask = Task { [weak self, clock] in
            do { try await clock.sleep(seconds: seconds) } catch { return }
            await self?.endBoost()
        }
    }

    private func endBoost() {
        guard let until = boostUntil, clock.now() >= until else { return }
        boostUntil = nil
        backend?.setFrameRate(settings.maxFPS)
    }

    private func begin(_ what: Asked) async throws {
        startToken &+= 1
        let token = startToken
        busy += 1
        defer { busy -= 1 }
        cancelTasks()
        await shutdownStream()
        asked = what
        lastAsked = what
        bound = nil
        request = nil
        lockedByEvent = false
        do {
            let next = try await resolve(what)
            guard token == startToken else { throw CaptureError.stopped }
            if system.isScreenLocked() || system.isDisplayAsleep(next.display.id) {
                // Nothing to see now; capture starts once the screen is back.
                request = next
                setHold(.screenLocked, resumesItself: true)
            } else {
                try await launch(next)
                guard token == startToken else { throw CaptureError.stopped }
                liftHold()
            }
        } catch {
            if token == startToken {
                asked = nil
                bound = nil
                request = nil
                hold = nil
                output.reset()
            }
            throw (error as? CaptureError) ?? CaptureError.stopped
        }
        startTasks()
        if recheck {
            recheck = false
            busy -= 1
            await checkNow()
            busy += 1
        }
    }

    /// The stream to launch for `what`, or why there is none.
    private func resolve(_ what: Asked) async throws -> CaptureRequest {
        guard system.hasScreenRecordingPermission() else { throw CaptureError.permissionMissing }
        let displays = system.displays()
        switch what {
        case .display(let id?):
            guard let d = displays.first(where: { $0.id == id }) else { throw CaptureError.displayNotFound }
            return makeRequest(d, app: nil)
        case .display(nil):
            guard let d = CaptureTargeting.display(under: system.pointer(), in: displays) ?? displays.first else {
                throw CaptureError.displayNotFound
            }
            return makeRequest(followDisplay(from: d, in: displays), app: nil)
        case .app(let process):
            return try await appRequest(process)
        case .appBundle(let bundleID):
            let running = system.processes(bundleID: bundleID)
            guard !running.isEmpty else { throw CaptureError.appNotRunning }
            let pick = running.first { $0 == follow }
                ?? running.first { !system.windows(of: $0.pid).isEmpty }
                ?? running[0]
            return try await appRequest(pick)
        }
    }

    private func appRequest(_ process: TargetProcess) async throws -> CaptureRequest {
        guard process.pid != system.ownPID else { throw CaptureError.ownProcess }
        guard system.isAlive(process) else { throw CaptureError.appNotRunning }
        // A just-launched app can take a moment to show its window.
        var windows = system.windows(of: process.pid)
        var waited = 0.0
        while windows.isEmpty, waited < settings.appWait {
            try await clock.sleep(seconds: settings.appWaitStep)
            waited += settings.appWaitStep
            guard system.isAlive(process) else { throw CaptureError.appNotRunning }
            windows = system.windows(of: process.pid)
        }
        // Never the whole display instead: no window, no capture.
        guard let d = CaptureTargeting.display(for: windows, current: nil, in: system.displays()) else {
            throw CaptureError.noCapturableWindow
        }
        bound = process
        return makeRequest(d, app: process)
    }

    private func makeRequest(_ display: DisplayGeometry, app: TargetProcess?) -> CaptureRequest {
        CaptureRequest(display: display, app: app, maxFPS: settings.maxFPS, maxEdge: settings.maxEdge,
                       jpegQuality: settings.jpegQuality, heartbeat: settings.heartbeat)
    }

    /// Whole screen: `current`, or the display showing the target app when it
    /// has no window on `current`.
    private func followDisplay(from current: DisplayGeometry, in displays: [DisplayGeometry]) -> DisplayGeometry {
        guard let t = follow, t.pid != system.ownPID, system.isAlive(t) else { return current }
        return CaptureTargeting.display(for: system.windows(of: t.pid), current: current.id, in: displays) ?? current
    }

    private func launch(_ next: CaptureRequest) async throws {
        let generation = output.open()
        let b = makeBackend(next)
        backend = b
        request = next
        let out = output
        let sink = CaptureSink(
            frame: { out.frame(generation, $0) },
            maskHold: { out.maskHold(generation, $0) },
            ended: { [weak self] why in Task { await self?.backendEnded(generation, why) } })
        do {
            try await b.start(sink: sink)
        } catch {
            await b.stop()
            if out.isCurrent(generation) {
                out.close()
                backend = nil
            }
            throw (error as? CaptureError) ?? CaptureError.streamFailed
        }
        guard out.isCurrent(generation) else {
            await b.stop()
            throw CaptureError.stopped
        }
        if let until = boostUntil, clock.now() < until { b.setFrameRate(settings.boostFPS) }
    }

    private func shutdownStream() async {
        output.close()
        let b = backend
        backend = nil
        await b?.stop()
    }

    // MARK: Holding and following

    /// Re-checks permission, displays, the lock state and the shared app, and
    /// holds, resumes or moves the capture accordingly. Runs every
    /// `checkInterval` and after system events.
    public func checkNow() async {
        guard busy == 0 else {
            recheck = true
            return
        }
        busy += 1
        defer { busy -= 1 }
        repeat {
            recheck = false
            await check()
        } while recheck
    }

    private func check() async {
        guard let what = asked, let current = request else { return }
        if let h = hold, !h.resumesItself { return }  // waits for resume()
        guard system.hasScreenRecordingPermission() else {
            await holdStream(.permissionMissing, resumesItself: false)
            return
        }
        let displays = system.displays()
        guard let fresh = displays.first(where: { $0.id == current.display.id }) else {
            await holdStream(.sourceGone, resumesItself: false)  // display unplugged
            return
        }
        if lockedByEvent || system.isScreenLocked() || system.isDisplayAsleep(fresh.id) {
            await holdStream(.screenLocked, resumesItself: true)
            return
        }
        var dest = fresh
        if let process = bound {
            guard system.isAlive(process) else {
                await fail(.targetExited)
                return
            }
            guard let d = CaptureTargeting.display(for: system.windows(of: process.pid), current: fresh.id, in: displays) else {
                await holdStream(.sourceGone, resumesItself: true)  // no window: minimised, closed, other Space
                return
            }
            dest = d
        } else if what == .display(id: nil) {
            dest = followDisplay(from: fresh, in: displays)
        }
        guard hold != nil || backend == nil || dest != current.display else { return }
        var next = current
        next.display = dest
        let token = startToken
        await shutdownStream()
        do {
            try await launch(next)
        } catch let e as CaptureError {
            guard token == startToken else { return }
            switch e {
            case .noCapturableWindow: await holdStream(.sourceGone, resumesItself: true)
            case .appNotRunning, .targetExited: await fail(.targetExited)
            case .permissionMissing: await holdStream(.permissionMissing, resumesItself: false)
            case .stopped: break
            default: await fail(e)
            }
            return
        } catch {
            return
        }
        guard token == startToken else { return }
        if hold?.reason == .screenLocked { lastWake = clock.now() }
        liftHold()
    }

    /// Handles one system event (the live system delivers them; tests call this directly).
    public func handle(_ event: CaptureSystemEvent) async {
        guard asked != nil else { return }
        switch event {
        case .spaceChanged:
            // A start under way captures the new Space anyway; a lock already
            // paused capture; and unlocking or waking can report a Space change.
            guard busy == 0, hold?.reason != .screenLocked else { return }
            if let wake = lastWake, clock.now() - wake < settings.settleAfterWake { return }
            await holdStream(.spaceChanged, resumesItself: false)
        case .locked, .displaysSlept:
            lockedByEvent = true
            await checkNow()
        case .unlocked, .displaysWoke:
            lockedByEvent = false
            await checkNow()
        case .displaysChanged:
            await checkNow()
        }
    }

    private func backendEnded(_ generation: UInt64, _ why: CaptureBackendStop) async {
        guard output.isCurrent(generation) else { return }
        switch why {
        case .targetExited:
            await fail(.targetExited)
        case .permissionRevoked:
            await holdStream(.permissionMissing, resumesItself: false)
        case .streamFailed:
            // A display that went away stops its stream before the display
            // change arrives: that is a removed display, not a failure.
            if let r = request, !system.displays().contains(where: { $0.id == r.display.id }) {
                await holdStream(.sourceGone, resumesItself: false)
            } else {
                await fail(.streamFailed)
            }
        }
    }

    /// Stops the stream and reports why. A hold that only `resume()` lifts is
    /// never replaced by one that would lift itself.
    private func holdStream(_ reason: HoldReason, resumesItself: Bool) async {
        if let h = hold, !h.resumesItself, resumesItself { return }
        setHold(reason, resumesItself: resumesItself)
        await shutdownStream()
    }

    private func setHold(_ reason: HoldReason, resumesItself: Bool) {
        hold = Hold(reason: reason, resumesItself: resumesItself)
        output.setSystemHold(reason)
    }

    private func liftHold() {
        hold = nil
        output.setSystemHold(nil)
    }

    private func fail(_ error: CaptureError) async {
        startToken &+= 1
        cancelTasks()
        asked = nil
        bound = nil
        request = nil
        hold = nil
        output.fail(error)
        let b = backend
        backend = nil
        await b?.stop()
    }

    // MARK: Watching

    private func startTasks() {
        cancelTasks()
        if let interval = settings.checkInterval, interval > 0 {
            monitor = Task { [weak self, clock] in
                while !Task.isCancelled {
                    do { try await clock.sleep(seconds: interval) } catch { return }
                    guard let self else { return }
                    await self.checkNow()
                }
            }
        }
        let stream = system.events()
        listener = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                await self.handle(event)
            }
        }
    }

    private func cancelTasks() {
        monitor?.cancel()
        monitor = nil
        listener?.cancel()
        listener = nil
    }
}

/// Numbers frames and reports holds, in order, from whichever thread a
/// backend calls back on. Callbacks from a stream that is no longer current
/// (by generation) are dropped, and so is every frame while the capture is held.
final class CaptureOutput: Sendable {
    private struct State {
        var generation: UInt64 = 0
        var live = false
        var systemHold: HoldReason?
        var maskHold: HoldReason?
        /// The hold last reported (nil: frames flow).
        var reported: HoldReason?
        var seq: UInt32 = 0
    }

    private let state = Mutex(State())
    private let continuation: AsyncStream<ScreenEvent>.Continuation

    init(_ continuation: AsyncStream<ScreenEvent>.Continuation) {
        self.continuation = continuation
    }

    deinit { continuation.finish() }

    /// A new stream starts; earlier streams' callbacks are ignored from now on.
    func open() -> UInt64 {
        state.withLock { s in
            s.generation &+= 1
            s.live = true
            s.maskHold = nil
            return s.generation
        }
    }

    /// No stream is current.
    func close() {
        state.withLock { s in
            s.generation &+= 1
            s.live = false
            s.maskHold = nil
        }
    }

    func isCurrent(_ generation: UInt64) -> Bool {
        state.withLock { $0.live && $0.generation == generation }
    }

    func frame(_ generation: UInt64, _ image: CapturedImage) {
        state.withLock { s in
            guard s.live, s.generation == generation, s.systemHold == nil else { return }
            s.seq &+= 1
            let mapping = Mapping(shotW: image.width, shotH: image.height, display: image.area)
            continuation.yield(.frame(Frame(seq: s.seq, jpeg: image.jpeg, width: image.width, height: image.height,
                                            capturedAt: image.capturedAt, mapping: mapping, changed: image.changed,
                                            windowCount: image.windows, frontApp: image.frontApp)))
        }
    }

    func maskHold(_ generation: UInt64, _ reason: HoldReason?) {
        state.withLock { s in
            guard s.live, s.generation == generation else { return }
            s.maskHold = reason
            publish(&s)
        }
    }

    func setSystemHold(_ reason: HoldReason?) {
        state.withLock { s in
            s.systemHold = reason
            publish(&s)
        }
    }

    /// Capture ended for good: report it once; nothing follows until a new start.
    func fail(_ error: CaptureError) {
        state.withLock { s in
            s.generation &+= 1
            s.live = false
            s.systemHold = nil
            s.maskHold = nil
            s.reported = nil
            continuation.yield(.failed(error))
        }
    }

    /// Stopped by the owner: silently forget any hold.
    func reset() {
        state.withLock { s in
            s.generation &+= 1
            s.live = false
            s.systemHold = nil
            s.maskHold = nil
            s.reported = nil
        }
    }

    private func publish(_ s: inout State) {
        let effective = s.systemHold ?? s.maskHold
        guard effective != s.reported else { return }
        s.reported = effective
        continuation.yield(effective.map { .held($0) } ?? .resumed)
    }
}
