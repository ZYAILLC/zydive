import Foundation

/// One step of the plan the model wrote with `plan`, and whether `task done N`
/// marked it finished.
public struct PlanStep: Hashable, Sendable {
    public let text: String
    public let done: Bool

    public init(_ text: String, done: Bool = false) {
        self.text = text
        self.done = done
    }
}

/// A command that went through the runner this task, and how it ended.
public struct ExecutedCommand: Hashable, Sendable {
    /// The canonical command line.
    public let line: String
    public let ok: Bool
    /// Why it failed or what it found, in fixed English (a `FailureCode` raw
    /// value, a refusal reason). May quote app text.
    public let detail: String?

    public init(_ line: String, ok: Bool, detail: String? = nil) {
        self.line = line
        self.ok = ok
        self.detail = detail
    }
}

/// The user's notes for the app in front.
public struct FrontAppNotes: Hashable, Sendable {
    public let app: String
    public let notes: [String]

    public init(app: String, notes: [String]) {
        self.app = app
        self.notes = notes
    }
}

/// What the user set up in advance: custom instructions, memory and notes
/// for the app in front. Preferences only: they never change a safety rule,
/// and the context says so.
public struct UserPreferences: Hashable, Sendable {
    /// Free text from settings; each line becomes one preference.
    public var customInstructions: String
    /// What the memory store remembered about the user (the user's own words).
    public var memory: [String]
    /// Notes for the app in front, if it has any.
    public var appNotes: FrontAppNotes?

    public init(customInstructions: String = "", memory: [String] = [], appNotes: FrontAppNotes? = nil) {
        self.customInstructions = customInstructions
        self.memory = memory
        self.appNotes = appNotes
    }

    public static let none = UserPreferences()
}

/// Everything the planning model is told about the current turn, besides the
/// screenshot. `ContextBuilder` renders it in a fixed order.
public struct PlanContext: Sendable {
    /// The request as the user said or typed it (the question, in Guide mode).
    public var task: String
    /// What the user said after the task started, oldest first.
    public var followUps: [String]
    public var preferences: UserPreferences
    /// The steps from the model's `plan` line, in order.
    public var steps: [PlanStep]
    /// The model's own `note` lines, oldest first.
    public var notes: [String]
    /// Size in pixels of the attached screenshot.
    public var screenWidth: Int
    public var screenHeight: Int
    /// Pointer position in screenshot pixels, when known.
    public var pointer: (x: Int, y: Int)?
    /// Name of the app in front, when known.
    public var frontApp: String?
    /// This turn's element table for the app in front.
    public var elements: ElementTable?
    /// Keys (and mouse buttons) held down by earlier commands.
    public var heldKeys: [String]
    /// Commands run so far, oldest first.
    public var executed: [ExecutedCommand]
    /// Refusals, failures and checks the model should know about, oldest first.
    public var feedback: [String]
    /// Fixed English notes from the task loop for this turn (for example that
    /// the user just took over and the screen must be read again).
    public var hints: [String]
    public var mode: RunMode
    public var coordinates: CoordinateSpace
    public var turn: Int
    public var maxTurns: Int

    public init(
        task: String, followUps: [String] = [], preferences: UserPreferences = .none, steps: [PlanStep] = [],
        notes: [String] = [], screenWidth: Int, screenHeight: Int, pointer: (x: Int, y: Int)? = nil,
        frontApp: String? = nil, elements: ElementTable? = nil, heldKeys: [String] = [],
        executed: [ExecutedCommand] = [], feedback: [String] = [], hints: [String] = [], mode: RunMode,
        coordinates: CoordinateSpace = .pixels, turn: Int, maxTurns: Int
    ) {
        self.task = task
        self.followUps = followUps
        self.preferences = preferences
        self.steps = steps
        self.notes = notes
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.pointer = pointer
        self.frontApp = frontApp
        self.elements = elements
        self.heldKeys = heldKeys
        self.executed = executed
        self.feedback = feedback
        self.hints = hints
        self.mode = mode
        self.coordinates = coordinates
        self.turn = turn
        self.maxTurns = maxTurns
    }

    /// The same context for a frame: its size and front app.
    public init(
        task: String, frame: Frame, mode: RunMode, coordinates: CoordinateSpace = .pixels, turn: Int, maxTurns: Int
    ) {
        self.init(
            task: task, screenWidth: frame.width, screenHeight: frame.height, frontApp: frame.frontApp?.name,
            mode: mode, coordinates: coordinates, turn: turn, maxTurns: maxTurns)
    }
}
