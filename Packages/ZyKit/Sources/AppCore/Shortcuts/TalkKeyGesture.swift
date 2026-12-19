import Foundation

/// Hold-to-talk with a tap mode: holding the talk shortcut talks while it is
/// held; a press shorter than `tapLimit` (0.25 s) means "tap to start, tap
/// again to end". Times are `SessionClock` seconds. Pure.
public struct TalkKeyGesture: Sendable {
    public enum Output: Equatable, Sendable {
        /// Start listening.
        case start
        /// Stop listening and use what was heard.
        case finish
        /// The press was a tap: listening goes on until the next press
        /// (the island says so).
        case keepListening
    }

    public static let tapLimit = 0.25

    private enum Phase: Equatable {
        case idle
        /// Key down since `at`, listening.
        case holding(at: Double)
        /// Released after a tap, still listening until the next press.
        case latched
        /// The press that ends a tap-started session; its release does nothing.
        case ending
    }

    private var phase = Phase.idle
    public var tapLimit: Double

    public init(tapLimit: Double = Self.tapLimit) { self.tapLimit = tapLimit }

    public var isListening: Bool {
        switch phase {
        case .holding, .latched: true
        case .idle, .ending: false
        }
    }

    /// The shortcut went down at `t` (key repeats are ignored).
    public mutating func pressed(at t: Double) -> Output? {
        switch phase {
        case .idle:
            phase = .holding(at: t)
            return .start
        case .latched:
            phase = .ending
            return .finish
        case .holding, .ending:
            return nil
        }
    }

    /// The shortcut went up at `t`.
    public mutating func released(at t: Double) -> Output? {
        switch phase {
        case .holding(let since):
            if t - since < tapLimit {
                phase = .latched
                return .keepListening
            }
            phase = .idle
            return .finish
        case .ending:
            phase = .idle
            return nil
        case .idle, .latched:
            return nil
        }
    }

    /// Listening ended some other way (stop, error): forget the gesture.
    public mutating func reset() { phase = .idle }
}
