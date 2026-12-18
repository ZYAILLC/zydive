import Foundation
import Network
import Synchronization

/// A tiny HTTP/1.1 server on 127.0.0.1 standing in for GitHub's release
/// downloads: fixed answers by path (files, redirects, errors), one request
/// per connection, and a record of every request with its headers.
final class UpdateTestServer: Sendable {
    struct Request: Sendable {
        var path: String
        var headers: [String: String]
    }

    struct Reply: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data()

        static func file(_ data: Data) -> Reply { Reply(status: 200, body: data) }
        static func redirect(_ location: String) -> Reply { Reply(status: 302, headers: ["Location": location]) }
    }

    private struct State {
        var routes: [String: Reply] = [:]
        var requests: [Request] = []
    }

    private final class Store: Sendable {
        let state = Mutex(State())
    }

    private let queue = DispatchQueue(label: "update-test-server")
    private let listener: NWListener
    private let store = Store()
    let port: UInt16

    /// Starts listening on a free loopback port.
    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        let store = self.store
        let queue = self.queue
        let started = Mutex(false)
        port = try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, any Error>) in
            listener.stateUpdateHandler = { [listener] update in
                let first: Bool = started.withLock {
                    defer { $0 = true }
                    return !$0
                }
                switch update {
                case .ready where first: c.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error) where first: c.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { connection in
                Self.serve(connection, store: store, queue: queue)
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    func route(_ path: String, _ reply: Reply) { store.state.withLock { $0.routes[path] = reply } }

    var requests: [Request] { store.state.withLock { $0.requests } }

    private static func serve(_ connection: NWConnection, store: Store, queue: DispatchQueue) {
        connection.start(queue: queue)
        receive(connection, buffer: Data(), store: store)
    }

    private static func receive(_ connection: NWConnection, buffer: Data, store: Store) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if complete || error != nil { connection.cancel() } else { receive(connection, buffer: buffer, store: store) }
                return
            }
            var lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let path = lines.removeFirst().split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            var headers: [String: String] = [:]
            for line in lines {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let reply = store.state.withLock { s -> Reply in
                s.requests.append(Request(path: path, headers: headers))
                return s.routes[path] ?? Reply(status: 404)
            }
            var head = "HTTP/1.1 \(reply.status) Status\r\nContent-Length: \(reply.body.count)\r\nConnection: close\r\n"
            for (name, value) in reply.headers { head += "\(name): \(value)\r\n" }
            head += "\r\n"
            connection.send(content: Data(head.utf8) + reply.body, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}
