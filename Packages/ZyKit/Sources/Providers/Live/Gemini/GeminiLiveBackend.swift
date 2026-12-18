// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Counters for one live session (shown in the developer log and used by tests).
public struct GeminiLiveStats: Hashable, Sendable {
    /// New connections after the first (drops and planned switches).
    public var reconnects = 0
    public var framesSent = 0
    /// Frames dropped because they came faster than one per second, or
    /// while reconnecting.
    public var framesDropped = 0
    public var audioBytesSent = 0
    /// Microphone audio dropped while reconnecting.
    public var audioBytesDropped = 0
    /// Tool calls delivered again (or replayed after resuming) that did not run again.
    public var repeatedCalls = 0
}

/// Why a live session cannot take input.
public enum GeminiLiveError: Error, Hashable, Sendable {
    /// `connect` has not finished.
    case notConnected
    /// The session was closed or failed.
    case closed
}

/// Gemini Live (`BidiGenerateContent` over a WebSocket) as a `LiveBackend`.
///
/// - The socket opens through `ProviderTransport`: the consent for the
///   realtime address and the key from the keychain are checked first, and
///   the consent again before every message.
/// - Microphone audio goes out as 16 kHz PCM16 in 40 ms pieces; screen
///   frames at most once per second (faster ones are dropped).
/// - The setup turns on context compression (audio with video stops after
///   two minutes without it) and session resumption. When the server
///   announces the end of a connection (`goAway`) the session moves to a
///   new one with the latest handle at once; when a connection drops it
///   tries again after 1, 2 and 4 seconds, then gives up. Nothing is sent
///   while reconnecting except what waits for the new connection (typed
///   text, tool results).
/// - No tool call runs twice (see `GeminiCallLedger`).
/// - `close()` ends everything at once, including a reconnect in progress.
public actor GeminiLiveBackend: LiveBackend {
    public nonisolated let limits: LiveLimits
    public nonisolated let events: AsyncThrowingStream<LiveEvent, any Error>
    /// What the user must have agreed to before `connect` works: the Gemini
    /// vendor at its realtime address, for voice, screenshots, app text,
    /// the request and personal context.
    public nonisolated let consentScope: ConsentScope

    private let feed: AsyncThrowingStream<LiveEvent, any Error>.Continuation
    private let transport: ProviderTransport
    private let socketVendor: VendorDescriptor
    private let socketPath: String
    private let options: GeminiLiveOptions
    private let clock: any SessionClock
    private let log: AppLog?

    private enum Phase { case idle, connecting, open, reconnecting, closed }
    private var phase = Phase.idle
    private var socket: ProviderSocket?
    /// A socket still in its setup, so `close()` can end it too.
    private var settingUp: ProviderSocket?
    /// Number of the current connection, from 1.
    private var epoch = 0
    private var resumed = false
    private var instructions = ""
    private var tools: [ToolSpec] = []
    private var handle: (value: String, at: Double)?
    private var ledger = GeminiCallLedger()
    private var framer: GeminiPCMFramer
    private var lastFrameAt: Double?
    /// Typed text that arrived while reconnecting.
    private var waitingText: [String] = []
    private var loop: Task<Void, Never>?
    private var reconnecting: Task<Void, Never>?
    public private(set) var stats = GeminiLiveStats()

    /// `vendor` is the Gemini entry of the vendor table (its REST address);
    /// the realtime address is derived from it.
    public init(
        vendor: VendorDescriptor, transport: ProviderTransport, options: GeminiLiveOptions = GeminiLiveOptions(),
        clock: any SessionClock = SystemSessionClock(), log: AppLog? = nil
    ) throws {
        let endpoint = try GeminiLiveSetup.endpoint(for: vendor)
        socketVendor = endpoint.vendor
        socketPath = endpoint.path
        consentScope = ConsentScope(
            vendor: endpoint.vendor.id, address: endpoint.vendor.baseURL!, categories: GeminiLiveSetup.carries)
        self.transport = transport
        self.options = options
        self.clock = clock
        self.log = log
        limits = LiveLimits(
            maxFramesPerSecond: GeminiLiveSetup.maxFramesPerSecond, audioSampleRate: GeminiLiveSetup.inputSampleRate,
            outputSampleRate: GeminiLiveSetup.outputSampleRate, prefersCrops: false)
        framer = GeminiPCMFramer(sampleRate: GeminiLiveSetup.inputSampleRate, milliseconds: options.audioChunkMs)
        (events, feed) = AsyncThrowingStream<LiveEvent, any Error>.makeStream(bufferingPolicy: .unbounded)
    }

    // MARK: connecting

    public func connect(instructions: String, tools: [ToolSpec]) async throws {
        switch phase {
        case .idle: break
        case .closed: throw GeminiLiveError.closed
        case .connecting, .open, .reconnecting: return
        }
        phase = .connecting
        self.instructions = instructions
        self.tools = tools
        feed.onTermination = { [weak self] _ in
            guard let self else { return }
            Task { await self.close() }
        }
        do {
            let (socket, early) = try await open(handle: nil)
            guard phase == .connecting else {
                socket.close()
                throw GeminiLiveError.closed
            }
            install(socket, resumed: false, early: early)
            await record("live_connected", [:])
        } catch {
            // Closed while connecting: say so, not how the socket ended.
            if phase == .closed { throw GeminiLiveError.closed }
            await fail(error)
            throw error
        }
    }

    /// Opens a socket, sends the setup and waits for `setupComplete`.
    /// Returns the socket and the messages that came with the setup.
    private func open(handle: String?) async throws -> (ProviderSocket, [GeminiServerMessage]) {
        let request = ProviderRequest(
            method: .get, path: socketPath, carries: GeminiLiveSetup.carries, timeout: options.setupTimeout)
        let socket = try await transport.openSocket(request, to: socketVendor)
        guard phase == .connecting || phase == .reconnecting else {
            socket.close()
            throw GeminiLiveError.closed
        }
        settingUp = socket
        defer { settingUp = nil }
        do {
            let setup = GeminiLiveSetup.message(options: options, instructions: instructions, tools: tools, handle: handle)
            try await socket.send(GeminiLiveSetup.encode(setup))
            let early = try await Self.waitForSetup(socket, clock: clock, timeout: options.setupTimeout)
            return (socket, early)
        } catch {
            socket.close()
            throw error
        }
    }

    /// Reads until `setupComplete`, or throws after `timeout` seconds.
    private static func waitForSetup(_ socket: ProviderSocket, clock: any SessionClock, timeout: Double) async throws
        -> [GeminiServerMessage]
    {
        try await withThrowingTaskGroup(of: [GeminiServerMessage]?.self) { group in
            group.addTask {
                var seen: [GeminiServerMessage] = []
                while true {
                    let message = try GeminiLiveDecoder.decode(try await socket.receive())
                    if let error = message.error { throw error }
                    seen.append(message)
                    if message.setupComplete { return seen }
                }
            }
            group.addTask {
                try await clock.sleep(seconds: timeout)
                return nil
            }
            do {
                guard let first = try await group.next(), let seen = first else {
                    // Timed out: closing the socket ends the reading child.
                    socket.close()
                    throw ProviderError(.network, code: "setup_timeout")
                }
                group.cancelAll()
                return seen
            } catch {
                socket.close()
                throw error
            }
        }
    }

    /// Makes `socket` the current connection and starts reading it.
    private func install(_ socket: ProviderSocket, resumed: Bool, early: [GeminiServerMessage]) {
        epoch += 1
        self.socket = socket
        self.resumed = resumed
        phase = .open
        lastFrameAt = nil
        let current = epoch
        loop = Task { [weak self] in
            while true {
                let message: String
                do {
                    message = try await socket.receive()
                } catch {
                    await self?.lost(error, epoch: current)
                    return
                }
                guard let self else { return }
                guard await self.handle(message, epoch: current) else { return }
            }
        }
        for message in early { process(message) }
    }

    // MARK: receiving

    /// Handles one message of connection `epoch`; false once that
    /// connection is no longer the current one.
    private func handle(_ raw: String, epoch: Int) async -> Bool {
        guard epoch == self.epoch, phase == .open else { return false }
        let message: GeminiServerMessage
        do {
            message = try GeminiLiveDecoder.decode(raw)
        } catch {
            // One unreadable message does not end the session.
            await record("live_bad_message", [:])
            return true
        }
        if let error = message.error {
            await lost(error, epoch: epoch)
            return false
        }
        process(message)
        await deliver(pendingAnswers())
        if message.goAwayIn != nil {
            await record("live_go_away", ["seconds": .double(message.goAwayIn ?? 0)])
            beginReconnect(planned: true)
            return false
        }
        return true
    }

    private var answersToResend: [GeminiCallLedger.Delivery] = []

    private func pendingAnswers() -> [GeminiCallLedger.Delivery] {
        defer { answersToResend.removeAll() }
        return answersToResend
    }

    private func process(_ message: GeminiServerMessage) {
        if let handle = message.handle {
            self.handle = (handle, clock.now())
            ledger.noteHandle()
        }
        for item in message.items {
            switch item {
            case .event(let event):
                feed.yield(event)
            case .toolCall(let call, let hasID):
                switch ledger.receive(call, hasID: hasID, epoch: epoch, resumed: resumed) {
                case .run(let call): feed.yield(.toolCall(call))
                case .answerAgain(let delivery): answersToResend.append(delivery)
                case .ignore: break
                }
                stats.repeatedCalls = ledger.repeated
            case .cancelled(let ids):
                ledger.cancel(ids)
                feed.yield(.toolCallsCancelled(ids))
            }
        }
    }

    /// The connection of `epoch` ended with `error`.
    private func lost(_ error: any Error, epoch: Int) async {
        guard epoch == self.epoch, phase == .open else { return }
        let verdict = GeminiLiveFailure.classify(error)
        await record("live_dropped", ["reason": .code(verdict.code), "retry": .bool(verdict.retry)])
        if verdict.retry {
            beginReconnect(planned: false)
        } else {
            await fail(verdict.error)
        }
    }

    // MARK: reconnecting

    /// Leaves the current connection and connects again: at once when the
    /// server asked (`planned`), else after the configured waits.
    private func beginReconnect(planned: Bool) {
        guard phase == .open else { return }
        phase = .reconnecting
        let old = socket
        socket = nil
        loop?.cancel()
        loop = nil
        framer.reset()
        reconnecting = Task { [weak self] in
            old?.close()
            await self?.reconnect(planned: planned)
        }
    }

    private func reconnect(planned: Bool) async {
        var attempt = 0
        var immediate = planned
        var lastError: any Error = ProviderError(.network)
        var dropHandle = false
        while phase == .reconnecting {
            if immediate {
                immediate = false
                feed.yield(.reconnecting(attempt: 0))
            } else {
                guard attempt < options.reconnectDelays.count else {
                    await fail(lastError)
                    return
                }
                let delay = options.reconnectDelays[attempt]
                attempt += 1
                feed.yield(.reconnecting(attempt: attempt))
                do {
                    try await clock.sleep(seconds: delay)
                } catch {
                    return
                }
            }
            guard phase == .reconnecting, !Task.isCancelled else { return }
            let resumeWith = dropHandle ? nil : validHandle()
            do {
                let (socket, early) = try await open(handle: resumeWith)
                guard phase == .reconnecting else {
                    socket.close()
                    return
                }
                stats.reconnects += 1
                install(socket, resumed: resumeWith != nil, early: early)
                if resumeWith == nil { feed.yield(.warning(code: "session_restarted")) }
                feed.yield(.resumed)
                await record("live_reconnected", ["resumed": .bool(resumeWith != nil), "attempt": .int(attempt)])
                await deliver(pendingAnswers() + ledger.afterReconnect(epoch: epoch))
                let texts = waitingText
                waitingText.removeAll()
                for text in texts { await sendMessage(GeminiLiveSetup.text(text)) }
                return
            } catch {
                guard phase == .reconnecting else { return }
                let verdict = GeminiLiveFailure.classify(error)
                if !verdict.retry {
                    // A handle the server no longer takes: start over without it, once.
                    if resumeWith != nil, verdict.handleMayBeStale, !dropHandle {
                        dropHandle = true
                        immediate = true
                        continue
                    }
                    await fail(verdict.error)
                    return
                }
                lastError = verdict.error
            }
        }
    }

    private func validHandle() -> String? {
        guard let handle, clock.now() - handle.at < options.handleLifetime else { return nil }
        return handle.value
    }

    // MARK: sending

    public func send(audio: Data) async throws {
        try requireStarted()
        guard phase == .open else {
            stats.audioBytesDropped += audio.count
            return
        }
        for piece in framer.append(audio) {
            guard await sendMessage(GeminiLiveSetup.audio(piece, rate: limits.audioSampleRate)) else { return }
            stats.audioBytesSent += piece.count
        }
    }

    public func endAudio() async throws {
        try requireStarted()
        guard phase == .open else { return }
        if let rest = framer.flush(), await sendMessage(GeminiLiveSetup.audio(rest, rate: limits.audioSampleRate)) {
            stats.audioBytesSent += rest.count
        }
        await sendMessage(GeminiLiveSetup.audioStreamEnd)
    }

    /// `note` is not sent: frames form a video stream with no captions, and
    /// a text would start a user turn.
    public func send(frame: Frame, note: String?) async throws {
        try requireStarted()
        let now = clock.now()
        if let last = lastFrameAt, now - last < 1 / limits.maxFramesPerSecond - 0.001 {
            stats.framesDropped += 1
            return
        }
        guard phase == .open, !frame.jpeg.isEmpty else {
            stats.framesDropped += 1
            return
        }
        lastFrameAt = now
        if await sendMessage(GeminiLiveSetup.video(frame.jpeg)) { stats.framesSent += 1 }
    }

    public func send(text: String) async throws {
        try requireStarted()
        guard !text.isEmpty else { return }
        guard phase == .open else {
            waitingText.append(text)
            return
        }
        await sendMessage(GeminiLiveSetup.text(text))
    }

    public func reply(to call: ToolCall, _ result: JSONValue) async throws {
        guard phase != .closed else { return }
        let object: JSONValue = result.objectValue != nil ? result : .object(["result": result])
        await deliver(ledger.answer(call.id, result: object, epoch: epoch, connected: phase == .open))
    }

    private func deliver(_ deliveries: [GeminiCallLedger.Delivery]) async {
        for delivery in deliveries {
            let message: JSONValue
            switch delivery {
            case .response(_, let id, let name, let result):
                message = GeminiLiveSetup.toolResponse(id: id, name: name, result: result)
            case .note(_, let text):
                message = GeminiLiveSetup.text(text)
            }
            if await sendMessage(message) {
                ledger.sent(delivery)
            } else {
                ledger.unsent(delivery)
            }
        }
    }

    /// Sends one message on the current connection. False when there is
    /// none or it dropped (a reconnect then starts); a refusal (consent
    /// withdrawn) ends the session.
    @discardableResult
    private func sendMessage(_ message: JSONValue) async -> Bool {
        guard phase == .open, let socket else { return false }
        let current = epoch
        do {
            try await socket.send(GeminiLiveSetup.encode(message))
            return true
        } catch {
            if error is TransportRefusal {
                await fail(error)
            } else {
                await lost(error, epoch: current)
            }
            return false
        }
    }

    private func requireStarted() throws {
        switch phase {
        case .idle, .connecting: throw GeminiLiveError.notConnected
        case .closed: throw GeminiLiveError.closed
        case .open, .reconnecting: break
        }
    }

    // MARK: ending

    public func close() async {
        guard phase != .closed else { return }
        phase = .closed
        await shutDown()
        feed.finish()
        await record("live_closed", [:])
    }

    private func fail(_ error: any Error) async {
        guard phase != .closed else { return }
        phase = .closed
        await shutDown()
        feed.finish(throwing: error)
        await record("live_failed", ["reason": .code(GeminiLiveFailure.classify(error).code)])
    }

    private func shutDown() async {
        epoch += 1
        reconnecting?.cancel()
        reconnecting = nil
        loop?.cancel()
        loop = nil
        let current = socket
        let pending = settingUp
        socket = nil
        settingUp = nil
        framer.reset()
        waitingText.removeAll()
        current?.close()
        pending?.close()
    }

    private func record(_ kind: String, _ fields: [String: LogValue]) async {
        guard let log else { return }
        var all = fields
        all["vendor"] = .code(socketVendor.id)
        all["model"] = .code(options.model)
        await log.event(kind, all)
    }
}

