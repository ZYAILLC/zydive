// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Esc twice within `window` seconds stops everything. Pure logic: times are
/// `SessionClock` seconds.
public struct KillSwitch: Sendable {
    public var window: Double
    public private(set) var lastEscape: Double?
    public private(set) var reason: String?
    public var stopped: Bool { reason != nil }

    public init(window: Double = 1.0) { self.window = window }

    /// An Esc key-down at time `t`. True when this one triggers the stop.
    public mutating func onEscape(at t: Double) -> Bool {
        if let last = lastEscape, t - last >= 0, t - last <= window {
            trigger("Esc pressed twice")
            lastEscape = nil
            return true
        }
        lastEscape = t
        return false
    }

    /// An Esc key-down now.
    public mutating func onEscape(clock: any SessionClock) -> Bool { onEscape(at: clock.now()) }

    public mutating func trigger(_ why: String) {
        if reason == nil { reason = why }
    }

    public mutating func reset() {
        reason = nil
        lastEscape = nil
    }
}
