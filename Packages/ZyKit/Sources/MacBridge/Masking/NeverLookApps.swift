import AppCore
import AppKit
import Foundation
import LegacyCapture
import Synchronization

/// The apps the user never lets the model see, by bundle id. Their windows
/// are left out of whole-display frames and blacked out where they show,
/// their UI elements are never read, and commands aimed at them are refused
/// (`NeverLookGuard`).
public struct NeverLookList: Equatable, Sendable, Codable {
    public var bundleIDs: Set<String>

    public init(bundleIDs: Set<String>) {
        self.bundleIDs = bundleIDs
    }

    /// Password managers on the list by default, by bundle id (several per
    /// app cover its current and earlier editions). The settings show the
    /// installed ones under the names their bundles give.
    public static let defaultBundleIDs: Set<String> = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.agilebits.onepassword-osx",
        "com.agilebits.onepassword4",  // 1Password
        "com.bitwarden.desktop",  // Bitwarden
        "com.dashlane.Dashlane", "com.dashlane.dashlanephonefinal",  // Dashlane
        "org.keepassxc.keepassxc",  // KeePassXC
        "com.apple.Passwords",  // Apple Passwords
        "com.apple.keychainaccess",  // Keychain Access
    ]

    /// The default list: the password managers that are installed
    /// (`installed` answers whether an app with that bundle id is).
    public static func defaults(installed: (String) -> Bool = NeverLookList.isInstalled) -> NeverLookList {
        NeverLookList(bundleIDs: defaultBundleIDs.filter(installed))
    }

    /// Whether Launch Services knows an app with this bundle id.
    public static func isInstalled(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    public func contains(_ bundleID: String?) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }
        return bundleIDs.contains(bundleID)
    }
}

/// Keeps the never-look processes registry (`ExcludedProcesses`) in step with
/// the running apps: every running app on the list is in it, an app is added
/// the moment it launches (capture holds frames until its filter leaves it
/// out) and removed when it quits. Also answers whether a process or app
/// must be left alone: element reading and the password mask ask
/// `isNeverLook(pid:)`; `MacInputBackend` asks `refuses(_:)` before every
/// command (background and takeover alike) and `refuses(bundleID:)` before
/// `open`, and refuses with `denied`.
public final class NeverLookGuard: Sendable {
    /// A running app: its pid and bundle id.
    public struct RunningApp: Equatable, Sendable {
        public var pid: pid_t
        public var bundleID: String?

        public init(pid: pid_t, bundleID: String?) {
            self.pid = pid
            self.bundleID = bundleID
        }
    }

    public let registry: ExcludedProcesses
    private let running: @Sendable () -> [RunningApp]
    private let lookup: @Sendable (pid_t) -> String?
    private let notifications: NotificationCenter
    private let current: Mutex<NeverLookList>
    /// Bundle ids already looked up, by pid (nil: not an app). A pid that is
    /// reused belongs to a process that launched since, which clears its entry.
    private let bundles = Mutex<[pid_t: String?]>([:])
    private let observers = Observers()

    /// Notification tokens (not Sendable themselves), behind a lock.
    private final class Observers: @unchecked Sendable {
        private let lock = NSLock()
        private var tokens: [NSObjectProtocol] = []

        func replace(with new: [NSObjectProtocol]) -> [NSObjectProtocol] {
            lock.lock()
            defer { lock.unlock() }
            let old = tokens
            tokens = new
            return old
        }
    }

    /// `running`: the apps running now; `lookup`: a process's bundle id
    /// (nil when it is not an app). `notifications`: where app launches and
    /// quits are posted (`NSWorkspace` notifications).
    public init(list: NeverLookList, registry: ExcludedProcesses = .shared,
                running: @escaping @Sendable () -> [RunningApp] = NeverLookGuard.runningApps,
                lookup: @escaping @Sendable (pid_t) -> String? = NeverLookGuard.bundleID(of:),
                notifications: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.registry = registry
        self.running = running
        self.lookup = lookup
        self.notifications = notifications
        self.current = Mutex(list)
    }

    deinit { stop() }

    public var list: NeverLookList { current.withLock { $0 } }

    /// Starts following app launches and quits, and fills the registry with
    /// the apps on the list that already run.
    public func start() {
        let names: [(Notification.Name, Bool)] = [
            (NSWorkspace.didLaunchApplicationNotification, true),
            (NSWorkspace.didTerminateApplicationNotification, false),
        ]
        let center = notifications
        let added = names.map { name, launched in
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.handle(RunningApp(pid: app.processIdentifier, bundleID: app.bundleIdentifier), launched: launched)
            }
        }
        observers.replace(with: added).forEach { center.removeObserver($0) }
        refresh()
    }

    /// Stops following launches. The registry keeps its contents.
    public func stop() {
        observers.replace(with: []).forEach { notifications.removeObserver($0) }
    }

    /// The user changed the list.
    public func setList(_ list: NeverLookList) {
        current.withLock { $0 = list }
        refresh()
    }

    /// One app launched (`launched`) or quit.
    public func handle(_ app: RunningApp, launched: Bool) {
        bundles.withLock { $0[app.pid] = nil }
        if launched {
            if list.contains(app.bundleID) { registry.insert(app.pid) }
        } else {
            registry.remove(app.pid)
        }
    }

    /// Recomputes the registry from the running apps.
    public func refresh() {
        let list = self.list
        registry.set(Set(running().filter { list.contains($0.bundleID) }.map(\.pid)))
    }

    /// True for a process of an app on the list: never read, never driven.
    /// A process the registry holds counts even when its bundle id cannot be read.
    public func isNeverLook(pid: pid_t) -> Bool {
        registry.contains(pid) || list.contains(bundleID(pid))
    }

    /// The bundle id of `pid`, looked up once.
    private func bundleID(_ pid: pid_t) -> String? {
        if let known = bundles.withLock({ $0[pid] }) { return known }
        let found = lookup(pid)
        bundles.withLock { $0[pid] = .some(found) }
        return found
    }

    /// True when commands must not operate this app: its bundle id is on the
    /// list, or its process is a never-look one.
    public func refuses(_ target: TargetProcess) -> Bool {
        list.contains(target.bundleID) || isNeverLook(pid: target.pid)
    }

    /// True when the app with this bundle id must not be opened or operated
    /// (`open` checks the app it would start, or the app a file opens in).
    public func refuses(bundleID: String) -> Bool { list.contains(bundleID) }

    public static func runningApps() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.map { RunningApp(pid: $0.processIdentifier, bundleID: $0.bundleIdentifier) }
    }

    public static func bundleID(of pid: pid_t) -> String? {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }
}