/// How a live connection ended: try again or give up, and with which error.
struct GeminiLiveFailure {
    var retry: Bool
    var error: any Error
    /// The server may have refused a resumption handle (start over without it).
    var handleMayBeStale: Bool
    var code: String

    static func classify(_ error: any Error) -> GeminiLiveFailure {
        switch error {
        case is CancellationError, is GeminiLiveError:
            return GeminiLiveFailure(retry: false, error: error, handleMayBeStale: false, code: "cancelled")
        case let refusal as TransportRefusal:
            return GeminiLiveFailure(retry: false, error: refusal, handleMayBeStale: false, code: "refused")
        case let provider as ProviderError:
            return GeminiLiveFailure(
                retry: provider.isTransient, error: provider, handleMayBeStale: stale(provider.kind), code: provider.kindCode)
        case SocketFailure.unsupported:
            return GeminiLiveFailure(retry: false, error: error, handleMayBeStale: false, code: "unsupported")
        case SocketFailure.handshake(let status, _):
            let provider = providerError(code: 1006, reason: nil, status: status)
            return GeminiLiveFailure(
                retry: provider.isTransient, error: provider, handleMayBeStale: stale(provider.kind), code: provider.kindCode)
        case SocketFailure.closed(let code, let reason):
            let provider = providerError(code: code, reason: reason, status: nil)
            return GeminiLiveFailure(
                retry: provider.isTransient, error: provider, handleMayBeStale: stale(provider.kind), code: provider.kindCode)
        case is URLError:
            return GeminiLiveFailure(retry: true, error: ProviderError(.network), handleMayBeStale: false, code: "network")
        default:
            return GeminiLiveFailure(retry: true, error: ProviderError(.network), handleMayBeStale: false, code: "network")
        }
    }

