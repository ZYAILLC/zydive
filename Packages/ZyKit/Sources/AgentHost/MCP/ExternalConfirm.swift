import AppCore
import Foundation

/// The confirmation every screen-changing line of another AI tool raises
/// when the safety gate itself would let it run.
///
/// Lines from other AI tools always ask: the rules may find a click
/// harmless, but the user never asked for it, so the user allows each one
/// in the island (only for that line; there is no "always allow"). Lines
/// the gate already asks about raise the gate's own confirmation instead,
/// so a line is never asked twice.
///
/// The title uses the general "Go ahead" confirmation of the island, filled
/// with the target element's name as accessibility reports it and the app's
/// name, never with the tool's words. The preview names the tool (by the
/// name the user gave its token) and the line, except the text typed into a
/// password field.
enum ExternalConfirm {
    static let variant = "other"
    static let maxName = 60
    static let maxPreview = 200

    static func request(
        line: ParsedLine, verdict: GateVerdict, client: MCPClient, appName: String?, now: Double, timeout: Double
    ) -> ConfirmRequest {
        let element = clean(verdict.targetName, maxName)
        let app = clean(appName ?? "", maxName)
        let title: LocalizedText
        if !element.isEmpty, !app.isEmpty {
            title = LocalizedText(key("title"), [element, app])
        } else if !app.isEmpty {
            title = LocalizedText(key("titleInApp"), [app])
        } else {
            title = LocalizedText(key("titleBare"))
        }
        let preview = cap("\(clean(client.label, maxName)): \(shown(line, secure: verdict.secure))", maxPreview)
        return ConfirmRequest(
            kind: verdict.kind ?? .other, reason: .judgeUnavailable, title: title,
            consequence: LocalizedText(key("consequence")), allowLabel: LocalizedText(key("allow")),
            refuseLabel: LocalizedText(key("refuse")), target: element, appName: app.isEmpty ? nil : app,
            preview: preview, aiNote: nil, deadline: now + timeout, timeout: timeout)
    }

    static func key(_ part: String) -> String { "island.confirm.\(variant).\(part)" }

    /// The line for the preview. Text that goes into a password field (or
    /// while secure input is on) is left out.
    static func shown(_ line: ParsedLine, secure: Bool) -> String {
        guard secure else { return line.asWritten }
        switch line.command {
        case .type: return "type"
        case .typeElement(let e, _): return "type #\(e.number)"
        case .press(let keys) where ComputerBridge.typesCharacters(keys): return "press"
        case .hold(let key) where ComputerBridge.typesCharacters([key]): return "hold"
        case .release(let key) where ComputerBridge.typesCharacters([key]): return "release"
        default: return line.asWritten
        }
    }

    /// One line, no control or format characters.
    static func clean(_ text: String, _ n: Int) -> String {
        cap(AccessTokens.cleanLabel(text), n)
    }

    static func cap(_ text: String, _ n: Int) -> String {
        text.count <= n ? text : String(text.prefix(n - 1)) + "…"
    }
}

/// Races a call against a timeout on the session clock, without waiting for
/// the loser: a confirmation nobody answers cannot hold the caller.
enum Deadline {
    enum Outcome<T: Sendable>: Sendable {
        case value(T)
        case timedOut
        case cancelled
    }

    private final class Once<T: Sendable>: @unchecked Sendable {
        // @unchecked: all mutable state is behind `lock`.
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Outcome<T>, Never>?
        private var tasks: [Task<Void, Never>] = []
        private var result: Outcome<T>?

        func set(_ c: CheckedContinuation<Outcome<T>, Never>) {
            let early: Outcome<T>? = lock.withLock {
                if let result { return result }
                continuation = c
                return nil
            }
            if let early { c.resume(returning: early) }
        }

        func add(_ task: Task<Void, Never>) {
            let done = lock.withLock { () -> Bool in
                if result != nil { return true }
                tasks.append(task)
                return false
            }
            if done { task.cancel() }
        }

        func resume(_ outcome: Outcome<T>) {
            let (c, pending) = lock.withLock { () -> (CheckedContinuation<Outcome<T>, Never>?, [Task<Void, Never>]) in
                guard result == nil else { return (nil, []) }
                result = outcome
                defer {
                    continuation = nil
                    tasks = []
                }
                return (continuation, tasks)
            }
            for t in pending { t.cancel() }
            c?.resume(returning: outcome)
        }
    }

    static func run<T: Sendable>(
        timeout: Double?, clock: any SessionClock, _ call: @escaping @Sendable () async -> T
    ) async -> Outcome<T> {
        let once = Once<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome<T>, Never>) in
                once.set(continuation)
                once.add(Task { once.resume(.value(await call())) })
                if let timeout {
                    once.add(
                        Task {
                            do {
                                try await clock.sleep(seconds: timeout)
                                once.resume(.timedOut)
                            } catch {
                                // Cancelled: the call won.
                            }
                        })
                }
            }
        } onCancel: {
            once.resume(.cancelled)
        }
    }
}
