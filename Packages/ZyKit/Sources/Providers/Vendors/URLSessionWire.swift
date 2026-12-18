import Foundation
import Synchronization

/// The real network: an ephemeral `URLSession` with no URL cache, no
/// cookies and no stored credentials, following the system proxy. Redirects
/// are never followed (a redirect could take the request, key and all, to
/// an address the user never agreed to); the 3xx response is returned as is.
///
/// The body arrives in pieces as the server sends them. Ending the body
/// stream or cancelling the task that waits for the response cancels the
/// connection at once.
public final class URLSessionWire: NetworkWire, Sendable {
    private let session: URLSession
    private let relay: WireRelay

    public convenience init() {
        self.init(protocolClasses: [])
    }

    /// `protocolClasses`: URL protocols tried first (tests stub the network with them).
    init(protocolClasses: [AnyClass]) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        if !protocolClasses.isEmpty {
            configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])
        }
        relay = WireRelay()
        session = URLSession(configuration: configuration, delegate: relay, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    var configuration: URLSessionConfiguration { session.configuration }

    public func open(_ request: ClearedRequest) async throws -> WireResponse {
        let task = session.dataTask(with: request.urlRequest)
        let relay = relay
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (head: CheckedContinuation<WireResponse, any Error>) in
                let (body, feed) = AsyncThrowingStream<Data, any Error>.makeStream()
                feed.onTermination = { _ in task.cancel() }
                relay.register(task.taskIdentifier, head: head, body: body, feed: feed)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// Opens a WebSocket and returns once the handshake succeeded. A
    /// refused handshake throws `SocketFailure.handshake` with the status.
    public func openSocket(_ request: ClearedRequest) async throws -> any SocketConnection {
        let task = session.webSocketTask(with: request.urlRequest)
        task.maximumMessageSize = 16 << 20
        let relay = relay
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (opened: CheckedContinuation<Void, any Error>) in
                relay.registerSocket(task.taskIdentifier, opened: opened)
                task.resume()
            }
        } onCancel: {
            task.cancel(with: .goingAway, reason: nil)
        }
        return WebSocketConnection(task: task)
    }
}

/// An open `URLSessionWebSocketTask`.
final class WebSocketConnection: SocketConnection {
    private let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    func send(_ text: String) async throws {
        do {
            try await task.send(.string(text))
        } catch {
            throw failure(error)
        }
    }

    func receive() async throws -> String {
        let message: URLSessionWebSocketTask.Message
        do {
            message = try await task.receive()
        } catch {
            throw failure(error)
        }
        switch message {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    func close() {
        task.cancel(with: .goingAway, reason: nil)
    }

    /// A closed socket as `SocketFailure.closed`; cancellation stays as is.
    private func failure(_ error: any Error) -> any Error {
        if let url = error as? URLError, url.code == .cancelled { return CancellationError() }
        if task.closeCode != .invalid {
            let reason = task.closeReason.map { SecretScrubber.scrub(String(decoding: $0, as: UTF8.self), limit: 200) }
            return SocketFailure.closed(code: task.closeCode.rawValue, reason: reason?.isEmpty == false ? reason : nil)
        }
        return error
    }
}

/// The session delegate: hands each task's response, body pieces and end
/// to whoever opened it.
final class WireRelay: NSObject, URLSessionDataDelegate, URLSessionWebSocketDelegate, Sendable {
    private struct Pending {
        var head: CheckedContinuation<WireResponse, any Error>?
        /// Handed out with the response, then dropped here, so that a caller
        /// who drops it ends the connection.
        var body: AsyncThrowingStream<Data, any Error>?
        var feed: AsyncThrowingStream<Data, any Error>.Continuation
    }

    private let pending = Mutex<[Int: Pending]>([:])
    /// WebSockets waiting for their handshake.
    private let openingSockets = Mutex<[Int: CheckedContinuation<Void, any Error>]>([:])

    func registerSocket(_ id: Int, opened: CheckedContinuation<Void, any Error>) {
        openingSockets.withLock { $0[id] = opened }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        openingSockets.withLock { $0.removeValue(forKey: webSocketTask.taskIdentifier) }?.resume()
    }

    func register(
        _ id: Int, head: CheckedContinuation<WireResponse, any Error>, body: AsyncThrowingStream<Data, any Error>,
        feed: AsyncThrowingStream<Data, any Error>.Continuation
    ) {
        pending.withLock { $0[id] = Pending(head: head, body: body, feed: feed) }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (name, value) in http?.allHeaderFields ?? [:] {
            if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        let started = pending.withLock { all -> (CheckedContinuation<WireResponse, any Error>, AsyncThrowingStream<Data, any Error>)? in
            guard let entry = all[dataTask.taskIdentifier], let head = entry.head, let body = entry.body else { return nil }
            all[dataTask.taskIdentifier]?.head = nil
            all[dataTask.taskIdentifier]?.body = nil
            return (head, body)
        }
        if let (head, body) = started {
            head.resume(returning: WireResponse(status: http?.statusCode ?? 0, headers: headers, body: body))
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let feed = pending.withLock { $0[dataTask.taskIdentifier]?.feed }
        feed?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let opened = openingSockets.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) {
            if let http = task.response as? HTTPURLResponse, !(100..<200).contains(http.statusCode) {
                var headers: [String: String] = [:]
                for (name, value) in http.allHeaderFields {
                    if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
                }
                opened.resume(throwing: SocketFailure.handshake(status: http.statusCode, headers: headers))
            } else {
                opened.resume(throwing: error ?? URLError(.badServerResponse))
            }
            return
        }
        guard let entry = pending.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let head = entry.head {
            head.resume(throwing: error ?? URLError(.badServerResponse))
        }
        if let error { entry.feed.finish(throwing: error) } else { entry.feed.finish() }
    }

    /// Never follows a redirect: the 3xx response itself is returned.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
