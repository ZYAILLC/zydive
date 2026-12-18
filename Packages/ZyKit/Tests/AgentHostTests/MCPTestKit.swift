import AppCore
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AgentHost

/// A value behind a lock, shareable with closures and threads.
final class Locked<T>: @unchecked Sendable {
    // @unchecked: `value` is only touched under `lock`.
    private let lock = NSLock()
    private var value: T

    init(_ value: T) { self.value = value }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

/// Facts the fakes report about the target app.
final class FakeProbe: TargetProbe, @unchecked Sendable {
    // @unchecked: `secure` and `focused` are behind `lock`.
    private let lock = NSLock()
    private var secure = false
    private var focused: FocusInfo?

    func setSecureInput(_ on: Bool) { lock.withLock { secure = on } }
    func secureInput() async -> Bool { lock.withLock { secure } }
    /// The element with keyboard focus, as the Mac probe reports it.
    func setFocus(_ f: FocusInfo?) { lock.withLock { focused = f } }
    func focus() async -> FocusInfo? { lock.withLock { focused } }
}

/// Everything the MCP island sees, in order.
final class EventLog: @unchecked Sendable {
    private let state = Locked<[MCPEvent]>([])

    func add(_ e: MCPEvent) { state.withLock { $0.append(e) } }
    var all: [MCPEvent] { state.withLock { $0 } }

    var confirms: [ConfirmRequest] {
        all.compactMap { if case .engine(_, .confirm(let r)) = $0 { r } else { nil } }
    }
    var questions: [QuestionRequest] {
        all.compactMap { if case .engine(_, .question(let q)) = $0 { q } else { nil } }
    }
    var said: [String] {
        all.compactMap { if case .engine(_, .say(let s)) = $0 { s } else { nil } }
    }
    var connected: [MCPClient] {
        all.compactMap { if case .connected(let c) = $0 { c } else { nil } }
    }
}

/// The app's engine with fakes behind it: a manual clock, a frame store fed
/// by hand, a recording input backend, the real safety gate and command
/// runner, and the island's real `UserGate`, answered by the test as the
/// user would.
final class MCPRig: @unchecked Sendable {
    let clock = TestClock()
    let input: RecordingInput
    let frames: FrameStore
    let elements: ElementFeed
    let probe = FakeProbe()
    let users = IslandUserGate()
    let stopSwitch = StopSwitch()
    let events = EventLog()
    let runner: CommandRunner
    let bridge: ComputerBridge
    let vault = MemoryTokenVault()
    let tokens: AccessTokens
    let host: MCPHost
    let folder: URL
    private let modeState: Locked<RunMode>
    /// How often capture was started for a look, and let go when no tool was left.
    let warmUps = Locked(0)
    let coolDowns = Locked(0)

    static let finder = AppRef(name: "Finder", bundleID: "com.apple.finder", pid: 4242)

    /// - Parameters:
    ///   - hosted: the server's one-time admissions (agy runs).
    ///   - responder: answers the recording input backend (a simulated app).
    ///   - onLook: runs before every look, as the app starts capture there
    ///     (a simulated app pushes its new frame).
    init(
        mode: RunMode = .background, credentials: (@Sendable (Int32) -> PeerCredentials?)? = nil,
        safety: SafetySettings = SafetySettings(), hosted: HostedAccess = HostedAccess(),
        responder: RecordingInput.Responder? = nil, onLook: (@Sendable () async -> Void)? = nil
    ) {
        input = RecordingInput(clock: clock, responder: responder)
        frames = FrameStore(clock: clock)
        elements = ElementFeed(clock: clock)
        modeState = Locked(mode)
        let safetyGate = SafetyGate(settings: safety, judge: nil, clock: clock)
        runner = CommandRunner(
            gate: safetyGate, input: input, userGate: users, clock: clock, frames: frames, probe: probe,
            stopSwitch: stopSwitch)
        let wiring = AgentWiring(
            clock: clock, screen: FakeScreen(clock: clock), frames: frames, elements: elements, probe: probe,
            gate: safetyGate, runner: runner, userGate: users, stopSwitch: stopSwitch)
        let events = self.events
        let modeRef = modeState
        let coolDowns = self.coolDowns
        let warmUps = self.warmUps
        bridge = ComputerBridge(
            wiring: wiring, options: .init(frameWait: 0, maxFrameAge: 1_000_000, tableWait: 0, settle: 0),
            mode: { modeRef.withLock { $0 } },
            warmUp: {
                warmUps.withLock { $0 += 1 }
                await onLook?()
            },
            coolDown: { coolDowns.withLock { $0 += 1 } }, emit: { events.add($0) })
        tokens = AccessTokens(vault: vault)
        folder = FileManager.default.temporaryDirectory.appending(
            path: "zmcp-\(UUID().uuidString.prefix(8).lowercased())", directoryHint: .isDirectory)
        host = MCPHost(
            socketURL: folder.appending(path: "run/agent.sock"), tokens: tokens, computer: bridge,
            credentials: credentials ?? PeerCredentials.of, hosted: hosted)
    }

