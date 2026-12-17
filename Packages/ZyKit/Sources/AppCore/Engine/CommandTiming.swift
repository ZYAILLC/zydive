import Foundation

/// When each stage of one command happened, in `SessionClock` seconds. Kept
/// in the local log for the speed report; the island's step durations come
/// from here. Never holds typed text: `verb` names the command only.
public struct CommandTiming: Hashable, Sendable, Codable {
    public var round: Int
    /// Position of the line in its reply, from 0.
    public var index: Int
    public var verb: String
    /// The frame the round was planned on was captured.
    public var frameAt: Double
    /// The request was sent.
    public var requestAt: Double
    /// Response headers arrived; nil when the planner does not report it.
    public var headersAt: Double?
    /// The first streamed text arrived.
    public var firstTokenAt: Double?
    /// The line was complete.
    public var lineDoneAt: Double
    /// The safety assessment was done.
    public var assessedAt: Double?
    /// The runner started on it (after earlier lines).
    public var startedAt: Double?
    /// The backend posted the last event.
    public var executedAt: Double?
    /// The screen first showed a change after it.
    public var reactedAt: Double?
    /// Seconds spent waiting for the user's confirmation.
    public var userWait: Double
    public var ok: Bool
    public var failure: FailureCode?
    /// Which rule or judge decided.
    public var decidedBy: String?
    /// The newest frame when the command started (for the reaction time).
    public var frameSeqBefore: UInt32?

    /// From the line being complete to its end, without the time the user
    /// took to answer; for the island's step list.
    public func durationMs(endedAt end: Double) -> Int {
        max(0, Int(((end - lineDoneAt - userWait) * 1000).rounded()))
    }
}

/// Where the loop writes what happened. The app writes it to the local log;
/// tests keep it in memory.
public protocol EngineLog: Sendable {
    func record(_ timing: CommandTiming) async
    /// A loop event in fixed English (`kind`) with plain fields (no typed
    /// text, no tokens).
    func event(_ kind: String, _ fields: [String: String]) async
}
