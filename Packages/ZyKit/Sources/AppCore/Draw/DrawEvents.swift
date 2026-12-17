// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Something that happened to the drawings outside the model's control.
public enum DrawEvent: String, Sendable, CaseIterable {
    /// All drawings were wiped.
    case cleared
    /// Some drawings were removed.
    case dismissed
    /// Drawings moved with their window or element.
    case moved
    /// Drawing was turned off.
    case paused
    /// Drawing was turned back on.
    case resumed
}

/// Who caused a `DrawEvent`.
public enum DrawEventCause: String, Sendable {
    /// The user (Esc, a click on the drawing, the menu).
    case user
    /// The overlay itself (a window closed, a limit).
    case overlay
}

/// Feedback lines for the model about its drawings (fixed English).
public enum DrawFeedback {
    public static func line(_ event: DrawEvent, ids: [String] = [], by cause: DrawEventCause = .user) -> String {
        let names = ids.isEmpty ? "a drawing" : ids.map { "@" + $0 }.joined(separator: ", ")
        switch event {
        case .cleared:
            return cause == .user
                ? "The user cleared your drawings. Do not draw them again unless asked." : "Your drawings were cleared."
        case .dismissed:
            return cause == .overlay
                ? "The overlay removed \(names)." : "The user dismissed \(names). Do not draw it again unless asked."
        case .moved:
            return "\(names) moved with its window or element: the screen changed, look again before clicking."
        case .paused:
            return "The user paused drawing: draw lines are not shown until they turn it back on. Answer with say."
        case .resumed:
            return "Drawing is back on."
        }
    }
}

/// What a drawing did, for the history list. The interface turns `key`
/// into text in the user's language (`history.draw.<key>`); `text` is the
/// drawing's own label, at most 40 characters, when it has one worth showing.
public struct DrawSummary: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case highlighted, circled, line, arrow, drew, marked, step, labelled, note, erased, answered
    }

    public let kind: Kind
    /// The step number of a `step` badge.
    public let step: Int?
    public let text: String?

    public init(_ d: DrawCommand) {
        let kind: Kind
        switch d.shape {
        case .box, .highlight: kind = .highlighted
        case .circle, .ellipse: kind = .circled
        case .line: kind = .line
        case .arrow: kind = .arrow
        case .stroke, .pen: kind = .drew
        case .marker: kind = .marked
        case .step: kind = .step
        case .label, .text: kind = .labelled
        case .card: kind = .note
        case .erase: kind = .erased
        case .answer: kind = .answered
        }
        self.kind = kind
        self.step = d.shape == .step ? (d.stepNumber ?? 1) : nil
        let shown = [Kind.note, .erased, .answered].contains(kind) ? nil : (d.label ?? d.text)
        self.text = shown.flatMap { $0.isEmpty ? nil : Array($0.unicodeScalars.prefix(40)).string }
    }

    /// The string table key for the interface.
    public var key: String { "history.draw." + kind.rawValue + (text == nil ? "" : ".named") }
}
