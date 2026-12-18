// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Keeps every tool call of one live session so that no call runs twice,
/// across reconnects too.
///
/// - A call id the service delivers again (after a reconnect, or twice in
///   one connection) never runs again; once answered, it gets the same
///   answer again.
/// - Resuming a session goes back to the last point the service could
///   save, which is never while a call is open. A call that ran before the
///   drop but is not in the saved state can come back with a new id and the
///   same name and arguments. On a resumed connection, the first such call
///   per earlier call is answered with the earlier call's result instead of
///   running again.
/// - A call that finishes after its connection was replaced, and that the
///   new connection never delivered, cannot be answered by id; the model is
///   told the result in a short text instead.
/// - A cancelled call's answer is never sent.
///
/// Connections are numbered from 1 (`epoch`).
struct GeminiCallLedger: Sendable {
    /// What the backend should do with a call the service sent.
    enum Incoming: Hashable, Sendable {
        /// New: hand it to the session to run.
        case run(LiveToolCall)
        /// Already answered: send this again, without running anything.
        case answerAgain(Delivery)
        /// Already running, cancelled or a replay waiting for its original.
        case ignore
    }

    /// Something to send for a finished call.
    enum Delivery: Hashable, Sendable {
        /// A `toolResponse`. `id` nil for a call the service sent without one.
        case response(key: String, id: String?, name: String, result: JSONValue)
        /// A text telling the model the result of a call it no longer knows.
        case note(key: String, text: String)

        var key: String {
            switch self {
            case .response(let key, _, _, _), .note(let key, _): key
            }
        }
    }

    private struct Record: Sendable {
        let call: LiveToolCall
        let hasID: Bool
        let epoch: Int
        /// Connections in which the service delivered this id.
        var knownIn: Set<Int>
        var answer: JSONValue?
        var cancelled = false
        /// Answered but not yet sent (no connection at the time, or the send failed).
        var pending = false
        /// The service has the answer.
        var delivered = false
        /// `handles` when the answer was delivered; the call is settled once
        /// a later resumption handle exists (the saved state includes it).
        var deliveredAtHandle: Int?
        /// A replay on a resumed connection already matched this call.
        var replayMatched = false
        /// Replays (new ids) waiting for this call's answer.
        var replays: [Replay] = []
    }

    private struct Replay: Hashable, Sendable {
        let id: String
        let hasID: Bool
        let epoch: Int
    }

    private var records: [String: Record] = [:]
    /// Keys in arrival order, for trimming and flushing.
    private var order: [String] = []
    /// A replay's id → the key of the call it repeats.
    private var replayOf: [String: String] = [:]
    private var localIDs = 0
    /// Every id ever handed out, kept after its record is trimmed.
    private var seen: Set<String> = []
    /// Resumption handles received so far.
    private(set) var handles = 0
    /// Calls the service delivered more than once (or replayed after resuming).
    private(set) var repeated = 0
    /// Most calls kept; older settled calls are forgotten first.
    let capacity: Int

    init(capacity: Int = 256) {
        self.capacity = capacity
    }

    /// A resumption handle arrived: answers delivered before it are part of
    /// the saved state.
    mutating func noteHandle() {
        handles += 1
    }

    /// A call from connection `epoch`; `resumed` is true when that
    /// connection resumed an earlier session.
    mutating func receive(_ call: LiveToolCall, hasID: Bool, epoch: Int, resumed: Bool) -> Incoming {
        if hasID, let key = records[call.id] != nil ? call.id : replayOf[call.id] {
            repeated += 1
            records[key]?.knownIn.insert(epoch)
            guard let record = records[key], !record.cancelled, let answer = record.answer else { return .ignore }
            // Sent now, so not again after the reconnect.
            records[key]?.pending = false
            return .answerAgain(.response(key: key, id: call.id, name: call.name, result: answer))
        }
        if hasID, seen.contains(call.id) {
            // Seen so long ago that its record was trimmed: still never run again.
            repeated += 1
            return .ignore
        }
        if resumed, hasID, let key = replayTarget(of: call, epoch: epoch) {
            repeated += 1
            records[key]?.replayMatched = true
            replayOf[call.id] = key
            if let answer = records[key]?.answer {
                return .answerAgain(.response(key: key, id: call.id, name: call.name, result: answer))
            }
            records[key]?.replays.append(Replay(id: call.id, hasID: true, epoch: epoch))
            return .ignore
        }
        var call = call
        if !hasID {
            localIDs += 1
            call.id = "local-\(localIDs)"
        }
        records[call.id] = Record(call: call, hasID: hasID, epoch: epoch, knownIn: [epoch])
        seen.insert(call.id)
        order.append(call.id)
        trim()
        return .run(call)
    }

