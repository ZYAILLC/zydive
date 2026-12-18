import Foundation

/// How commands are carried out.
public enum RunMode: String, Hashable, Sendable, Codable, CaseIterable {
    /// Plan and check every step, perform nothing.
    case dryRun
    /// Act on the target app without taking the user's mouse or focus.
    case background
    /// Use the real mouse and keyboard; any user movement stops it.
    case takeover
    /// Explain and point; never act.
    case guide

    /// Whether this mode may send any input at all. Checked by the command
    /// runner before a permit is issued and again when the permit is redeemed.
    public var performsInput: Bool {
        switch self {
        case .background, .takeover: true
        case .dryRun, .guide: false
        }
    }

    /// Whether guide mode is offered to the user. It points things out on
    /// the drawing layer, which does not exist yet, so until it does the
    /// mode is not offered anywhere (settings, the island's mode switch)
    /// and a stored choice of it starts tasks as a dry run, which acts on
    /// nothing.
    /// Turn this on to offer it again; nothing else needs to change.
    public static let guideOffered = false

    /// The modes the island's mode switch steps through, in order.
    public static var islandCycle: [RunMode] {
        [.background, .takeover, .dryRun, .guide].filter(\.isOffered)
    }

    /// The modes the default-mode setting offers, in order (take over only
    /// when `allowTakeover`).
    public static func defaultModeChoices(allowTakeover: Bool) -> [RunMode] {
        [.dryRun, .background, .takeover, .guide].filter { $0.isOffered && ($0 != .takeover || allowTakeover) }
    }

    /// The mode can be chosen now.
    public var isOffered: Bool { self != .guide || Self.guideOffered }

    /// This mode, or a dry run when it is not offered now. A mode the user
    /// cannot choose never turns into one that acts.
    public var offeredOrDryRun: RunMode { isOffered ? self : .dryRun }
}

/// The process an action is aimed at. `startedAt` guards against pid reuse:
/// a different process that later gets the same pid does not match.
public struct TargetProcess: Hashable, Sendable {
    public let pid: pid_t
    public let startedAt: Date
    public let bundleID: String?

    public init(pid: pid_t, startedAt: Date, bundleID: String?) {
        self.pid = pid
        self.startedAt = startedAt
        self.bundleID = bundleID
    }
}

/// Finite list of failure reasons. The UI looks up its bilingual text by
/// code; the model gets fixed English feedback. Raw values are stable and
/// appear in logs.
public enum FailureCode: String, Hashable, Sendable, Codable, CaseIterable {
    /// The element changed role, name or position since it was planned.
    case staleTarget = "stale_target"
    /// The element or point could not be found.
    case notFound = "not_found"
    /// The target app is not frontmost and could not be brought forward.
    case targetNotFrontmost = "target_not_frontmost"
    /// The target process is gone or is a different process now.
    case targetGone = "target_gone"
    /// The safety gate refused the action.
    case denied
    /// The user declined the confirmation.
    case refused
    /// Nobody answered the confirmation in time.
    case confirmTimeout = "confirm_timeout"
    /// The permit was missing, already used or for another line.
    case permitRejected = "permit_rejected"
    /// The mode does not perform input (explain, dry run).
    case modeForbidsInput = "mode_forbids_input"
    /// The task was stopped while the action was pending.
    case cancelled
    /// The user moved the mouse or typed during takeover.
    case userTookOver = "user_took_over"
    /// Accessibility could not perform the action (and no fallback was allowed).
    case accessibilityFailed = "accessibility_failed"
    /// Posting the input events failed.
    case eventFailed = "event_failed"
    /// The action ran but nothing visible changed.
    case noVisibleChange = "no_visible_change"
    /// A required permission (Accessibility, Screen Recording) is missing.
    case permissionMissing = "permission_missing"
    /// The command is not supported in this mode or on this target.
    case unsupported
    /// The point is covered by another app's window (or by no window of the
    /// target at all), so the input would not land where the model aimed.
    case occluded
    /// A text write was accepted but could not be read back. It is never
    /// retried as an append, so nothing gets typed twice.
    case replacementUnverified = "replacement_unverified"
    /// Neither accessibility nor input sent to the process had any effect;
    /// only takeover (the real mouse and keyboard) can do this.
    case needsTakeover = "needs_takeover"
    /// macOS secure input is on (a password field has focus): only a step
    /// the user allowed runs, then the task pauses.
    case secureInput = "secure_input"
}

/// How an action was carried out.
public enum Via: String, Hashable, Sendable, Codable {
    /// Through the accessibility API (press, set value, focus).
    case accessibility
    /// Synthesized mouse and keyboard events sent to the target process.
    case events
    /// Real mouse and keyboard in takeover mode.
    case takeover
    /// Launch Services (`open`).
    case launch
    /// Nothing was sent (feedback-only commands, refusals).
    case none
}

public struct ActionResult: Sendable {
    public let ok: Bool
    public let code: FailureCode?
    /// Internal English detail for logs and model feedback; never shown in the UI.
    public let detail: String?
    public let via: Via
    /// `SessionClock` seconds when the last event was posted.
    public let postedAt: Double?

    public init(ok: Bool, code: FailureCode? = nil, detail: String? = nil, via: Via, postedAt: Double? = nil) {
        self.ok = ok
        self.code = code
        self.detail = detail
        self.via = via
        self.postedAt = postedAt
    }

    public static func failure(_ code: FailureCode, detail: String? = nil) -> ActionResult {
        ActionResult(ok: false, code: code, detail: detail, via: .none)
    }
}

/// Carries out one checked command. Implementations must call
/// `permit.redeem(for:target:mode:)` before sending anything and return
/// `.permitRejected` / `.modeForbidsInput` when it fails.
public protocol InputBackend: Sendable {
    func perform(
        _ line: ParsedLine, permit: ExecutionPermit, target: TargetProcess, frame: Frame?, table: ElementTable?,
        mode: RunMode, axOnly: Bool
    ) async -> ActionResult

    /// Releases every key and mouse button this backend holds. May wait for
    /// the command in flight: call `stop()` first.
    func releaseAll() async

    /// Stops input at once, from any thread: no further event goes out
    /// (releases still do) and a command in flight ends as `.cancelled`,
    /// until `resetStop()`. Never waits for the command in flight.
    func stop()

    /// Allows input again after `stop()`.
    func resetStop()
}
