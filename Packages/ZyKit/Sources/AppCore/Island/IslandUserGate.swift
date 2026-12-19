import Foundation

/// The engine's `UserGate`: a confirmation or question waits here until the
/// user answers it on the island. The engine shows the request through its
/// event stream; the island answers through `resolve`.
///
/// Only the island resolves requests, and only from the user's own clicks
/// or the ⌘Return hot key; nothing the engine or an outside tool sends can
/// answer one. A request whose task is cancelled (stopped, timed out)
/// counts as not answered.
public final class IslandUserGate: UserGate, @unchecked Sendable {
    // @unchecked: all state is behind `lock`.
    private enum Waiter {
        case confirm(CheckedContinuation<ConfirmAnswer, Never>)
        case question(CheckedContinuation<String?, Never>)
    }

    private struct State {
        var waiting: [UUID: Waiter] = [:]
        /// Requests cancelled before they started waiting.
        var cancelled: Set<UUID> = []
    }

    private let lock = NSLock()
    private var stateStorage = State()

    /// Hears every confirmation as it starts waiting (for diagnosis).
    private let onConfirm: (@Sendable (ConfirmRequest) -> Void)?

    public init(onConfirm: (@Sendable (ConfirmRequest) -> Void)? = nil) {
        self.onConfirm = onConfirm
    }

    private func withState<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&stateStorage)
    }

    public func confirm(_ request: ConfirmRequest) async -> ConfirmAnswer {
        let id = request.id
        onConfirm?(request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<ConfirmAnswer, Never>) in
                let early = withState { s -> Bool in
                    if s.cancelled.remove(id) != nil { return true }
                    s.waiting[id] = .confirm(c)
                    return false
                }
                if early { c.resume(returning: .timeout) }
            }
        } onCancel: {
            self.finish(id, confirm: .timeout, answer: nil, markCancelled: true)
        }
    }

    public func choose(_ request: QuestionRequest) async -> String? {
        let id = request.id
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
                let early = withState { s -> Bool in
                    if s.cancelled.remove(id) != nil { return true }
                    s.waiting[id] = .question(c)
                    return false
                }
                if early { c.resume(returning: nil) }
            }
        } onCancel: {
            self.finish(id, confirm: .timeout, answer: nil, markCancelled: true)
        }
    }

    /// The user answered a confirmation.
    public func resolve(_ id: UUID, _ answer: ConfirmAnswer) {
        finish(id, confirm: answer, answer: nil, markCancelled: false)
    }

    /// The user answered (or dismissed, nil) a question.
    public func resolve(_ id: UUID, answer: String?) {
        finish(id, confirm: .refuse, answer: answer, markCancelled: false)
    }

    /// The task ended or paused: nothing waiting is answered yes.
    public func cancelAll() {
        let all = withState { s -> [Waiter] in
            defer { s.waiting.removeAll() }
            return Array(s.waiting.values)
        }
        for w in all {
            switch w {
            case .confirm(let c): c.resume(returning: .timeout)
            case .question(let c): c.resume(returning: nil)
            }
        }
    }

    private func finish(_ id: UUID, confirm: ConfirmAnswer, answer: String?, markCancelled: Bool) {
        let waiter = withState { s -> Waiter? in
            if let w = s.waiting.removeValue(forKey: id) { return w }
            if markCancelled { s.cancelled.insert(id) }
            if s.cancelled.count > 64 { s.cancelled.removeAll() }
            return nil
        }
        switch waiter {
        case .confirm(let c)?: c.resume(returning: confirm)
        case .question(let c)?: c.resume(returning: answer)
        case nil: break
        }
    }
}

extension IslandUserGate {
    /// Requests waiting for an answer now.
    public var waitingCount: Int { withState { $0.waiting.count } }
}