    /// The earlier call `call` repeats, if any: same name and arguments,
    /// from an earlier connection, not cancelled, not yet in a saved state,
    /// and not matched before.
    private func replayTarget(of call: LiveToolCall, epoch: Int) -> String? {
        let wanted = GeminiLiveSetup.encode(call.arguments)
        return order.first { key in
            guard let r = records[key], r.epoch < epoch, !r.cancelled, !r.replayMatched, !isSettled(r),
                r.call.name == call.name
            else { return false }
            return GeminiLiveSetup.encode(r.call.arguments) == wanted
        }
    }

    private func isSettled(_ r: Record) -> Bool {
        guard r.delivered, let at = r.deliveredAtHandle else { return false }
        return handles > at
    }

    /// Marks calls cancelled; their answers are never sent. Returns the ids
    /// this ledger knows.
    @discardableResult
    mutating func cancel(_ ids: [String]) -> [String] {
        var known: [String] = []
        for id in ids {
            guard let key = records[id] != nil ? id : replayOf[id] else { continue }
            records[key]?.cancelled = true
            known.append(id)
        }
        return known
    }

    /// True when `id` is a call this ledger handed out and has not cancelled.
    func isOpen(_ id: String) -> Bool {
        guard let r = records[id] else { return false }
        return !r.cancelled && r.answer == nil
    }

    /// The session's answer to call `id` (as handed out by `receive`). With
    /// `connected` false the answer waits for `afterReconnect`.
    mutating func answer(_ id: String, result: JSONValue, epoch: Int, connected: Bool) -> [Delivery] {
        guard var record = records[id], record.answer == nil else { return [] }
        record.answer = result
        records[id] = record
        guard !record.cancelled else { return [] }
        guard connected else {
            records[id]?.pending = true
            return []
        }
        return deliveries(for: id, epoch: epoch)
    }

    /// Everything waiting to be sent, once connection `epoch` is up.
    mutating func afterReconnect(epoch: Int) -> [Delivery] {
        order.filter { records[$0]?.pending == true }.flatMap { deliveries(for: $0, epoch: epoch) }
    }

    private mutating func deliveries(for key: String, epoch: Int) -> [Delivery] {
        guard var record = records[key], let answer = record.answer, !record.cancelled else { return [] }
        record.pending = false
        var out: [Delivery] = []
        let liveReplays = record.replays.filter { $0.epoch == epoch }
        if record.knownIn.contains(epoch) {
            out.append(.response(key: key, id: record.hasID ? record.call.id : nil, name: record.call.name, result: answer))
        } else if liveReplays.isEmpty {
            out.append(.note(key: key, text: GeminiLiveSetup.lateResult(name: record.call.name, arguments: record.call.arguments, result: answer)))
        }
        for replay in liveReplays {
            out.append(.response(key: key, id: replay.id, name: record.call.name, result: answer))
        }
        record.replays.removeAll { $0.epoch == epoch }
        records[key] = record
        return out
    }

    /// The service got the delivery.
    mutating func sent(_ delivery: Delivery) {
        guard records[delivery.key] != nil else { return }
        records[delivery.key]?.delivered = true
        records[delivery.key]?.deliveredAtHandle = handles
    }

    /// The delivery could not be sent: try again after the next reconnect.
    mutating func unsent(_ delivery: Delivery) {
        records[delivery.key]?.pending = true
    }

    /// Forgets the oldest finished calls beyond `capacity`.
    private mutating func trim() {
        while order.count > capacity, let index = order.firstIndex(where: { records[$0]?.answer != nil || records[$0]?.cancelled == true }) {
            let key = order.remove(at: index)
            records[key] = nil
            replayOf = replayOf.filter { $0.value != key }
            // `seen` keeps the id, so it still never runs again.
        }
    }
}
