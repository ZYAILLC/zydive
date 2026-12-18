import CoreGraphics
import Foundation
import Synchronization
import TestSupport

@testable import AppCore
@testable import MacBridge

/// Who is in front, for takeover tests. `activate` records the request and,
/// when `comesForwardAfter` is set, makes the app frontmost that many
/// seconds of the test clock later (nil: it never comes forward).
final class FakeFront: Sendable {
    private struct State {
        var front: pid_t?
        var pending: (pid: pid_t, at: Double)?
        var activations: [pid_t] = []
        var onActivate: (@Sendable () -> Void)?
    }

    private let state: Mutex<State>
    private let clock: ManualClock
    private let comesForwardAfter: Double?

    init(clock: ManualClock, front: pid_t?, comesForwardAfter: Double? = 0.1) {
        self.clock = clock
        self.comesForwardAfter = comesForwardAfter
        state = Mutex(State(front: front))
    }

    func frontmost() -> pid_t? {
        let now = clock.now()
        return state.withLock { s in
            if let p = s.pending, now >= p.at {
                s.front = p.pid
                s.pending = nil
            }
            return s.front
        }
    }

    func activate(_ pid: pid_t) {
        let now = clock.now()
        let delay = comesForwardAfter
        let hook = state.withLock { s in
            s.activations.append(pid)
            if let delay { s.pending = (pid, now + delay) }
            return s.onActivate
        }
        hook?()
    }

    /// Runs `hook` on every request to come forward.
    func onActivate(_ hook: @escaping @Sendable () -> Void) { state.withLock { $0.onActivate = hook } }

    /// Another app comes to the front (the user switched).
    func switchTo(_ pid: pid_t?) {
        state.withLock {
            $0.front = pid
            $0.pending = nil
        }
    }

    var activations: [pid_t] { state.withLock { $0.activations } }
}

/// The real pointer, for takeover tests. With a clock, a point can arrive
/// later, as a move sent to the event stream does.
final class FakePointer: Sendable {
    private let point: Mutex<(now: CGPoint, later: (point: CGPoint, at: Double)?)>
    private let clock: (any SessionClock)?
    init(_ p: CGPoint, clock: (any SessionClock)? = nil) {
        point = Mutex((p, nil))
        self.clock = clock
    }

    var location: CGPoint {
        point.withLock { s in
            if let later = s.later, let clock, clock.now() >= later.at {
                s.now = later.point
                s.later = nil
            }
            return s.now
        }
    }

    func set(_ p: CGPoint) { point.withLock { $0 = (p, nil) } }

    /// The pointer reads `p` from `at` (clock seconds) on.
    func set(_ p: CGPoint, at: Double) { point.withLock { $0.later = (p, at) } }
}

/// Records events like `RecordingPoster` and moves the fake pointer the way
/// real HID pointer events move the real one: after `lag` seconds when given
/// (a clock is needed then), else at once.
final class PointerMovingPoster: EventPosting {
    let inner: RecordingPoster
    let pointer: FakePointer
    let lag: (seconds: Double, clock: any SessionClock)?

    init(inner: RecordingPoster, pointer: FakePointer, lag: (seconds: Double, clock: any SessionClock)? = nil) {
        self.inner = inner
        self.pointer = pointer
        self.lag = lag
    }

    func post(_ e: OSEvent, to target: PostTarget) throws(PostError) {
        try inner.post(e, to: target)
        guard target == .system, !e.isKey, let x = e.x, let y = e.y else { return }
        if let lag {
            pointer.set(CGPoint(x: x, y: y), at: lag.clock.now() + lag.seconds)
        } else {
            pointer.set(CGPoint(x: x, y: y))
        }
    }
}

/// A takeover backend over a recording poster, fake windows, a fake front
/// app and a manual clock. Blocking waits on the input queue move the clock,
/// so the 0.5 s front wait takes no real time.
struct TakeoverRig {
    static let pid = InputTesting.fakeTarget.pid
    static let other: pid_t = 999_002
    static let window = WindowInfo(id: 7, ownerPID: pid, bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000))

    let clock: ManualClock
    let stop: InputStopSignal
    let poster: RecordingPoster
    let front: FakeFront
    let pointer: FakePointer
    let wired: TakeoverInputBackend
    let released: ReleasedBox

    var backend: MacInputBackend { wired.backend }
    var autoReleased: [[String]] { released.all }

    init(
        windows: [WindowInfo] = [TakeoverRig.window], front frontPID: pid_t? = TakeoverRig.pid, comesForwardAfter: Double? = 0.1,
        keysStayInApp: Bool = true, app: FakeApp? = nil, pointer: CGPoint = CGPoint(x: 500, y: 500), pointerLag: Double? = nil,
        neverLook: NeverLookGuard = InputTesting.noNeverLook(),
        after: (@Sendable (Int, FakeFront, InputStopSignal) -> Void)? = nil
    ) {
        let clock = ManualClock()
        let stop = InputStopSignal()
        let front = FakeFront(clock: clock, front: frontPID, comesForwardAfter: comesForwardAfter)
        var hook: (@Sendable (Int) -> Void)?
        if let after { hook = { n in after(n, front, stop) } }
        let poster = RecordingPoster(stop: stop, after: hook)
        let fakePointer = FakePointer(pointer, clock: clock)
        let moving = PointerMovingPoster(inner: poster, pointer: fakePointer, lag: pointerLag.map { ($0, clock) })
        var env = InputEnvironment(
            clock: clock, stop: stop, poster: moving, layout: KeyboardLayout(table: [:]), injected: InjectedInput(),
            windows: { windows }, isAlive: { _ in true }, canPost: { true }, opener: NoOpener(), neverLook: neverLook,
            useAccessibility: app != nil, textSettle: 0, blockingSleep: { clock.advance(by: $0) })
        if let app { env.accessibility = { (_: pid_t) in app } }
        let takeover = TakeoverEnvironment(
            frontmostPID: { front.frontmost() }, activate: { front.activate($0) }, pointer: { fakePointer.location },
            keysStayInApp: { keysStayInApp })
        let box = ReleasedBox()
        wired = Takeover.makeBackend(env, takeover: takeover) { names in box.append(names) }
        self.clock = clock
        self.stop = stop
        self.poster = poster
        self.front = front
        self.pointer = fakePointer
        self.released = box
    }

    /// Runs one line in takeover mode with a fresh permit.
    func run(
        _ command: Command, target: TargetProcess = InputTesting.fakeTarget, mode: RunMode = .takeover, table: ElementTable? = nil,
        axOnly: Bool = false
    ) async -> ActionResult {
        await InputTesting.run(backend, command, target: target, mode: mode, table: table, axOnly: axOnly)
    }

    var log: [RecordingPoster.Entry] { poster.log }
    var events: [OSEvent] { poster.log.map(\.event) }

    /// Moves the clock forward in small steps, letting the watchdog look
    /// after each one. Steps of 1/16 s add up exactly in binary floating
    /// point, so a deadline like 10 s is reached exactly.
    func advance(by seconds: Double, step: Double = 0.0625) async {
        var left = seconds
        while left > 1e-9 {
            let d = min(step, left)
            clock.advance(by: d)
            left -= d
            _ = await clock.waitForSleepers(1)
        }
    }
}

/// Collects what the watchdog let go (the rig's `released` list).
final class ReleasedBox: Sendable {
    private let names = Mutex<[[String]]>([])
    func append(_ n: [String]) { names.withLock { $0.append(n) } }
    var all: [[String]] { names.withLock { $0 } }
}
