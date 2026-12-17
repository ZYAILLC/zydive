import AppCore
import Foundation
import Synchronization

/// An `InputBackend` that sends nothing and records every call.
///
/// It behaves like a real backend towards permits: each call first redeems
/// the permit for the line, target and mode it was given, and a rejected
/// permit means nothing is "performed" (the call is recorded with the
/// permit error and returns `.permitRejected` or `.modeForbidsInput`).
/// Tests check `performed` for what would have reached the target app and
/// `calls` for every attempt.
///
/// It stops like the real backend too: `stop()` takes effect at once, from
/// any thread, ends a call in flight as `.cancelled` without waiting for it,
/// and refuses every call as `.cancelled` until `resetStop()`. `releaseAll()`
/// waits for the call in flight, as the real backend's queue does, so a
/// stop that only released would wait for the whole `duration`.
public final class RecordingInput: InputBackend {
    public struct Call: Sendable {
        public let line: ParsedLine
        public let target: TargetProcess
        public let mode: RunMode
        public let axOnly: Bool
        public let frameSeq: UInt32?
        public let tableID: String?
        /// Why the permit was refused; nil when it was accepted.
        public let permitError: PermitError?
        /// Clock time when the call arrived.
        public let at: Double
        /// What the call returned.
        public let result: ActionResult

        /// True when the permit was accepted and the action counted as sent.
        public var performed: Bool { permitError == nil && result.code != .cancelled }
    }

    /// Decides the result of an accepted call. Called after the permit was
    /// redeemed and any `duration` has passed.
    public typealias Responder = @Sendable (ParsedLine, RunMode) -> ActionResult

    private struct State {
        var calls: [Call] = []
        var releases = 0
        var queued: [ActionResult] = []
        var inFlight = 0
        var stopped = false
        var stops = 0
        /// The waits of the calls in flight, by call.
        var waits: [UInt64: Task<Void, any Error>] = [:]
        var nextWait: UInt64 = 0
        /// `releaseAll` callers waiting for the call in flight to end.
        var idle: [CheckedContinuation<Void, Never>] = []
    }

    private let clock: any SessionClock
    private let duration: Double
    private let responder: Responder?
    private let state = Mutex(State())

    /// - Parameters:
    ///   - clock: time source for `Call.at`, `postedAt` and `duration`.
    ///   - duration: clock seconds each accepted action takes. Cancelling the
    ///     calling task during that time ends the call with `.cancelled`.
    ///   - responder: result of accepted calls when no queued result is
    ///     left. Defaults to success (via events, or takeover in takeover mode).
    public init(clock: any SessionClock = TestClock(), duration: Double = 0, responder: Responder? = nil) {
        self.clock = clock
        self.duration = duration
        self.responder = responder
    }

    /// Results for the next accepted calls, used before the responder.
    public func enqueue(_ results: ActionResult...) {
        state.withLock { $0.queued.append(contentsOf: results) }
    }

    public var calls: [Call] { state.withLock { $0.calls } }
    /// Calls whose permit was accepted and that were not cancelled.
    public var performed: [Call] { calls.filter(\.performed) }
    /// Canonical text of every performed line, in order.
    public var performedLines: [String] { performed.map(\.line.canonical) }
    /// Calls refused because of their permit.
    public var rejected: [Call] { calls.filter { $0.permitError != nil } }
    public var releaseAllCount: Int { state.withLock { $0.releases } }
    /// How often `stop()` was called.
    public var stopCount: Int { state.withLock { $0.stops } }
    /// Stopped by `stop()` and not allowed again since.
    public var isStopped: Bool { state.withLock { $0.stopped } }
    /// Accepted calls that are still running (inside `duration`).
    public var inFlightCount: Int { state.withLock { $0.inFlight } }

    public func perform(
        _ line: ParsedLine, permit: ExecutionPermit, target: TargetProcess, frame: Frame?, table: ElementTable?,
        mode: RunMode, axOnly: Bool
    ) async -> ActionResult {
        let arrived = clock.now()
        func record(_ permitError: PermitError?, _ result: ActionResult) -> ActionResult {
            let call = Call(
                line: line, target: target, mode: mode, axOnly: axOnly, frameSeq: frame?.seq, tableID: table?.id,
                permitError: permitError, at: arrived, result: result)
            state.withLock { $0.calls.append(call) }
            return result
        }

        do {
            try permit.redeem(for: line, target: target, mode: mode)
        } catch {
            return record(error, .failure(error.failureCode, detail: "permit rejected: \(error)"))
        }
        if isStopped { return record(nil, .failure(.cancelled, detail: "stopped")) }

        if duration > 0 {
            let clock = self.clock
            let seconds = duration
            let wait = Task { try await clock.sleep(seconds: seconds) }
            let id = state.withLock { s -> UInt64 in
                s.inFlight += 1
                s.nextWait += 1
                s.waits[s.nextWait] = wait
                if s.stopped { wait.cancel() }
                return s.nextWait
            }
            defer { endWait(id) }
            let outcome = await withTaskCancellationHandler { await wait.result } onCancel: { wait.cancel() }
            if case .failure = outcome {
                return record(nil, .failure(.cancelled, detail: "stopped while performing"))
            }
        }
        if isStopped { return record(nil, .failure(.cancelled, detail: "stopped while performing")) }

        let queued = state.withLock { $0.queued.isEmpty ? nil : $0.queued.removeFirst() }
        let result =
            queued ?? responder?(line, mode)
            ?? ActionResult(ok: true, via: mode == .takeover ? .takeover : .events, postedAt: clock.now())
        return record(nil, result)
    }

    /// Counted at once; returns when no call is in flight any more.
    public func releaseAll() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now = state.withLock { s -> Bool in
                s.releases += 1
                if s.inFlight == 0 { return true }
                s.idle.append(c)
                return false
            }
            if now { c.resume() }
        }
    }

    public func stop() {
        let waits = state.withLock { s -> [Task<Void, any Error>] in
            s.stopped = true
            s.stops += 1
            return Array(s.waits.values)
        }
        for w in waits { w.cancel() }
    }

    public func resetStop() { state.withLock { $0.stopped = false } }

    private func endWait(_ id: UInt64) {
        let idle = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.waits[id] = nil
            s.inFlight -= 1
            guard s.inFlight == 0 else { return [] }
            defer { s.idle = [] }
            return s.idle
        }
        for c in idle { c.resume() }
    }

    /// Waits (yielding, no real sleep) until at least `count` calls were
    /// recorded. Returns false if that did not happen within `maxYields`.
    public func waitForCalls(_ count: Int, maxYields: Int = 100_000) async -> Bool {
        for _ in 0..<maxYields {
            if state.withLock({ $0.calls.count }) >= count { return true }
            await Task.yield()
        }
        return state.withLock { $0.calls.count } >= count
    }
}
