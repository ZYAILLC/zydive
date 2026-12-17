import AppCore
import AppKit
import CoreGraphics
import Foundation
import LegacyCapture

/// Something that changes what the screen shows, independent of any one frame.
public enum CaptureSystemEvent: Hashable, Sendable {
    /// The user switched Spaces or a full-screen app took over.
    case spaceChanged
    /// The screen was locked (or another user took the session).
    case locked
    case unlocked
    /// The displays went to sleep (lid closed, idle sleep, system sleep).
    case displaysSlept
    case displaysWoke
    /// A display was added, removed or rearranged.
    case displaysChanged
}

/// What screen capture needs to know about the Mac, so the capture logic can
/// be tested with a simulated one (displays plugged and unplugged, windows
/// moved, the screen locked) without capturing anything.
public protocol CaptureSystem: Sendable {
    /// This process: its windows are never captured.
    var ownPID: pid_t { get }
    func hasScreenRecordingPermission() -> Bool
    /// True while the session is locked or the screen saver runs.
    func isScreenLocked() -> Bool
    func isDisplayAsleep(_ id: UInt32) -> Bool
    /// Active displays in Quartz global points, main display first.
    func displays() -> [DisplayGeometry]
    /// The pointer in Quartz global points.
    func pointer() -> (x: Double, y: Double)
    /// On-screen normal (layer 0) windows of one process, Quartz global points.
    func windows(of pid: pid_t) -> [CaptureSource.Rect]
    /// True while `process` still runs under its pid (same start time).
    func isAlive(_ process: TargetProcess) -> Bool
    /// Running instances of an app.
    func processes(bundleID: String) -> [TargetProcess]
    func frontApp() -> AppRef?
    /// System changes, as they happen. Each call returns a new stream; it
    /// stops observing when the stream is cancelled.
    func events() -> AsyncStream<CaptureSystemEvent>
}

/// The real Mac.
public struct LiveCaptureSystem: CaptureSystem {
    public init() {}

    public var ownPID: pid_t { getpid() }

    public func hasScreenRecordingPermission() -> Bool { CGPreflightScreenCaptureAccess() }

    public func isScreenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if (session["CGSSessionScreenIsLocked"] as? Bool) == true { return true }
        // Fast user switching: this session is not the one on screen.
        if let onConsole = session[kCGSessionOnConsoleKey as String] as? Bool, !onConsole { return true }
        return false
    }

    public func isDisplayAsleep(_ id: UInt32) -> Bool { CGDisplayIsAsleep(id) != 0 }

    public func displays() -> [DisplayGeometry] { Displays.all() }

    public func pointer() -> (x: Double, y: Double) {
        let p = Displays.pointer
        return (Double(p.x), Double(p.y))
    }

    public func windows(of pid: pid_t) -> [CaptureSource.Rect] {
        ScreenCapturer.windowBounds(pid: pid).map { CaptureSource.Rect(x: $0.x, y: $0.y, w: $0.w, h: $0.h) }
    }

    public func isAlive(_ process: TargetProcess) -> Bool { ProcessLookup.isAlive(process) }

    public func processes(bundleID: String) -> [TargetProcess] {
        guard !bundleID.isEmpty else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .compactMap { ProcessLookup.target(pid: $0.processIdentifier) }
    }

    public func frontApp() -> AppRef? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return AppRef(name: app.localizedName ?? "", bundleID: app.bundleIdentifier, pid: app.processIdentifier)
    }

    public func events() -> AsyncStream<CaptureSystemEvent> {
        AsyncStream { continuation in
            let observers = SystemObservers(continuation)
            continuation.onTermination = { _ in observers.remove() }
        }
    }
}

/// Notification observers and the display reconfiguration callback behind
/// one `events()` stream. Removed exactly once.
private final class SystemObservers: @unchecked Sendable {
    private let lock = NSLock()
    private var workspace: [NSObjectProtocol] = []
    private var distributed: [NSObjectProtocol] = []
    private var reconfiguration: UnsafeMutableRawPointer?

    /// Holds the continuation for the C callback.
    final class Sink: @unchecked Sendable {
        let continuation: AsyncStream<CaptureSystemEvent>.Continuation
        init(_ continuation: AsyncStream<CaptureSystemEvent>.Continuation) { self.continuation = continuation }
    }

    private static let displayCallback: CGDisplayReconfigurationCallBack = { _, flags, info in
        guard let info, !flags.contains(.beginConfigurationFlag) else { return }
        Unmanaged<Sink>.fromOpaque(info).takeUnretainedValue().continuation.yield(.displaysChanged)
    }

    init(_ continuation: AsyncStream<CaptureSystemEvent>.Continuation) {
        let center = NSWorkspace.shared.notificationCenter
        let names: [(Notification.Name, CaptureSystemEvent)] = [
            (NSWorkspace.activeSpaceDidChangeNotification, .spaceChanged),
            (NSWorkspace.screensDidSleepNotification, .displaysSlept),
            (NSWorkspace.willSleepNotification, .displaysSlept),
            (NSWorkspace.screensDidWakeNotification, .displaysWoke),
            (NSWorkspace.didWakeNotification, .displaysWoke),
            (NSWorkspace.sessionDidResignActiveNotification, .locked),
            (NSWorkspace.sessionDidBecomeActiveNotification, .unlocked),
        ]
        workspace = names.map { name, event in
            center.addObserver(forName: name, object: nil, queue: nil) { _ in continuation.yield(event) }
        }
        let dnc = DistributedNotificationCenter.default()
        let locks: [(String, CaptureSystemEvent)] = [
            ("com.apple.screenIsLocked", .locked),
            ("com.apple.screenIsUnlocked", .unlocked),
            ("com.apple.screensaver.didstart", .locked),
            ("com.apple.screensaver.didstop", .unlocked),
        ]
        distributed = locks.map { name, event in
            dnc.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { _ in continuation.yield(event) }
        }
        let sink = Unmanaged.passRetained(Sink(continuation)).toOpaque()
        if CGDisplayRegisterReconfigurationCallback(Self.displayCallback, sink) == .success {
            reconfiguration = sink
        } else {
            Unmanaged<Sink>.fromOpaque(sink).release()
        }
    }

    func remove() {
        lock.lock()
        let (ws, dist, sink) = (workspace, distributed, reconfiguration)
        workspace = []
        distributed = []
        reconfiguration = nil
        lock.unlock()
        ws.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        dist.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        if let sink {
            CGDisplayRemoveReconfigurationCallback(Self.displayCallback, sink)
            Unmanaged<Sink>.fromOpaque(sink).release()
        }
    }
}
