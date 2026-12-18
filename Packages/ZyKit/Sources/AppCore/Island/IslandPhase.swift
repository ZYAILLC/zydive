import Foundation

/// What the floating island shows. Derived from the engine's event stream
/// and a few of the user's own actions (opening the text box, hovering);
/// see `IslandPresenter`.
public enum IslandPhase: String, Hashable, Sendable, CaseIterable, Codable {
    /// Only the mark and the microphone, as tall as the notch.
    case idle
    /// Mode, model, microphone, text box and Start.
    case input
    /// Waveform and the words heard so far.
    case listening
    /// Title, step list, elapsed time and Stop.
    case acting
    /// Acting, shrunk to the mark and the step counter ("2/4") once the
    /// pointer has been away for a while.
    case collapsed
    /// Steps and the confirmation card.
    case confirm
    /// A question with up to four options.
    case question
    /// The task paused because the user used the mouse or keyboard (or a
    /// confirmation went unanswered): End task / Continue.
    case takeover
    /// Summary or answer: Ask again / Close.
    case done
    /// Finished, but the result could not be confirmed.
    case unverified
    /// Could not finish: the reason and what to do.
    case failed
    /// The plan of a dry run, with the steps that would ask marked.
    case dryRun
    /// Explain mode: the current step and its explanation.
    case guide
    /// A live conversation: the latest sentence, who receives the data, time.
    case live
    /// Screen capture is paused (a password field, a missing permission...).
    case capturePaused

    /// The width class from the design's size table.
    public var size: IslandSize {
        switch self {
        case .idle, .collapsed: .compact
        case .input: .input
        case .listening: .listening
        case .acting, .confirm, .done: .working
        case .takeover, .failed, .dryRun, .unverified, .capturePaused: .notice
        case .question, .live: .question
        case .guide: .guide
        }
    }

    /// The colour of the state's title, so the state is told by colour and
    /// by its words (never by colour alone).
    public var tone: IslandTone {
        switch self {
        case .idle, .input, .dryRun: .neutral
        case .listening, .acting, .collapsed, .guide: .accent
        case .confirm, .question, .takeover, .unverified, .capturePaused: .waiting
        case .failed: .stop
        case .done, .live: .done
        }
    }

    /// A task (or live conversation) is under way: the island stays on its
    /// screen and does not follow the pointer to another one.
    public var holdsScreen: Bool {
        switch self {
        case .idle, .input, .done, .unverified, .failed: false
        default: true
        }
    }

    /// The island takes the keyboard only for the text box. Everything
    /// else (confirmations included) leaves the keyboard where it is.
    public var wantsKeyboard: Bool { self == .input }
}

/// Island widths from the design (points). `capsule` is the idle island on a
/// screen without a notch.
public enum IslandSize: String, Hashable, Sendable, CaseIterable, Codable {
    case compact, input, listening, working, notice, question, guide, capsule

    public var width: Double {
        switch self {
        case .compact: 290
        case .input: 480
        case .listening: 520
        case .working: 470
        case .notice: 400
        case .question: 420
        case .guide: 500
        case .capsule: 360
        }
    }
}

/// Title colours: accent (#8DBBFF), waiting (#FFC861), stop (#FF9A90),
/// done (#6FDDA3), or the neutral secondary text.
public enum IslandTone: String, Hashable, Sendable, Codable {
    case neutral, accent, waiting, stop, done
}
