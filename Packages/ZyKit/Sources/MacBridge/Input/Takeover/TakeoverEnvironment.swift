// Portions derived from Freefall (MIT). See NOTICE.
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// What the takeover path needs beyond `InputEnvironment`, replaceable in
/// tests: who is in front, how to bring the target forward, where the real
/// pointer is, and the time limits.
public struct TakeoverEnvironment: Sendable {
    /// The frontmost app's process.
    public var frontmostPID: @Sendable () -> pid_t?
    /// Asks the system once to bring `pid` to the front. Does not wait.
    public var activate: @Sendable (pid_t) -> Void
    /// The real pointer, Quartz global points: where a press without a point lands.
    public var pointer: @Sendable () -> CGPoint
    /// Whether keys must stay in the target app, so system shortcuts (app
    /// search, app switcher, screenshots, ...) are refused. True while only
    /// one app is shared; false when a whole display is shared. Lock, log
    /// out and Force Quit are refused either way.
    public var keysStayInApp: @Sendable () -> Bool
    /// How long to wait for the target to come to the front after the one
    /// request to bring it there, in seconds.
    public var frontWait: Double
    /// How often to look while waiting, in seconds.
    public var frontPoll: Double
    /// How long a press without a point waits for the real pointer to reach
    /// the point the last move sent it to, in seconds.
    public var pointerWait: Double
    /// Longest a key or mouse button stays held before it is let go, in seconds.
    public var holdLimit: Double
    /// How often the hold watchdog looks, in seconds.
    public var watchInterval: Double

    public init(
        frontmostPID: @escaping @Sendable () -> pid_t? = { FrontApp.pid() },
        activate: @escaping @Sendable (pid_t) -> Void = TakeoverEnvironment.bringForward,
        pointer: @escaping @Sendable () -> CGPoint = { CGEvent(source: nil)?.location ?? .zero },
        keysStayInApp: @escaping @Sendable () -> Bool = { true },
        frontWait: Double = 0.5, frontPoll: Double = 0.02, pointerWait: Double = 0.5, holdLimit: Double = 10,
        watchInterval: Double = 0.25
    ) {
        self.frontmostPID = frontmostPID
        self.activate = activate
        self.pointer = pointer
        self.keysStayInApp = keysStayInApp
        self.frontWait = frontWait
        self.frontPoll = frontPoll
        self.pointerWait = pointerWait
        self.holdLimit = holdLimit
        self.watchInterval = watchInterval
    }

    /// Brings `pid` forward through accessibility (works while this app is
    /// not active, which is the usual case), else asks Launch Services.
    public static let bringForward: @Sendable (pid_t) -> Void = { pid in
        let app = AXUIElementCreateApplication(pid)
        if AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success { return }
        _ = NSRunningApplication(processIdentifier: pid)?.activate()
    }
}
