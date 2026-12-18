import Foundation

/// Who asked for an action. External tools and Antigravity are always asked
/// to confirm risky actions, even when the user turned "Ask me first" off.
public enum RequestOrigin: Hashable, Sendable {
    /// The user, by voice or typing (including instant commands).
    case user
    /// A saved routine the user started.
    case routine
    /// Another AI tool through the MCP server. `name` is what the tool
    /// reported about itself: display only, never trusted.
    case externalTool(name: String)
    /// Antigravity hosted by this app.
    case agy
    /// The realtime voice model.
    case liveModel

    /// Origins that are not the user's own request. Their risky actions are
    /// always confirmed, regardless of settings.
    public var isExternal: Bool {
        switch self {
        case .user, .routine: false
        case .externalTool, .agy, .liveModel: true
        }
    }

    /// Whether the request's text counts as the user's own words: a web
    /// site named in it is then not new to the task. Text another AI tool,
    /// Antigravity or the realtime model wrote never does, so it can never
    /// spare a new web site the question.
    public var speaksForUser: Bool { !isExternal }
}

/// What a risky action would do, as classified by the risk judge or the rules.
public enum RiskKind: String, Hashable, Sendable, Codable {
    case send, delete, pay, credential, quit, other
}

/// Why an action needs the user's confirmation. The confirmation title is
/// chosen from this reason alone, never from model or screen text.
public enum AskReason: Hashable, Sendable {
    /// A key combination that always asks (move to Trash, quit, close window, send).
    case riskyKeyCombo
    /// Typed text contains a line break.
    case multilineText
    /// The target element, or the dialog it is in, has a risky name.
    case riskyName(RiskKind)
    /// Typing into a secure (password) field. The prompt never shows the text.
    case secureField
    /// Return or space while the focused element is unknown.
    case unknownFocus
    /// Return in a text field where it may send a message.
    case returnMaySend
    /// Opening or typing a URL that was not seen before or carries parameters.
    case unfamiliarURL
    /// The risk judge scored the action at or above the threshold.
    case judged(RiskKind)
    /// The risk judge timed out, failed or answered in the wrong format.
    case judgeUnavailable
    /// No judge is configured and the local word list matched.
    case localWordList
    /// Typed text starts another agent, or spells a command in escape codes,
    /// or a typed terminal line grew too long to check.
    case riskyTypedText
    /// A key or mouse button held by an earlier line turns this line into
    /// something the earlier check never saw.
    case heldInput
    /// The task came from another AI tool (or another origin that is not
    /// the user): every action asks, even one the rules would let run.
    case externalRequest
}

/// Why an action is refused outright. These are never offered to the user
/// as "allow anyway".
public enum DenyReason: Hashable, Sendable {
    /// Dangerous terminal text (for example deleting the disk).
    case dangerousTerminalText
    /// Lock screen, log out, force quit and similar system key combinations.
    case systemKeyCombo
    /// Running something straight after downloading it.
    case downloadAndRun
    /// Starting another agent with its safety checks turned off.
    case unsafeAgentLaunch
    /// The current mode (explain, dry run) does not perform actions.
    case modeForbidsActions
    /// The command is not valid against the current frame or element table.
    case invalidTarget
    /// Text shown for the model asks for a password or code, holds a live
    /// link or wears the system's marks.
    case unsafeShownText
    /// `open` with a refused link: `file:`, another scheme, a user name or
    /// password in it, or a malformed address.
    case refusedLink
}

public enum Decision: Hashable, Sendable {
    case allow
    case ask(AskReason)
    case deny(DenyReason)
}

/// The safety gate's verdict for one line.
public struct Assessment: Sendable {
    public let decision: Decision
    /// Judge score 0...1, when a judge was consulted.
    public let risk: Double?
    /// Which rule or judge decided, for logs and parity checks.
    public let source: String
    /// True when decided without calling a model.
    public let fast: Bool

    public init(decision: Decision, risk: Double? = nil, source: String, fast: Bool) {
        self.decision = decision
        self.risk = risk
        self.source = source
        self.fast = fast
    }
}
