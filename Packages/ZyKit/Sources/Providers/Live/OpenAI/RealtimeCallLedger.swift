// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Which tool calls of a realtime session were handed out and answered,
/// by call id, across reconnects. A call id is handed out once: the same
/// call arriving again (a server that sends it twice, a session that
/// resends it after a reconnect) is never run a second time; if it was
/// answered, the answer is sent again instead.
struct RealtimeCallLedger {
    enum Arrival: Hashable {
        /// Never seen: hand it out to be run.
        case new
        /// Handed out and still running: its answer will follow.
        case running
        /// Answered already: send this answer again.
        case answered(JSONValue)
    }

    enum Answer: Hashable {
        /// The first answer to a call that was handed out: send it.
        case send
        /// The call was answered before: send nothing.
        case duplicate
        /// No such call was handed out: send nothing.
        case unknown
    }

    /// Answers kept for repeated calls. Older ones are forgotten.
    static let keptAnswers = 256

    private(set) var running: [String: ToolCall] = [:]
    private var answers: [String: JSONValue] = [:]
    private var answerOrder: [String] = []

    mutating func arrive(_ call: ToolCall) -> Arrival {
        if let answer = answers[call.id] { return .answered(answer) }
        if running[call.id] != nil { return .running }
        running[call.id] = call
        return .new
    }

    mutating func answer(_ callID: String, _ result: JSONValue) -> Answer {
        if answers[callID] != nil { return .duplicate }
        guard running.removeValue(forKey: callID) != nil else { return .unknown }
        answers[callID] = result
        answerOrder.append(callID)
        if answerOrder.count > Self.keptAnswers {
            answers.removeValue(forKey: answerOrder.removeFirst())
        }
        return .send
    }

    func isRunning(_ callID: String) -> Bool { running[callID] != nil }
}

/// The recent conversation, kept to put back into a new session after the
/// connection dropped: a realtime session cannot be resumed, so a reconnect
/// starts an empty one. What the user said, what the model said, and the
/// tool calls with their outputs go back as the same kinds of items they
/// were (never as instructions), so the model knows what already ran and
/// does not do it again.
struct RealtimeHistory {
    enum Entry: Hashable {
        case user(String)
        case assistant(String)
        case call(ToolCall)
        case output(callID: String, JSONValue)

        var size: Int {
            switch self {
            case .user(let t), .assistant(let t): t.count
            case .call(let c): 32 + RealtimeClientEvent.encode(c.arguments).count
            case .output(_, let r): 32 + RealtimeClientEvent.encode(r).count
            }
        }
    }

    /// Most characters put back.
    var budget = 6000
    /// Most entries put back.
    var maxEntries = 40
    private(set) var entries: [Entry] = []

    mutating func add(_ entry: Entry) {
        if case .user(let t) = entry, t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        if case .assistant(let t) = entry, t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        entries.append(entry)
        // Keep some slack; `replay` does the exact cut.
        if entries.count > maxEntries * 4 { entries.removeFirst(entries.count - maxEntries * 2) }
    }

    /// The entries to put back: the newest that fit the budget, plus every
    /// call still running (its output will come later and must find its
    /// call). An output whose call is not put back is left out too.
    func replay(running: Set<String>) -> [Entry] {
        var kept: [Entry] = []
        var used = 0
        for entry in entries.reversed() {
            if kept.count >= maxEntries || used + entry.size > budget { break }
            kept.append(entry)
            used += entry.size
        }
        kept.reverse()
        var calls = Set(kept.compactMap { if case .call(let c) = $0 { c.id } else { nil } })
        var missing: [Entry] = []
        for entry in entries {
            if case .call(let c) = entry, running.contains(c.id), !calls.contains(c.id) {
                missing.append(entry)
                calls.insert(c.id)
            }
        }
        return (missing + kept).filter { entry in
            if case .output(let id, _) = entry { return calls.contains(id) }
            return true
        }
    }
}
