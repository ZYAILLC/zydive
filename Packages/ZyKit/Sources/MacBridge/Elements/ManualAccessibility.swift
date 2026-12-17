// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Electron apps and Chromium browsers build the accessibility tree of their
/// web content only when an assistive app asks, through the attribute
/// `AXManualAccessibility`. That costs the app memory and CPU while on, so
/// the flag is read first, set only when off, and set back afterwards.
/// (`AXEnhancedUserInterface` is never set: it changes window behaviour.)
///
/// This ledger decides who is asked; it holds no accessibility handles, so
/// its rules are tested on their own. Processes are told apart by pid plus
/// start time: a process that later reuses a pid is asked again.
public struct ManualAccessibilityLedger: Sendable {
    public static let attribute = "AXManualAccessibility"

    /// What became of asking one process for the flag.
    public enum Outcome: Equatable, Sendable {
        /// It was off and the reader turned it on: ours to set back.
        case flipped
        /// Another assistive app or the user turned it on: not ours to turn off.
        case alreadyOn
        /// The app does not know the attribute (current Chrome builds its
        /// web tree for any assistive app without it): not asked again.
        case unsupported
        /// The set failed: asked again after `retryAfter`.
        case failed
    }

    /// A process whose set failed is asked again after this many seconds.
    public static let retryAfter = 2.0

    /// Chromium browsers by bundle id: like Electron apps, they build the
    /// accessibility tree of their web content only when asked.
    public static let chromiumBrowsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "org.chromium.Chromium",
        "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary",
        "com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly",
        "company.thebrowser.Browser",  // Arc
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera", "com.operasoftware.OperaGX",
    ]

    /// Where an Electron app keeps its framework, relative to the app bundle.
    public static let electronFramework = "Contents/Frameworks/Electron Framework.framework"

    /// Is this app asked for the flag: a Chromium browser, or an app built on Electron.
    public static func wants(bundleID: String?, electron: Bool) -> Bool {
        electron || bundleID.map(chromiumBrowsers.contains) ?? false
    }

    public private(set) var asked = Set<TargetProcess>()
    /// Checked and not concerned (neither Electron nor a known Chromium browser).
    public private(set) var skipped = Set<TargetProcess>()
    public private(set) var failedAt: [TargetProcess: Double] = [:]
    /// Turned on by the reader, in order: set back when reading stops.
    public private(set) var flipped: [TargetProcess] = []

    public init() {}

    /// True when `process` should be checked now.
    public func due(_ process: TargetProcess, now: Double) -> Bool {
        guard !asked.contains(process), !skipped.contains(process) else { return false }
        return failedAt[process].map { now - $0 >= Self.retryAfter } ?? true
    }

    public mutating func skip(_ process: TargetProcess) { skipped.insert(process) }

    /// Records an answer. True when the flipped list changed.
    @discardableResult
    public mutating func record(_ process: TargetProcess, _ outcome: Outcome, now: Double) -> Bool {
        switch outcome {
        case .flipped, .alreadyOn, .unsupported:
            asked.insert(process)
            failedAt[process] = nil
            guard outcome == .flipped else { return false }
            flipped.append(process)
            return true
        case .failed:
            failedAt[process] = now
            return false
        }
    }

    /// Turn the flag on unless it already is. `current`: its value, nil
    /// when unreadable; `supported`: false when the app answered that it
    /// has no such attribute; `set`: true when the app accepted the new value.
    public static func turnOn(current: Bool?, supported: Bool, set: () -> Bool) -> Outcome {
        guard supported else { return .unsupported }
        if current == true { return .alreadyOn }
        return set() ? .flipped : .failed
    }
}