    func setMode(_ m: RunMode) { modeState.withLock { $0 = m } }

    var socketPath: String { host.socketURL.path(percentEncoded: false) }

    /// Turns the service on, hooks the stop switch and returns a token.
    func start(label: String = "Test Tool") async throws -> String {
        await runner.attachStopSwitch()
        await host.attach(stopSwitch)
        try await host.setEnabled(true)
        return try await tokens.issue(label: label).token
    }

    /// A frame of Finder with a Save and a Send button in its element table.
    @discardableResult
    func showFinder(seq: UInt32 = 1, jpeg: Data? = nil) async -> Frame {
        let base = FakeScreen.frame(seq: seq, capturedAt: clock.now(), frontApp: Self.finder)
        let frame = Frame(
            seq: base.seq, jpeg: jpeg ?? base.jpeg, width: base.width, height: base.height,
            capturedAt: base.capturedAt, mapping: base.mapping, changed: base.changed, windowCount: base.windowCount,
            frontApp: base.frontApp)
        await frames.ingest(.frame(frame))
        let items: [Int: UIElementInfo] = [
            1: UIElementInfo(id: 1, role: "AXButton", title: "Save", rect: PixelRect(x: 100, y: 100, width: 80, height: 24)),
            2: UIElementInfo(id: 2, role: "AXButton", title: "Send", rect: PixelRect(x: 300, y: 100, width: 80, height: 24)),
        ]
        await elements.put(
            ElementTable(id: "t\(seq)", frameSeq: seq, items: items, truncated: false, width: frame.width, height: frame.height))
        return frame
    }

    func finish() async {
        try? await host.setEnabled(false)
        try? FileManager.default.removeItem(at: folder)
    }

    /// Answers the newest waiting confirmation as the user, in the island.
    func answerConfirm(_ answer: ConfirmAnswer, count: Int = 1) async -> ConfirmRequest? {
        guard await realTimeUntil({ self.events.confirms.count >= count && self.users.waitingCount > 0 }) else {
            return nil
        }
        let request = events.confirms[count - 1]
        users.resolve(request.id, answer)
        return request
    }
}

/// Runs `body` with `rig` and always turns the service off and removes the
/// rig's folder afterwards.
func withRig(_ rig: MCPRig, _ body: (MCPRig) async throws -> Void) async throws {
    do {
        try await body(rig)
    } catch {
        await rig.finish()
        throw error
    }
    await rig.finish()
}

/// A minimal MCP client written for the tests, independent of the server's
/// own JSON and socket code: POSIX calls and `JSONSerialization` only.
final class MiniClient: @unchecked Sendable {
    /// The socket, owned by this client: closed once, by `deinit`, after
    /// the reader thread let go of it (a number closed early could already
    /// name another test's descriptor).
    private let fd: Int32
    private let state = Locked<(lines: [[String: Any]], ended: Bool)>(([], false))
    private var nextID = 0
    /// Signalled when the reader thread is done with `fd`; nil before it started.
    private var readerDone: DispatchSemaphore?

