// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Fixed English the loop tells the model. Never shown in the UI (the UI
/// reads failure codes and looks up its own text).
enum LoopText {
    static func failed(_ line: String, _ code: FailureCode, _ detail: String?) -> String {
        let why = detail.map { "\(code.rawValue): \($0)" } ?? code.rawValue
        return "\(line) failed (\(why)). The lines after it did not run. Look at the new screenshot and plan from there."
    }

    static func refusedByRule(_ line: String, _ detail: String?) -> String {
        "\(line) was refused by a safety rule (\(detail ?? "denied")) and did not run. Do not try the same thing "
            + "another way; find a different approach or tell the user why it cannot be done."
    }

    static func notInGuide(_ line: String) -> String {
        "\(line) is not allowed in guide mode: answer, point and draw only."
    }

    static let userDeclined =
        "The user declined the last action. It did not run, and the task stops; do not do the same thing another way."

    static let confirmUnanswered =
        "The last action waited for the user's confirmation and got no answer, so it did not run. The task was "
        + "paused and the user has now continued: look at the screen again."

    static let userTookOver =
        "The user just used the mouse or keyboard. Look at the new screenshot before acting; earlier positions may be stale."

    static let resumedAfterSecureInput =
        "A password field had keyboard focus (secure input), so the task paused and the rest of your last reply did "
        + "not run. The user has now continued: look at the new screenshot before acting."

    /// What the model is told when a paused task continues.
    static func afterPause(_ reason: PauseReason) -> String {
        switch reason {
        case .userTookOver: userTookOver
        case .captureHeld: resumedAfterHold
        case .confirmUnanswered: confirmUnanswered
        case .secureInput: resumedAfterSecureInput
        }
    }

    static let resumedAfterHold =
        "Screen capture was paused for a while. Look at the new screenshot before acting."

    static let followUp =
        "The user added to the task while you were working. The rest of your last reply did not run; plan again."

    static func tooManyActions(_ max: Int) -> String {
        "Only \(max) screen-changing commands run per reply; the rest were dropped. Look at the new screenshot and continue."
    }

    static let bigChange =
        "The screen changed a lot after your last action, so the clicks and keys after it did not run. Look at the "
        + "new screenshot and continue."

    static let unexpectedChange =
        "The screen changed while you were writing, and not because of your commands. The rest of your reply did not "
        + "run; look at the new screenshot and plan again."

    static func noVisibleChange(_ line: String) -> String {
        "No visible screen change after \(line). Check the target position or try a different control."
    }

    static func repeated(_ lines: [String]) -> String {
        "You wrote exactly the same actions as last turn: " + lines.joined(separator: "; ")
            + ". They did not finish the task. Do something different, or say what is blocking you. The same "
            + "actions again will be skipped."
    }

    static func skippedRepeat(_ line: String) -> String {
        "\(line) was skipped: it repeats the same actions a third time without any change on screen."
    }

    static let doneNoChange =
        "You wrote done, but your last action changed nothing on screen, so it did not take effect. If the task was "
        + "already complete before it, reply with done alone; otherwise try another way."

    static func doneNotInFront(_ app: String) -> String {
        "You wrote done, but \"\(app)\" is not in front. Check the screen and continue, or say what went wrong."
    }

    static func doneNotSeen(_ score: Double) -> String {
        "The check thinks the task is not done yet (p=\(String(format: "%.2f", score))). Look at the screen and continue."
    }

    static let modelDropped =
        "The connection to you dropped after some lines had run. Look at the new screenshot and plan from there."

    static let replyDiverged =
        "Your reply started over with different lines after some had already run. Look at the new screenshot and "
        + "plan from there."

    static let replyGap = "Part of your reply was lost in transit; the lines after it did not run."

    static let noCommands = "Your last reply had no valid command lines. Reply with commands only."

    static func rejected(_ raw: String, _ reason: String) -> String { "rejected \(raw): \(reason)" }

    static let inspectUnavailable =
        "inspect is not available here: read the element list and the screenshot instead."

    static func userAnswered(_ answer: String) -> String { "The user answered: \(answer)" }
}

/// What the user's own words mean while a task runs.
public enum UserWords {
    /// "Stop", "stop it", "cancel".
    public static func isStop(_ text: String) -> Bool {
        stopWords.contains(normalize(text))
    }

    /// "Continue", "go on".
    static func isContinue(_ text: String) -> Bool {
        continueWords.contains(normalize(text))
    }

    static let stopWords: Set<String> = ["停", "停止", "停下", "取消", "别做了", "stop", "stop it", "cancel"]
    static let continueWords: Set<String> = ["继续", "接着做", "continue", "go on", "resume"]

    /// Lowercased, outer spaces and punctuation removed.
    static func normalize(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols))
    }
}
