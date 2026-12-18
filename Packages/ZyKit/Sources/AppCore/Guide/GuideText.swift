import Foundation

/// Fixed English guide mode tells the model between steps. Never shown in
/// the UI.
enum GuideText {
    /// The screen changed while the loop waited for the user.
    static func screenChanged(_ change: GuideChange, step: (number: Int, text: String)?) -> String {
        let what: String =
            switch change {
            case .frontApp: "another app came to the front"
            case .windows: "a window opened or closed"
            case .elements: "the app's controls or values changed"
            case .pixels: "the screen changed"
            }
        guard let step else {
            return "While you waited, \(what): the user did something. Look at the new screenshot and show the "
                + "next step, or write done if the user's question is answered."
        }
        return "While you waited, \(what): the user did something. Look at the new screenshot. If step "
            + "\(step.number) (\(PlainText.line(step.text, limit: 80))) is done, write task done \(step.number) and "
            + "show the next step; if not, show step \(step.number) again on this screen."
    }

    /// The user pressed Next.
    static func nextPressed(step: (number: Int, text: String)?) -> String {
        guard let step else {
            return "The user pressed Next. Look at the new screenshot and show the next step, or write done if "
                + "there is nothing more to show."
        }
        return "The user pressed Next: step \(step.number) (\(PlainText.line(step.text, limit: 80))) counts as "
            + "done. Show the next step, or write done if it was the last."
    }

    /// A round showed the user nothing (every line was refused, or it only
    /// asked to look closer).
    static let nothingShown =
        "Nothing you wrote reached the user. Show the current step with point, box or step, and a short label."
}
