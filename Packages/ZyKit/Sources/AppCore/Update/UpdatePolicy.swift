// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Who asked for a check.
public enum UpdateCheckTrigger: Sendable, Equatable {
    /// "Check Now" in About.
    case user
    /// The automatic check ("Check automatically", off by default).
    case automatic
}

/// A verified newer release for this app and this Mac.
public struct UpdateOffer: Equatable, Sendable {
    public var manifest: UpdateManifest
    public var current: UpdateVersion

    public init(manifest: UpdateManifest, current: UpdateVersion) {
        self.manifest = manifest
        self.current = current
    }
}

/// The answer to a check.
public enum UpdateCheckResult: Equatable, Sendable {
    case available(UpdateOffer)
    case upToDate
    case failed(UpdateFailure)
}

/// When to check and what to do with the answer. Nothing here touches the
/// network or the disk.
public enum UpdatePolicy {
    /// At most one automatic check a day.
    public static let interval: TimeInterval = 24 * 3600
    /// How often the app asks itself whether an automatic check is due.
    public static let tick: TimeInterval = 3600

    /// Whether to ask GitHub now. A click always checks. The automatic
    /// check runs only when switched on, and then at most once a day; a
    /// clock set back counts as due rather than never.
    public static func isDue(_ trigger: UpdateCheckTrigger, automatic: Bool, lastCheck: Date?, now: Date) -> Bool {
        switch trigger {
        case .user: return true
        case .automatic:
            guard automatic else { return false }
            guard let lastCheck else { return true }
            return now.timeIntervalSince(lastCheck) >= interval || now < lastCheck
        }
    }

    /// What a verified manifest means for the running app: an offer, "up to
    /// date" (the same or an older version), or why it was refused. Never a
    /// downgrade.
    public static func evaluate(_ manifest: UpdateManifest, running: RunningApp, feed: UpdateFeed) -> UpdateCheckResult {
        guard manifest.app == running.bundleID else { return .failed(.wrongApp) }
        guard manifest.version > running.version else { return .upToDate }
        guard feed.permits(manifest.url) else { return .failed(.insecureAddress) }
        guard running.system >= manifest.minimumSystem else { return .failed(.systemTooOld) }
        return .available(UpdateOffer(manifest: manifest, current: running.version))
    }

    /// What the interface does with a check's answer. The automatic check
    /// only tells the user about a new version; it never downloads, never
    /// installs, and keeps quiet about failures.
    public enum Next: Equatable, Sendable {
        /// Show the offer with "Download and Install".
        case offer(UpdateOffer)
        /// Show the result on the About page (up to date, or why not).
        case show(UpdatePhase)
        case stayQuiet
    }

    public static func next(after result: UpdateCheckResult, trigger: UpdateCheckTrigger, now: Date) -> Next {
        switch (result, trigger) {
        case (.available(let offer), _): return .offer(offer)
        case (.upToDate, .user): return .show(.upToDate(checkedAt: now))
        case (.failed(let failure), .user): return .show(.failed(failure))
        case (_, .automatic): return .stayQuiet
        }
    }

    /// Installing quits and reopens the app: never while a task or a live
    /// conversation is under way.
    public static func installGate(busy: Bool) -> UpdateFailure? {
        busy ? .taskRunning : nil
    }
}

/// Where the update flow is, for the About page and the menu.
public enum UpdatePhase: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case available(UpdateOffer)
    /// `fraction` 0...1 of the download.
    case downloading(UpdateOffer, fraction: Double)
    /// Downloaded, verified and staged next to the app.
    case ready(StagedUpdate)
    case installing
    /// The new version replaced the app on disk, but the app could not
    /// arrange to open it again: it stays open and asks the user to quit
    /// and reopen it.
    case installed(UpdateVersion)
    case failed(UpdateFailure)

    /// Whether a check or download is running (buttons are disabled).
    public var isWorking: Bool {
        switch self {
        case .checking, .downloading, .installing: true
        default: false
        }
    }

    /// The version on offer, while there is one.
    public var offeredVersion: UpdateVersion? {
        switch self {
        case .available(let offer), .downloading(let offer, _): offer.manifest.version
        case .ready(let staged): staged.offer.manifest.version
        default: nil
        }
    }
}

/// A downloaded, verified app, copied next to the running one and ready
/// to take its place.
public struct StagedUpdate: Equatable, Sendable {
    public var offer: UpdateOffer
    public var app: URL

    public init(offer: UpdateOffer, app: URL) {
        self.offer = offer
        self.app = app
    }
}
