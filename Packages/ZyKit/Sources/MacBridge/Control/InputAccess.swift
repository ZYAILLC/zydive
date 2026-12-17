import AppCore
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

/// The two macOS preference values behind the ⌃Space check, read without
/// changing anything.
public enum SystemShortcutReader {
    public static func current() -> SystemShortcutState {
        SystemShortcutState(
            symbolicHotKeys: UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(
                forKey: "AppleSymbolicHotKeys"),
            enabledInputSources: UserDefaults(suiteName: "com.apple.HIToolbox")?.array(
                forKey: "AppleEnabledInputSources") as? [[String: Any]])
    }
}

/// Which permission the event monitor runs on.
///
/// A listen-only tap that sees keys needs Input Monitoring, or
/// Accessibility (which the app needs anyway to act): with either the
/// system creates the tap, with neither it refuses (`UserInputTap.health`
/// then says so and takeover mode stays off). The hot keys
/// (`RegisterEventHotKey`) need no permission. That Accessibility alone is
/// enough for the signed app is still to be confirmed on a real Mac
/// (`ControlEndToEndTests` prints both permissions).
public struct ListenAccess: Equatable, Sendable {
    public var inputMonitoring: Bool
    public var accessibility: Bool

    public init(inputMonitoring: Bool, accessibility: Bool) {
        self.inputMonitoring = inputMonitoring
        self.accessibility = accessibility
    }

    /// Reads both without asking (no dialog).
    public static func current() -> ListenAccess {
        ListenAccess(inputMonitoring: CGPreflightListenEventAccess(), accessibility: AXIsProcessTrusted())
    }

    /// The event tap can watch keys (Esc twice, typing as takeover).
    public var canWatchKeys: Bool { inputMonitoring || accessibility }

    /// Onboarding needs a separate Input Monitoring step only when
    /// Accessibility is not granted either.
    public var needsInputMonitoringStep: Bool { !canWatchKeys }

    /// Shows the system's Input Monitoring prompt (first time only). Only
    /// for the onboarding button, never from tests.
    @discardableResult
    public static func request() -> Bool { CGRequestListenEventAccess() }
}

/// Secure input: while a password field has focus (or an app such as a
/// terminal turns it on), macOS hides the keyboard from event taps and
/// hot keys, so Esc twice and the global shortcuts may never arrive. The
/// task engine reads it before every round and line (`TargetProbe.secureInput`,
/// `MacTargetProbe`) and hears changes from `SecureInputWatch`: only the
/// step the user already allowed runs, then the task pauses
/// (`PauseReason.secureInput`) until Continue or Stop. Stop stays usable
/// from the island, which does not need the keyboard.
public enum SecureInput {
    /// Whether secure input is on anywhere in this session.
    public static var isEnabled: Bool { IsSecureEventInputEnabled() }

    /// The process that turned it on, when the session says so.
    public static var holderPID: pid_t? {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
        return (d["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value
    }
}

/// Polls secure input on the session clock and reports changes. The app
/// hands them to the engine in order through a stream:
///
/// ```swift
/// let (changes, feed) = AsyncStream<Bool>.makeStream()
/// let watch = SecureInputWatch(clock: clock) { feed.yield($0) }
/// Task { await watch.run() }
/// Task { await engine.followSecureInput(changes) }
/// ```
public final class SecureInputWatch: Sendable {
    private let clock: any SessionClock
    private let interval: Double
    private let read: @Sendable () -> Bool
    private let onChange: @Sendable (Bool) -> Void

    public init(
        clock: any SessionClock, interval: Double = 0.25, read: @escaping @Sendable () -> Bool = { SecureInput.isEnabled },
        onChange: @escaping @Sendable (Bool) -> Void
    ) {
        self.clock = clock
        self.interval = interval
        self.read = read
        self.onChange = onChange
    }

    /// Reports the current state at once, then every change, until the
    /// calling task is cancelled.
    public func run() async {
        var last = read()
        onChange(last)
        while !Task.isCancelled {
            do { try await clock.sleep(seconds: interval) } catch { return }
            let now = read()
            if now != last {
                last = now
                onChange(now)
            }
        }
    }
}