    enum Failure: Error { case socket(Int32), connect(Int32), path }

    init(path: String) throws {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        // Nothing to close yet: a throw before `fd` is set runs no deinit.
        guard s >= 0 else { throw Failure.socket(errno) }
        fd = s
        // From here on a throw runs deinit, which closes `fd` (once).
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw Failure.path }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
        }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { throw Failure.connect(errno) }
        let fd = self.fd
        let state = self.state
        let done = DispatchSemaphore(value: 0)
        readerDone = done
        Thread.detachNewThread {
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n <= 0 { break }
                buffer.append(contentsOf: chunk[0..<n])
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<nl]
                    buffer.removeSubrange(buffer.startIndex...nl)
                    if let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] {
                        state.withLock { $0.lines.append(obj) }
                    }
                }
            }
            state.withLock { $0.ended = true }
            done.signal()
        }
    }

    deinit {
        // The reader's read returns once the socket is shut down; only then
        // is the number given back.
        shutdown(fd, SHUT_RDWR)
        readerDone?.wait()
        close(fd)
    }

    var ended: Bool { state.withLock { $0.ended } }
    var received: [[String: Any]] { state.withLock { $0.lines } }

    func sendRaw(_ object: [String: Any]) {
        var data = try! JSONSerialization.data(withJSONObject: object)
        data.append(0x0A)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    /// The helper's first line.
    func hello(token: String?) {
        var params: [String: Any] = ["relay": "test"]
        if let token { params["token"] = token }
        sendRaw(["jsonrpc": "2.0", "method": "zydive/hello", "params": params])
    }

    /// Sends a request and returns its id.
    @discardableResult
    func send(_ method: String, _ params: [String: Any]? = nil, modern: Bool = false) -> Int {
        nextID += 1
        var p = params ?? [:]
        if modern {
            p["_meta"] = [
                "io.modelcontextprotocol/protocolVersion": "2026-07-28",
                "io.modelcontextprotocol/clientCapabilities": [String: Any](),
                "io.modelcontextprotocol/clientInfo": ["name": "mini-client", "version": "1"],
            ]
        }
        var message: [String: Any] = ["jsonrpc": "2.0", "id": nextID, "method": method]
        if params != nil || modern { message["params"] = p }
        sendRaw(message)
        return nextID
    }

    func notify(_ method: String, _ params: [String: Any]) {
        sendRaw(["jsonrpc": "2.0", "method": method, "params": params])
    }

    /// The reply to request `id`, waiting for it.
    func reply(_ id: Int, seconds: Double = 10) async -> [String: Any]? {
        _ = await realTimeUntil(seconds: seconds) { self.find(id) != nil || self.ended }
        return find(id)
    }

    func find(_ id: Int) -> [String: Any]? {
        received.first { ($0["id"] as? Int) == id }
    }

    /// Legacy handshake.
    func initialize() async -> [String: Any]? {
        let id = send(
            "initialize",
            ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "mini", "version": "1"]])
        let r = await reply(id)
        notify("notifications/initialized", [:])
        return r
    }

    func call(_ tool: String, _ args: [String: Any] = [:], modern: Bool = true) -> Int {
        send("tools/call", ["name": tool, "arguments": args], modern: modern)
    }
}

extension [String: Any] {
    var result: [String: Any]? { self["result"] as? [String: Any] }
    var errorCode: Int? { (self["error"] as? [String: Any])?["code"] as? Int }
    var errorMessage: String? { (self["error"] as? [String: Any])?["message"] as? String }
    var content: [[String: Any]] { (result?["content"] as? [[String: Any]]) ?? [] }
    var text: String { content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n") }
    var images: [Data] {
        content.compactMap { $0["type"] as? String == "image" ? ($0["data"] as? String).flatMap { Data(base64Encoded: $0) } : nil }
    }
    var isError: Bool { result?["isError"] as? Bool ?? false }
}
