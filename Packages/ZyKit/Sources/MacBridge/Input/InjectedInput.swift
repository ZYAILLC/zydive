// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import CoreGraphics
import Foundation
import Synchronization

/// Input this app posts itself. Every event carries `InputEventTag`, which
/// is how the event tap tells it from the user's (it never counts as the
/// user taking over). The input path also marks the time it spends acting,
/// plus a short grace for events still in flight once it returns:
/// `posting` is for checks that see input without its tag, such as the
/// confirmation buttons, which must only take the user's own clicks.
public final class InjectedInput: Sendable {
    public static let shared = InjectedInput()
    /// Seconds after the input path returns during which input still counts as its own.
    public static let grace = 0.3

    private struct State {
        var active = 0
        var lastEnd = -Double.infinity
    }

    private let clock: @Sendable () -> Double
    private let state = Mutex(State())

    public init(clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    public func begin() { state.withLock { $0.active += 1 } }

    public func end() {
        let now = clock()
        state.withLock {
            $0.active = max(0, $0.active - 1)
            $0.lastEnd = now
        }
    }

    /// The input path is acting, or stopped less than `grace` seconds ago.
    public var posting: Bool {
        let now = clock()
        return state.withLock { $0.active > 0 || now - $0.lastEnd < Self.grace }
    }

    /// An event this app posted.
    public static func isOurs(_ event: CGEvent?) -> Bool {
        guard let event else { return false }
        return InputEventTag.isOurs(event.getIntegerValueField(.eventSourceUserData))
    }
}
