import Foundation
import Network

/// One-shot OAuth callback listener on 127.0.0.1, random port, path
/// `/auth/callback` (Network framework). It accepts exactly one callback on
/// that path and then stops; other paths get 404.
public final class LoopbackCallbackServer: @unchecked Sendable {
    public static let path = "/auth/callback"

    private let queue = DispatchQueue(label: "zydive.spike.loopback")
    private let listener: NWListener
    private let lock = NSLock()
    private var readyContinuation: CheckedContinuation<UInt16, Error>?
    private var callbackContinuation: CheckedContinuation<URLComponents, Error>?
    private var result: Result<URLComponents, Error>?
    private var done = false
    private let expectedState: String

    public init(expectedState: String) throws {
        self.expectedState = expectedState
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: params)
    }

    /// Starts listening and returns the chosen port.
    public func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, Error>) in
            lock.withLock { readyContinuation = c }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    let port = self.listener.port?.rawValue ?? 0
                    self.takeReady()?.resume(returning: port)
                case .failed(let e):
                    self.takeReady()?.resume(throwing: SpikeError("listener_failed", "\(e)"))
                    self.finish(.failure(SpikeError("listener_failed", "\(e)")))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            listener.start(queue: queue)
        }
    }

    /// Waits for the single callback, or fails after `timeout` seconds.
    public func waitForCallback(timeout: TimeInterval) async throws -> URLComponents {
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.finish(.failure(SpikeError("login_timeout", "no callback within \(Int(timeout)) s")))
        }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<URLComponents, Error>) in
            let pending: Result<URLComponents, Error>? = lock.withLock {
                if let r = result { return r }
                callbackContinuation = c
                return nil
            }
            if let pending { c.resume(with: pending) }
        }
    }

    public func stop() { finish(.failure(SpikeError("cancelled"))) }

    private func takeReady() -> CheckedContinuation<UInt16, Error>? {
        lock.withLock {
            defer { readyContinuation = nil }
            return readyContinuation
        }
    }

    private func finish(_ r: Result<URLComponents, Error>) {
        let c: CheckedContinuation<URLComponents, Error>? = lock.withLock {
            guard !done else { return nil }
            done = true
            result = r
            defer { callbackContinuation = nil }
            return callbackContinuation
        }
        listener.cancel()
        c?.resume(with: r)
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if buf.range(of: Data("\r\n\r\n".utf8)) != nil || buf.count > 64_000 {
                self.respond(conn, request: buf)
            } else if isComplete || error != nil {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    private func respond(_ conn: NWConnection, request: Data) {
        let head = String(decoding: request.prefix(8192), as: UTF8.self)
        let requestLine = head.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = requestLine.split(separator: " ")
        let target = parts.count >= 2 ? String(parts[1]) : ""
        let comps = URLComponents(string: "http://127.0.0.1" + target)
        let alreadyDone = lock.withLock { done }

        guard parts.first == "GET", let comps, comps.path == Self.path, !alreadyDone else {
            send(conn, status: "404 Not Found", body: "Not found")
            return
        }
        let q = comps.queryItems ?? []
        let ok = q.first(where: { $0.name == "state" })?.value == expectedState
            && !q.contains(where: { $0.name == "error" })
            && q.contains(where: { $0.name == "code" })
        let title = ok ? L10n.t("callback.ok.title") : L10n.t("callback.fail.title")
        let body = ok ? L10n.t("callback.ok.body") : L10n.t("callback.fail.body")
        let html = "<!doctype html><meta charset=utf-8><title>\(title)</title><body style=\"font:16px -apple-system;margin:4em\"><h2>\(title)</h2><p>\(body)</p>"
        send(conn, status: "200 OK", body: html, contentType: "text/html; charset=utf-8")
        finish(.success(comps))
    }

    private func send(_ conn: NWConnection, status: String, body: String, contentType: String = "text/plain; charset=utf-8") {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(bodyData.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(header.utf8) + bodyData, completion: .contentProcessed { _ in conn.cancel() })
    }
}
