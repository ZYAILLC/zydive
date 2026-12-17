import Foundation

/// Processes of the apps the user never lets the model see (password
/// managers and the like). Whole-display captures leave them out with their
/// content filter and hold frames while one of them is running and not yet
/// left out (a content filter only knows the apps that ran when it was made).
///
/// Filled by the never-look guard in MacBridge as these apps launch and quit,
/// and by the password mask when it finds a window of one on screen first.
/// Every capturer reads one registry (`ScreenCapturer.excluded`, `shared` by
/// default), so tests can use their own.
public final class ExcludedProcesses: @unchecked Sendable {
    public static let shared = ExcludedProcesses()

    /// Posted (on the caller's thread, `object` is the registry) whenever the
    /// set changes, so a running whole-display capture rebuilds its filter.
    public static let changed = Notification.Name("ExcludedProcesses.changed")

    private let lock = NSLock()
    private var pids: Set<pid_t> = []

    public init() {}

    /// The processes to leave out right now.
    public var current: Set<pid_t> {
        lock.lock()
        defer { lock.unlock() }
        return pids
    }

    public func contains(_ pid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pids.contains(pid)
    }

    /// Replaces the whole set.
    public func set(_ new: Set<pid_t>) {
        lock.lock()
        let changed = pids != new
        pids = new
        lock.unlock()
        if changed { NotificationCenter.default.post(name: Self.changed, object: self) }
    }

    /// Adds one process. True when it was not there yet.
    @discardableResult
    public func insert(_ pid: pid_t) -> Bool {
        lock.lock()
        let inserted = pids.insert(pid).inserted
        lock.unlock()
        if inserted { NotificationCenter.default.post(name: Self.changed, object: self) }
        return inserted
    }

    public func remove(_ pid: pid_t) {
        lock.lock()
        let removed = pids.remove(pid) != nil
        lock.unlock()
        if removed { NotificationCenter.default.post(name: Self.changed, object: self) }
    }
}
