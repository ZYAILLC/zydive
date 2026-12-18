import Foundation
import Network
import Synchronization

/// The page the browser shows after the sign-in server sends it back to the
/// app. The app passes the text in the user's interface language (the
/// strings live in the app's string tables, not here).
public struct CallbackPage: Sendable {
    public var successTitle: String
    public var successBody: String
    public var failureTitle: String
    public var failureBody: String
    /// BCP 47 language of the text, for the page's `lang` attribute.
    public var language: String

    public init(successTitle: String, successBody: String, failureTitle: String, failureBody: String, language: String) {
        self.successTitle = successTitle
        self.successBody = successBody
        self.failureTitle = failureTitle
        self.failureBody = failureBody
        self.language = language
    }

    func html(success: Bool) -> String {
        let title = Self.escape(success ? successTitle : failureTitle)
        let body = Self.escape(success ? successBody : failureBody)
        let lang = Self.escape(language)
        return "<!doctype html><html lang=\"\(lang)\"><meta charset=\"utf-8\"><title>\(title)</title>"
            + "<body style=\"font:16px -apple-system,system-ui,sans-serif;margin:4em\"><h2>\(title)</h2><p>\(body)</p></body></html>"
    }

    static func escape(_ text: String) -> String {
        var out = ""
        for c in text {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(c)
            }
        }
        return out
    }
}

/// Why the listener ended without a callback.
enum LoopbackFailure: Error, Hashable, Sendable {
    case timedOut
    case cancelled
    /// The listener could not start or stopped by itself.
    case failed
}

/// A one-shot OAuth callback listener on 127.0.0.1 (a random port, path
/// `/auth/callback`).
///
/// - Listen first (`start`), then open the browser, then `wait`.
/// - The first `GET /auth/callback` ends the wait with its query; the
///   listener then stops. Other paths and methods get 404 and it keeps
///   listening; an oversized request is dropped.
/// - `wait` ends with `LoopbackFailure.timedOut` after `timeout`, with
///   `.cancelled` when the waiting task is cancelled or `cancel()` is called,
///   and with `.failed` when the listener fails or is cancelled by the system.
final class LoopbackListener: Sendable {
    private enum Phase {
        case idle
        case starting(CheckedContinuation<UInt16, any Error>)
        case listening
        case finished(Result<[URLQueryItem], LoopbackFailure>)
    }

    private struct State {
        var phase = Phase.idle
        var waiter: CheckedContinuation<[URLQueryItem], any Error>?
        var timer: Task<Void, Never>?
    }

    private let queue = DispatchQueue(label: "chatgpt-loopback")
    private let listener: NWListener
    private let state = Mutex(State())
    private let expectedState: String
    private let page: CallbackPage
    static let maxRequest = 16 * 1024

    init(expectedState: String, page: CallbackPage) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.acceptLocalOnly = true
        listener = try NWListener(using: parameters)
        self.expectedState = expectedState
        self.page = page
    }

    /// Starts listening; returns the port.
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, any Error>) in
            let go: Bool = state.withLock { s in
                guard case .idle = s.phase else { return false }
                s.phase = .starting(c)
                return true
            }
            guard go else {
                c.resume(throwing: LoopbackFailure.cancelled)
                return
            }
            listener.stateUpdateHandler = { [weak self] update in self?.listenerChanged(update) }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
        }
    }

    /// Waits for the callback; returns its query items.
    func wait(timeout: Duration) async throws -> [URLQueryItem] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<[URLQueryItem], any Error>) in
                let done: Result<[URLQueryItem], LoopbackFailure>? = state.withLock { s in
                    if case .finished(let result) = s.phase { return result }
                    s.waiter = c
                    s.timer = Task { [weak self] in
                        try? await Task.sleep(for: timeout)
                        guard !Task.isCancelled else { return }
                        self?.finish(.failure(.timedOut))
                    }
                    return nil
                }
                if let done { c.resume(with: done.mapError { $0 as any Error }) }
            }
        } onCancel: {
            finish(.failure(.cancelled))
        }
    }

    /// Stops listening; a pending or later `wait` ends with `.cancelled`.
    func cancel() {
        finish(.failure(.cancelled))
    }

    var isFinished: Bool {
        state.withLock { if case .finished = $0.phase { true } else { false } }
    }

    private func listenerChanged(_ update: NWListener.State) {
        switch update {
        case .ready:
            let port = listener.port?.rawValue ?? 0
            let starting: CheckedContinuation<UInt16, any Error>? = state.withLock { s in
                guard case .starting(let c) = s.phase else { return nil }
                s.phase = .listening
                return c
            }
            starting?.resume(returning: port)
        case .failed, .cancelled:
            // A cancel we asked for has already finished; anything else is a failure.
            finish(.failure(.failed))
        default:
            break
        }
    }

    private func finish(_ result: Result<[URLQueryItem], LoopbackFailure>) {
        let (starting, waiter, timer, first): (CheckedContinuation<UInt16, any Error>?, CheckedContinuation<[URLQueryItem], any Error>?, Task<Void, Never>?, Bool) =
            state.withLock { s in
                if case .finished = s.phase { return (nil, nil, nil, false) }
                var starting: CheckedContinuation<UInt16, any Error>?
                if case .starting(let c) = s.phase { starting = c }
                s.phase = .finished(result)
                defer {
                    s.waiter = nil
                    s.timer = nil
                }
                return (starting, s.waiter, s.timer, true)
            }
        guard first else { return }
        timer?.cancel()
        listener.cancel()
        if let starting {
            starting.resume(throwing: { if case .failure(let f) = result { f } else { LoopbackFailure.failed } }())
        }
        waiter?.resume(with: result.mapError { $0 as any Error })
    }

    // MARK: connections

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(connection, head: buffer[..<end.lowerBound])
            } else if buffer.count > Self.maxRequest || complete || error != nil {
                connection.cancel()
            } else {
                self.receive(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, head: Data) {
        guard head.count <= Self.maxRequest else {
            connection.cancel()
            return
        }
        let text = String(decoding: head, as: UTF8.self)
        let requestLine = text.split(separator: "\r\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let parts = requestLine.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/"),
            let components = URLComponents(string: "http://127.0.0.1" + parts[1]),
            components.path == ChatGPTEndpoints.callbackPath, !isFinished
        else {
            send(connection, status: "404 Not Found", body: "", type: "text/plain; charset=utf-8")
            return
        }
        let items = components.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        let success = value("state") == expectedState && value("error") == nil && !(value("code") ?? "").isEmpty
        send(connection, status: "200 OK", body: page.html(success: success), type: "text/html; charset=utf-8")
        finish(.success(items))
    }

    private func send(_ connection: NWConnection, status: String, body: String, type: String) {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(bytes.count)\r\n"
            + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n"
            + "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
    }
}
