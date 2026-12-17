// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Catches a loop that keeps doing the same thing.
///
/// A round whose actions equal the previous round's, while the screen did
/// not change, is a repeat. The first repeat earns a warning; a third copy
/// is skipped line by line; a round where every action was skipped is stuck
/// and the task stops. A screen that changes is progress, not a repeat (the
/// same click on a wizard's Next, the same scroll down a page).
struct RepeatGuard: Sendable {
    private(set) var previous: [String] = []
    private(set) var streak = 0
    private(set) var current: [String] = []
    private(set) var skipped: [String] = []

    enum RoundEnd: Equatable, Sendable {
        case fine
        /// The same actions again: tell the model once.
        case warn([String])
        /// Every action of the round was a skipped repeat.
        case stuck([String])
    }

    mutating func beginRound() {
        current = []
        skipped = []
    }

    /// Records an action line; true when it must be skipped as a third copy.
    mutating func skips(_ line: String) -> Bool {
        let i = current.count
        current.append(line)
        let skip = streak >= 1 && Array(previous.prefix(i + 1)) == current
        if skip { skipped.append(line) }
        return skip
    }

    /// After a round. `screenChanged`: the screen changed during the round.
    mutating func endRound(screenChanged: Bool) -> RoundEnd {
        guard !current.isEmpty else { return .fine }
        if current == previous, !screenChanged {
            streak += 1
        } else {
            streak = 0
        }
        previous = current
        if skipped.count == current.count { return .stuck(skipped) }
        return streak == 1 ? .warn(current) : .fine
    }

    mutating func reset() {
        previous = []
        streak = 0
        beginRound()
    }
}
