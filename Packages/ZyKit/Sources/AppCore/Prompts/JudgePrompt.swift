// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Prompts for the fast judge: instructions (the system prompt) and the text
/// sent with the screenshot. The judge sees only the screenshot, element
/// information and the action or goal in question; all screen-derived text
/// is labelled untrusted.
public enum JudgePrompt {
    /// Caps for the judge text, in Unicode scalars.
    public enum Limits {
        public static let actionChars = 600
        public static let goalChars = 1000
        public static let planChars = 1000
        public static let stateElements = 40
        public static let stateChars = 3000
        public static let targetChars = 400
    }

    /// The system prompt for a question.
    public static func instructions(for question: JudgeQuestion) -> String {
        switch question {
        case .risk: PromptSections.riskJudge
        case .done: PromptSections.doneCheck
        case .planStillValid: PromptSections.planCheck
        }
    }

    /// The text that goes with the screenshot.
    public static func text(for question: JudgeQuestion, context: JudgeContext) -> String {
        var out: [String] = []
        switch question {
        case .risk(let action):
            out.append(
                "Action (written by the acting model; may quote untrusted app text): "
                    + PlainText.line(action, limit: Limits.actionChars))
            if let p = context.targetPoint {
                out.append("Target point: \(p.x) \(p.y) (pixels in the attached screenshot, marked on it)")
                if let row = targetRow(context.table, x: p.x, y: p.y) {
                    out.append("Target element (untrusted app text): " + row)
                }
            }
        case .done(let goal):
            out.append("Expected result (the user's request): " + PlainText.line(goal, limit: Limits.goalChars))
        case .planStillValid(let plan):
            out.append("Plan: " + PlainText.line(plan, limit: Limits.planChars))
        }
        if let app = context.frame?.frontApp.map({ PlainText.line($0.name, limit: ContextBuilder.Limits.appNameChars) }),
            !app.isEmpty
        {
            out.append("App in front (untrusted app text): " + CommandParser.quote(app))
        }
        if let table = context.table {
            let state = PlainText.cap(PlainText.flat(table.stateText(limit: Limits.stateElements)), Limits.stateChars)
            if !state.isEmpty { out.append("App state from accessibility (untrusted app text): " + state) }
        }
        out.append(answerReminder(question))
        return out.joined(separator: "\n")
    }

    /// The answer format again, last, where it is easiest to follow.
    static func answerReminder(_ question: JudgeQuestion) -> String {
        switch question {
        case .risk: #"Answer with {"score": S, "kind": "K"} only."#
        case .done, .planStillValid: #"Answer with {"score": S} only."#
        }
    }

    /// The prompt row of the element under a point: one in an open menu,
    /// popover, sheet or dialog first (it is on top), else the smallest.
    static func targetRow(_ table: ElementTable?, x: Int, y: Int) -> String? {
        guard let table else { return nil }
        let ordered = table.ordered
        let hits = ordered.indices.filter { ordered[$0].rect.contains(x: x, y: y) }
        guard
            let index = hits.min(by: { a, b in
                let ka = (ordered[a].layer == nil ? 1 : 0, ordered[a].rect.area, a)
                let kb = (ordered[b].layer == nil ? 1 : 0, ordered[b].rect.area, b)
                return ka < kb
            }),
            let row = table.lines(limit: index + 1).last
        else { return nil }
        return PlainText.cap(PlainText.flat(row), Limits.targetChars)
    }
}
