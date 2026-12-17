import Foundation

/// One command the model (or an instant command, or an external tool) asked for.
///
/// Only the commands every part of the app already relies on are listed so
/// far; the command parser adds the rest of the command set (clicks, typing,
/// keys, scrolling, drawing, `open`, `ask`, `plan`, ...) together with its
/// parity data. Coordinates in any command are always screenshot pixels.
public enum Command: Sendable, Equatable {
    /// Tell the user something short. A round with only `say` counts as a question.
    case say(String)
    /// Remember something for later rounds.
    case note(String)
    /// Pause for the given milliseconds (0...10000).
    case wait(milliseconds: Int)
    /// The task is finished; the text summarises what was done.
    case done(String)
}

/// A command together with the exact line it came from.
public struct ParsedLine: Sendable {
    /// Unique per parsed line. An `ExecutionPermit` is bound to this id, so a
    /// permit issued for one line can never authorize another line, even one
    /// with identical text.
    public let id: UUID
    public let command: Command
    /// Normalised text, used for safety checks, logs and duplicate detection.
    public let canonical: String
    /// The line as the model wrote it.
    public let asWritten: String
    /// Position of the line within its round, from 0.
    public let index: Int

    public init(id: UUID = UUID(), command: Command, canonical: String, asWritten: String, index: Int) {
        self.id = id
        self.command = command
        self.canonical = canonical
        self.asWritten = asWritten
        self.index = index
    }
}
