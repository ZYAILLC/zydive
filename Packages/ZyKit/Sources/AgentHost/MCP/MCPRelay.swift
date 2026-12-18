import AppCore
import Foundation

/// The `zydive-mcp` helper's work: relay newline-delimited messages
/// between the AI tool (standard input and output) and the running app's
/// socket. It holds no logic and keeps no state: the app checks everything.
///
/// The first line it sends is the `zydive/hello` notification with the
/// token from `ZYDIVE_TOKEN` (or none). When the app is not running, does
/// not allow other AI tools, or closes the connection, every request is
/// answered with an error that says so; the helper never starts the app.
public struct MCPRelay: Sendable {
    public enum Language: Sendable {
        case english, simplifiedChinese
    }

    public let socketPath: String
    public let token: String?
    public let language: Language

    public init(socketPath: String, token: String?, language: Language = .english) {
        self.socketPath = socketPath
        self.token = token.flatMap { $0.isEmpty ? nil : $0 }
        self.language = language
    }

    /// Error code of the replies while the app cannot be reached.
    public static let unavailableCode: Int64 = -32002

    /// What the AI tool is told when the app cannot be reached.
    public var unavailableMessage: String {
        switch language {
        case .english:
            "\(Brand.appName) is not running, or does not allow other AI tools. Open \(Brand.appName) and turn on "
                + "Other AI tools in Settings > Safety & Privacy."
        case .simplifiedChinese:
            "\(Brand.appName) 没有运行，或不允许其他 AI 工具使用。请打开 \(Brand.appName)，并在“设置 > 安全与隐私”里打开“其他 AI 工具”。"
        }
    }

    /// The first line on the socket.
    func helloLine() -> Data {
        var params: [String: JSONValue] = ["relay": .string(Brand.helperName), "version": 1]
        if let token { params["token"] = .string(token) }
        let hello: JSONValue = ["jsonrpc": "2.0", "method": .string(MCPProtocol.helloMethod), "params": .object(params)]
        return (try? hello.encodedLine()) ?? Data()
    }

    /// Relays until `input` ends. Returns the exit status: 0 after relaying,
    /// 69 (unavailable) when the app could not be reached at all.
    public func run(input: Int32, output: Int32, errors: Int32 = STDERR_FILENO) -> Int32 {
        let out = Output(fd: output)
        let socket: Int32
        do {
            socket = try UnixSocket.connect(socketPath)
        } catch {
            _ = UnixSocket.writeAll(errors, Data((unavailableMessage + "\n").utf8))
            answerOffline(LineReader(fd: input), out)
            return 69
        }
        defer { close(socket) }
        let pending = Pending()
        let pumpDone = DispatchSemaphore(value: 0)
        let relay = self
        let pump = Thread {
            let reader = LineReader(fd: socket)
            while let line = reader.next() {
                if case .response(let id, _) = RPCIncoming.parse(line) { pending.remove(id) }
                if case .errorResponse(let id?, _, _) = RPCIncoming.parse(line) { pending.remove(id) }
                var l = line
                l.append(0x0A)
                out.write(l)
            }
            // The app went away: requests it never answered are answered now.
            for id in pending.closeAndTakeAll() { relay.answer(id: id, out) }
            pumpDone.signal()
        }
        pump.name = "mcp.relay"
        pump.start()

        var connected = UnixSocket.writeAll(socket, helloLine())
        let reader = LineReader(fd: input)
        while let line = reader.next() {
            if connected {
                let id: RPCID? = if case .request(let i, _, _) = RPCIncoming.parse(line) { i } else { nil }
                if let id, !pending.add(id) {
                    connected = false
                } else {
                    var l = line
                    l.append(0x0A)
                    connected = UnixSocket.writeAll(socket, l)
                    if connected { continue }
                    if let id { pending.remove(id) }
                }
            }
            answer(line, out)
        }
        shutdown(socket, SHUT_RDWR)
        pumpDone.wait()
        return 0
    }

    private func answerOffline(_ reader: LineReader, _ out: Output) {
        while let line = reader.next() { answer(line, out) }
    }

    /// The error reply to one message while the app cannot be reached.
    /// Notifications and replies get none.
    func answer(_ line: Data, _ out: Output) {
        let id: RPCID?
        switch RPCIncoming.parse(line) {
        case .request(let i, _, _): id = i
        case .invalid(let i, _, _): id = i
        default: return
        }
        answer(id: id, out)
    }

    func answer(id: RPCID?, _ out: Output) {
        let reply: JSONValue = [
            "jsonrpc": "2.0", "id": id?.json ?? .null,
            "error": ["code": .int(Self.unavailableCode), "message": .string(unavailableMessage)],
        ]
        if let data = try? reply.encodedLine() { out.write(data) }
    }

    /// Requests sent to the app and not answered yet.
    final class Pending: @unchecked Sendable {
        // @unchecked: all state is behind `lock`.
        private let lock = NSLock()
        private var ids: Set<RPCID> = []
        private var closed = false

        /// False once the app went away: the caller answers it itself.
        func add(_ id: RPCID) -> Bool {
            lock.withLock {
                guard !closed else { return false }
                ids.insert(id)
                return true
            }
        }

        func remove(_ id: RPCID) { _ = lock.withLock { ids.remove(id) } }

        func closeAndTakeAll() -> [RPCID] {
            lock.withLock {
                closed = true
                defer { ids = [] }
                return Array(ids)
            }
        }
    }

    final class Output: @unchecked Sendable {
        // @unchecked: writes are serialized by `lock`.
        private let lock = NSLock()
        private let fd: Int32
        init(fd: Int32) { self.fd = fd }
        func write(_ data: Data) { lock.withLock { _ = UnixSocket.writeAll(fd, data) } }
    }

}
