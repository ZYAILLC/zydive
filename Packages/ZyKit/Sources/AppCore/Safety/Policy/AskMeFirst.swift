import Foundation

/// What turning "Ask me first" off changes. Refusals (step 2) never change.
/// Off only skips the confirmation for an action that is clearly a send or a
/// delete that can be undone. Everything else still asks:
///
/// - typing into a password field
/// - quitting an app or closing a window
/// - paying, entering credentials
/// - deleting for good, emptying the Trash
/// - opening a web site that is new to the task
/// - anything whose kind is unknown or `other` (no judge answer, the local
///   word list, multi-line text, held keys, unknown focus ...)
///
/// Lines from external tools, Antigravity and the realtime model always
/// behave as if it were on.
public enum AskMeFirst {
    /// Whether a line that needs confirmation still asks with "Ask me first" off.
    public static func stillAsks(reason: AskReason, kind: RiskKind?, permanent: Bool) -> Bool {
        switch reason {
        case .secureField, .unfamiliarURL:
            return true
        default:
            break
        }
        switch kind {
        case .send?: return false
        case .delete?: return permanent
        case .pay?, .credential?, .quit?, .other?, nil: return true
        }
    }

    /// Whether the setting applies to lines from `origin`.
    public static func applies(to origin: RequestOrigin) -> Bool { !origin.isExternal }

    /// Interface text for the notice shown when the user turns it off: what
    /// will run without asking, and what still asks. Keys of the Settings
    /// string table.
    public static let offNotice: [LocalizedText] = [
        LocalizedText("settings.safety.askMeFirst.offNotice.title"),
        LocalizedText("settings.safety.askMeFirst.offNotice.runs"),
        LocalizedText("settings.safety.askMeFirst.offNotice.stillAsks"),
        LocalizedText("settings.safety.askMeFirst.offNotice.otherTools"),
    ]
}
