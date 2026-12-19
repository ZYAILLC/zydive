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

/// "Let the judge decide": where a fixed rule would ask the user (a key
/// combination, a risky name, Return that may send, an unknown focus, text
/// with line breaks ...), the risk judge is asked first, told what the rule
/// found. The action runs when the judge finds it harmless; the user is
/// asked when the judge finds it risky, and when it does not answer.
///
/// Unchanged by it: refusals; typing into a password field, which always
/// asks; what the judge itself found risky; and lines from other AI tools
/// and Antigravity, which ask as before. A web address the user did not
/// name runs without the judge when it is a site's front page and nothing
/// else (`SiteCheck.isBare`): nothing can leave through it. When the judge
/// does not answer
/// about a line no rule flagged, the local word list decides, as it does
/// without a judge.
public enum JudgeDecides {
    /// Whether the setting applies to lines from `origin`: the user's own
    /// requests, routines and live conversations.
    public static func applies(to origin: RequestOrigin) -> Bool {
        switch origin {
        case .user, .routine, .liveModel: true
        case .externalTool, .agy: false
        }
    }

    /// What the judge is told about a rule's question; nil for a question
    /// the judge is not asked about.
    static func note(_ reason: AskReason) -> String? {
        let found: String
        switch reason {
        case .secureField, .judged, .judgeUnavailable, .externalRequest: return nil
        case .riskyKeyCombo: found = "this key combination can send, delete, close or quit"
        case .multilineText: found = "the text has line breaks, and a line break may send or run it"
        case .riskyName(let kind): found = "the target, or the dialog it is in, has a name that suggests \(kind)"
        case .unknownFocus: found = "the focused element could not be read"
        case .returnMaySend: found = "Return in this field may send a message"
        case .unfamiliarURL: found = "it opens a web address the user did not name"
        case .localWordList: found = "the request or the target has a risky word"
        case .riskyTypedText: found = "the typed text may start another agent or run a command"
        case .heldInput: found = "a key or button held by an earlier step changes what this does"
        }
        return "a fixed rule flagged it: " + found
    }
}

/// Letting other AI tools use the app (the MCP service).
public enum OtherAITools {
    /// Interface text shown before the user turns it on: what the tools can
    /// do, what still asks, and where what they see goes. Keys of the
    /// Settings string table.
    public static let onNotice: [LocalizedText] = [
        LocalizedText("settings.safety.otherTools.onNotice.title"),
        LocalizedText("settings.safety.otherTools.onNotice.sees"),
        LocalizedText("settings.safety.otherTools.onNotice.asks"),
        LocalizedText("settings.safety.otherTools.onNotice.sentTo"),
        LocalizedText("settings.safety.otherTools.onNotice.off"),
    ]
}
