import AppCore
import Foundation
import MacBridge
import Synchronization

/// A simulated Mac for the capture logic: displays can be plugged and
/// unplugged, windows moved, the screen locked, processes ended.
final class FakeCaptureSystem: CaptureSystem {
    struct State {
        var permission = true
        var locked = false
        var asleep: Set<UInt32> = []
        var displays: [DisplayGeometry] = []
        var pointer: (x: Double, y: Double) = (10, 10)
        var windows: [pid_t: [CaptureSource.Rect]] = [:]
        var alive: Set<TargetProcess> = []
        var bundles: [String: [TargetProcess]] = [:]
    }

    let state: Mutex<State>
    let ownPID: pid_t = 99
    private let listeners = Mutex<[Int: AsyncStream<CaptureSystemEvent>.Continuation]>([:])
    private let nextListener = Mutex(0)

    init(displays: [DisplayGeometry]) {
        state = Mutex(State(displays: displays))
    }

    func update(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }

    /// Delivers an event to whoever listens through `events()`.
    func post(_ event: CaptureSystemEvent) {
        for c in listeners.withLock({ Array($0.values) }) { c.yield(event) }
    }

    /// Streams handed out by `events()` and not cancelled yet.
    var listenerCount: Int { listeners.withLock { $0.count } }

    func hasScreenRecordingPermission() -> Bool { state.withLock { $0.permission } }
    func isScreenLocked() -> Bool { state.withLock { $0.locked } }
    func isDisplayAsleep(_ id: UInt32) -> Bool { state.withLock { $0.asleep.contains(id) } }
    func displays() -> [DisplayGeometry] { state.withLock { $0.displays } }
    func pointer() -> (x: Double, y: Double) { state.withLock { $0.pointer } }
    func windows(of pid: pid_t) -> [CaptureSource.Rect] { state.withLock { $0.windows[pid] ?? [] } }
    func isAlive(_ process: TargetProcess) -> Bool { state.withLock { $0.alive.contains(process) } }
    func processes(bundleID: String) -> [TargetProcess] { state.withLock { $0.bundles[bundleID] ?? [] } }
    func frontApp() -> AppRef? { nil }

    func events() -> AsyncStream<CaptureSystemEvent> {
        let (stream, continuation) = AsyncStream<CaptureSystemEvent>.makeStream()
        let id = nextListener.withLock { n -> Int in
            n += 1
            return n
        }
        listeners.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.listeners.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }
}

/// A capture stream that only records what it was asked and delivers what
/// the test hands it.
final class FakeBackend: CaptureBackend {
    struct State {
        var started = false
        var stopped = false
        var rates: [Double] = []
        var sink: CaptureSink?
    }

    let request: CaptureRequest
    let failure: CaptureError?
    let state = Mutex(State())

    init(request: CaptureRequest, failure: CaptureError?) {
        self.request = request
        self.failure = failure
    }

    func start(sink: CaptureSink) async throws {
        if let failure { throw failure }
        state.withLock {
            $0.sink = sink
            $0.started = true
        }
    }

    func stop() async { state.withLock { $0.stopped = true } }
    func setFrameRate(_ fps: Double) { state.withLock { $0.rates.append(fps) } }

    var isRunning: Bool { state.withLock { $0.started && !$0.stopped } }
    var rates: [Double] { state.withLock { $0.rates } }

    /// One picture of the requested display (or of `area`), as the real backend would deliver it.
    func deliver(area: DisplayGeometry? = nil, changed: PixelRect? = nil, windows: Int? = nil) {
        let a = area ?? request.display
        let (w, h) = Mapping.frameSize(widthPt: a.widthPt, heightPt: a.heightPt, scale: a.scale)
        let image = CapturedImage(jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]), width: w, height: h, area: a, changed: changed,
                                  windows: windows, capturedAt: 0, frontApp: nil)
        state.withLock { $0.sink }?.frame(image)
    }

    func maskHold(_ reason: HoldReason?) { state.withLock { $0.sink }?.maskHold(reason) }
    func end(_ why: CaptureBackendStop) { state.withLock { $0.sink }?.ended(why) }
}

/// Every backend the capture made, in order.
final class BackendLog: Sendable {
    private let made = Mutex<[FakeBackend]>([])
    /// Failures for the next starts, in order.
    private let failures = Mutex<[CaptureError]>([])

    func failNext(_ error: CaptureError) { failures.withLock { $0.append(error) } }

    func make(_ request: CaptureRequest) -> any CaptureBackend {
        let failure = failures.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        let b = FakeBackend(request: request, failure: failure)
        made.withLock { $0.append(b) }
        return b
    }

    var all: [FakeBackend] { made.withLock { $0 } }
    var last: FakeBackend? { all.last }
    var count: Int { all.count }
}

/// Collects a capture's events as they arrive.
final class EventLog: Sendable {
    enum Entry: Equatable {
        case frame(seq: UInt32, display: UInt32, area: DisplayGeometry)
        case held(HoldReason)
        case resumed
        case failed(CaptureError?)
    }

    private final class Store: Sendable {
        let entries = Mutex<[Entry]>([])
        let frames = Mutex<[Frame]>([])
    }

    private let store = Store()
    private let task: Task<Void, Never>

    init(_ events: AsyncStream<ScreenEvent>) {
        let store = self.store
        task = Task {
            for await e in events {
                let entry: Entry
                switch e {
                case .frame(let f):
                    store.frames.withLock { $0.append(f) }
                    entry = .frame(seq: f.seq, display: f.mapping.display.id, area: f.mapping.display)
                case .held(let r): entry = .held(r)
                case .resumed: entry = .resumed
                case .failed(let err): entry = .failed(err as? CaptureError)
                }
                store.entries.withLock { $0.append(entry) }
            }
        }
    }

    deinit { task.cancel() }

    var all: [Entry] { store.entries.withLock { $0 } }
    var lastFrame: Frame? { store.frames.withLock { $0.last } }
    var frameCount: Int { store.frames.withLock { $0.count } }
    /// Events other than frames.
    var states: [Entry] {
        all.filter {
            if case .frame = $0 { return false }
            return true
        }
    }
}

/// Polls `condition` until it holds (a short real wait, for events that hop
/// between tasks); false after `seconds`.
func eventually(_ seconds: Double = 2, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return condition()
}

/// Lets already queued events arrive, then confirms nothing else did.
func settle() async {
    for _ in 0..<50 { await Task.yield() }
    try? await Task.sleep(nanoseconds: 20_000_000)
}

enum Screens {
    /// A 14-inch built-in display (main) and a 1x external display to its left (negative coordinates).
    static let builtIn = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1512, heightPt: 982, scale: 2)
    static let external = DisplayGeometry(id: 2, x: -1920, y: -100, widthPt: 1920, heightPt: 1080, scale: 1)
}

/// Fast settings: no periodic checks or app wait unless a test asks for them.
func testSettings(checkInterval: Double? = nil, appWait: Double = 0) -> ScreenCaptureSettings {
    var s = ScreenCaptureSettings()
    s.checkInterval = checkInterval
    s.appWait = appWait
    return s
}