    private static func stale(_ kind: ProviderError.Kind) -> Bool {
        switch kind {
        case .unsupported, .badReply: true
        default: false
        }
    }

    /// The documented close codes: 1007 a request the server does not take;
    /// 1008 a refused key, model or region, the 120-second idle close or a
    /// second connection on the same handle; 1011 limits, the end of the
    /// connection's lifetime and server errors.
    static func providerError(code closeCode: Int, reason: String?, status: Int?) -> ProviderError {
        let reason = reason ?? ""
        let lower = reason.lowercased()
        let message = reason.isEmpty ? nil : reason
        let code = "ws_\(closeCode)"
        if let status {
            let kind: ProviderError.Kind
            switch status {
            case 401: kind = .unauthorized
            case 403: kind = .forbidden(region: false)
            case 404: kind = .modelUnavailable
            case 429: kind = .rateLimited(retryAfter: nil)
            case 400: kind = .unsupported(param: nil)
            case 500...599: kind = .overloaded
            default: kind = .badReply
            }
            return ProviderError(kind, status: status, code: "http_\(status)", message: message)
        }
        func mentions(_ words: [String]) -> Bool { words.contains { lower.contains($0) } }
        switch closeCode {
        case 1007:
            return ProviderError(.unsupported(param: nil), code: code, message: message)
        case 1008:
            if mentions(["inactivity", "already_exists", "already exists"]) {
                return ProviderError(.network, code: code, message: message)
            }
            if mentions(["api key", "api_key", "unauthenticated", "credential", "401"]) {
                return ProviderError(.unauthorized, code: code, message: message)
            }
            if mentions(["country", "region", "territory", "location"]) {
                return ProviderError(.forbidden(region: true), code: code, message: message)
            }
            if mentions(["not found", "not_found", "404", "is not supported", "model"]) {
                return ProviderError(.modelUnavailable, code: code, message: message)
            }
            return ProviderError(.forbidden(region: false), code: code, message: message)
        case 1011:
            if mentions(["resource_exhausted", "quota", "429", "rate"]) {
                let kind = GeminiErrors.resourceExhausted(httpStatus: 429, quotaIDs: [], message: reason, retryAfter: nil)
                return ProviderError(kind, code: code, message: message)
            }
            if mentions(["deadline", "duration"]) { return ProviderError(.network, code: code, message: message) }
            return ProviderError(.overloaded, code: code, message: message)
        default:
            return ProviderError(.network, code: code, message: message)
        }
    }
}
