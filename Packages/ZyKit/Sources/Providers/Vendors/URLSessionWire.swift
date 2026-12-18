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
}

/// The session delegate: hands each task's response, body pieces and end
/// to whoever opened it.
final class WireRelay: NSObject, URLSessionDataDelegate, Sendable {
    private struct Pending {
        var head: CheckedContinuation<WireResponse, any Error>?
        /// Handed out with the response, then dropped here, so that a caller
        /// who drops it ends the connection.
        var body: AsyncThrowingStream<Data, any Error>?
        var feed: AsyncThrowingStream<Data, any Error>.Continuation
    }

    private let pending = Mutex<[Int: Pending]>([:])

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

extension URLSessionWire: SocketWire {
    /// Opens a WebSocket for a cleared request: the same session (no
    /// cookies, no cache, no redirects), the address's `https`/`http`
    /// turned into `wss`/`ws`, and the headers the transport set.
    public func openSocket(_ request: ClearedRequest) async throws -> any WireSocket {
        var upgrade = request.urlRequest
        guard let url = upgrade.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        switch parts.scheme?.lowercased() {
        case "https": parts.scheme = "wss"
        case "http": parts.scheme = "ws"
        default: throw URLError(.unsupportedURL)
        }
        upgrade.url = parts.url
        upgrade.httpMethod = "GET"
        upgrade.httpBody = nil
        let task = session.webSocketTask(with: upgrade)
        task.maximumMessageSize = 16 * 1024 * 1024
        task.resume()
        return URLSessionSocket(task: task)
    }
}

/// A `URLSessionWebSocketTask` as a `WireSocket`. Its errors become
/// `WireSocketClosed` with the close code (or the HTTP status of a refused
/// upgrade) when the task has one; other failures stay URL errors.
final class URLSessionSocket: WireSocket {
    private let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    func send(_ message: WireSocketMessage) async throws {
        do {
            switch message {
            case .text(let text): try await task.send(.string(text))
            case .data(let data): try await task.send(.data(data))
            }
        } catch {
            throw ended(error)
        }
    }

    func receive() async throws -> WireSocketMessage {
        let message: URLSessionWebSocketTask.Message
        do {
            message = try await task.receive()
        } catch {
            throw ended(error)
        }
        switch message {
        case .string(let text): return .text(text)
        case .data(let data): return .data(data)
        @unknown default: throw WireSocketClosed(code: 1003, reason: "unknown message kind")
        }
    }

    func close(code: Int) async {
        task.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure, reason: nil)
    }

    private func ended(_ error: any Error) -> any Error {
        if task.closeCode != .invalid {
            let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) }
            return WireSocketClosed(code: task.closeCode.rawValue, reason: reason)
        }
        if let status = (task.response as? HTTPURLResponse)?.statusCode, status != 101 {
            return WireSocketClosed(code: 1006, status: status)
        }
        return error
    }
}
