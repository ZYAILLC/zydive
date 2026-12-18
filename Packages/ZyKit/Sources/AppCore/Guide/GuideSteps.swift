import Foundation

/// One step of a guide as the island shows it.
public struct GuideStepRow: Hashable, Sendable, Identifiable {
    public let id: Int
    /// The step in the model's words: one line, cut to a short length.
    public let text: String
    public let status: StepUpdate.Status
}

/// The guide's steps for the island: the model's own short step titles
/// (in the user's language), which step the user is on, and how many there
/// are. Steps another plan replaced (skipped) are left out.
public struct GuideSteps: Hashable, Sendable {
    /// Longest step title shown.
    public static let maxText = 60

    private var order: [Int] = []
    private var latest: [Int: StepUpdate] = [:]

    public init() {}

    public mutating func apply(_ update: StepUpdate) {
        if latest[update.id] == nil { order.append(update.id) }
        latest[update.id] = update
    }

    public mutating func removeAll() {
        order.removeAll()
        latest.removeAll()
    }

    public var rows: [GuideStepRow] {
        order.compactMap { id in
            guard let u = latest[id], u.status != .skipped else { return nil }
            let text = Self.clean(u.text)
            return text.isEmpty ? nil : GuideStepRow(id: id, text: text, status: u.status)
        }
    }

    /// The step the user is on: the active one; when all are done, the last.
    public var current: GuideStepRow? {
        let r = rows
        return r.first { $0.status == .active || $0.status == .confirming } ?? r.last { $0.status == .done }
            ?? r.first
    }

    /// "2/3": the current step's position and the number of steps; nil
    /// without steps.
    public var progress: (current: Int, total: Int)? {
        let r = rows
        guard let c = current, let i = r.firstIndex(of: c) else { return nil }
        return (i + 1, r.count)
    }

    /// One line, without control characters, at most `maxText` characters
    /// (a cut one ends with an ellipsis).
    /// A title that asks for a password or code is not shown.
    static func clean(_ text: String) -> String {
        if ShownTextCheck.asksForSecret(text) { return "" }
        return PlainText.line(text, limit: maxText - 1)
    }
}
