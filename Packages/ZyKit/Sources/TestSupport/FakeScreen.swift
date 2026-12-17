import AppCore
import Foundation
import Synchronization

/// A `ScreenSource` driven by the test: it sends a frame, a hold or a
/// failure only when the test says so, and only while it is started, the
/// way a real source sends nothing after `stop()`.
///
/// Frames carry placeholder bytes (`"fake-frame <seq>"`), never a real
/// screenshot, so a test can tell from what a planner received which frame
/// was sent.
public final class FakeScreen: ScreenSource {
    public struct StartError: Error, Hashable, Sendable {
        public let reason: HoldReason
        public init(_ reason: HoldReason) { self.reason = reason }
    }

    private struct State {
        var running = false
        var scopes: [ShareScope] = []
        var stops = 0
        var nextSeq: UInt32 = 1
        var startError: StartError?
        /// Everything delivered to `events`, in order.
        var delivered: [ScreenEvent] = []
    }

    public let events: AsyncStream<ScreenEvent>
    private let continuation: AsyncStream<ScreenEvent>.Continuation
    private let clock: any SessionClock
    private let state = Mutex(State())
    public let width: Int
    public let height: Int

    /// A source with frames of `width` x `height` pixels (long edge at most 1280).
    public init(clock: any SessionClock = TestClock(), width: Int = 1280, height: Int = 800) {
        precondition(max(width, height) <= 1280, "frames are at most 1280 pixels on the long edge")
        (events, continuation) = AsyncStream<ScreenEvent>.makeStream(bufferingPolicy: .unbounded)
        self.clock = clock
        self.width = width
        self.height = height
    }

    // MARK: ScreenSource

    public func start(_ scope: ShareScope) async throws {
        try state.withLock { s in
            if let error = s.startError { throw error }
            s.running = true
            s.scopes.append(scope)
        }
    }

    public func stop() async {
        state.withLock { s in
            s.running = false
            s.stops += 1
        }
    }

    // MARK: Inspection

    public var isRunning: Bool { state.withLock { $0.running } }
    /// The scope of every `start` call, in order.
    public var startedScopes: [ShareScope] { state.withLock { $0.scopes } }
    public var stopCount: Int { state.withLock { $0.stops } }
    /// Number of frames delivered so far.
    public var framesDelivered: Int {
        state.withLock { s in s.delivered.filter { if case .frame = $0 { true } else { false } }.count }
    }

    /// Makes the next `start` throw (for example missing permission). Pass nil to clear.
    public func failNextStart(_ reason: HoldReason?) {
        state.withLock { $0.startError = reason.map(StartError.init) }
    }

    // MARK: Driving

    /// Sends the next frame (sequence numbers count up from 1) taken now on
    /// the clock. Returns nil, sending nothing, while the source is stopped.
    @discardableResult
    public func sendFrame(changed: PixelRect? = nil, frontApp: AppRef? = nil, windowCount: Int? = 1) -> Frame? {
        let now = clock.now()
        return state.withLock { s -> Frame? in
            guard s.running else { return nil }
            let frame = Self.frame(
                seq: s.nextSeq, width: width, height: height, capturedAt: now, changed: changed, frontApp: frontApp,
                windowCount: windowCount)
            s.nextSeq += 1
            s.delivered.append(.frame(frame))
            continuation.yield(.frame(frame))
            return frame
        }
    }

    /// Tells the consumer capture is paused. Ignored while stopped.
    @discardableResult
    public func hold(_ reason: HoldReason) -> Bool { deliver(.held(reason)) }

    /// Tells the consumer capture runs again. Ignored while stopped.
    @discardableResult
    public func resume() -> Bool { deliver(.resumed) }

    /// Reports a capture failure. Ignored while stopped.
    @discardableResult
    public func fail(_ error: any Error) -> Bool { deliver(.failed(error)) }

    /// Ends the event stream for good, as when the source is torn down.
    public func finish() { continuation.finish() }

    private func deliver(_ event: ScreenEvent) -> Bool {
        state.withLock { s in
            guard s.running else { return false }
            s.delivered.append(event)
            continuation.yield(event)
            return true
        }
    }

    /// A frame with placeholder image bytes, mapped 1:1 onto a display of the
    /// same size at the origin.
    public static func frame(
        seq: UInt32, width: Int = 1280, height: Int = 800, capturedAt: Double = 0, changed: PixelRect? = nil,
        frontApp: AppRef? = nil, windowCount: Int? = 1
    ) -> Frame {
        let display = DisplayGeometry(
            id: 1, x: 0, y: 0, widthPt: Double(width), heightPt: Double(height), scale: 1)
        return Frame(
            seq: seq, jpeg: placeholderBytes(seq: seq), width: width, height: height, capturedAt: capturedAt,
            mapping: Mapping(shotW: width, shotH: height, display: display), changed: changed,
            windowCount: windowCount, frontApp: frontApp)
    }

    /// The image bytes of fake frame `seq`.
    public static func placeholderBytes(seq: UInt32) -> Data { Data("fake-frame \(seq)".utf8) }
}
