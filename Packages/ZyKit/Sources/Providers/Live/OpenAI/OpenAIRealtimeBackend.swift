// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation
import Synchronization

/// Settings of an OpenAI Realtime session.
public struct OpenAIRealtimeOptions: Hashable, Sendable {
    /// The realtime model, from the user's live model setting.
    public var model: String
    /// True: the model answers with its voice (and a transcript); false: text only.
    public var speak = true
    public var voice = "marin"
    /// Transcribes what the user says (shown on the island); nil turns it off.
    public var transcriptionModel: String? = "gpt-live-transcribe"
    /// Quiet that ends the user's turn.
    public var silenceMilliseconds = 300
    /// The service's noise reduction, applied before it detects speech and
    /// before the model hears the audio: `far_field` for a laptop's or a
    /// room microphone, `near_field` for a headset; nil leaves it off.
    public var noiseReduction: String? = "far_field"
    /// How loud audio must be to count as speech, 0 to 1 (the service's
    /// default is 0.5). Higher keeps quieter voices further from the
    /// microphone from starting a turn.
    public var speechThreshold = 0.6
    /// What goes over the connection; the user agrees to exactly these.
    public var carries: Set<ConsentCategory> = OpenAIRealtimeOptions.liveContent
    /// Screen images kept in the conversation; older ones are deleted
    /// (every image stays in the context and is billed on each reply).
    public var keepImages = 2
    /// Waits before each reconnect attempt after a drop.
    public var reconnectDelays: [Double] = [1, 2, 4]
    /// Seconds to wait for the vendor to accept the session configuration.
    public var setupTimeout: Double = 15

    /// Realtime models named in OpenAI's documentation (checked 2026-12-18).
    /// The model list of the account is preferred where it is available.
    public static let knownModels = ["gpt-realtime-2.1", "gpt-realtime-2.1-mini"]

    /// Voice, screen, the request and the names and values of the app's
    /// controls (tool results).
    public static let liveContent: Set<ConsentCategory> = [.voice, .screenshots, .requestText, .appText]

    /// Whose realtime protocol the session speaks.
    public var dialect: RealtimeDialect = .openAI

    public init(model: String) {
        self.model = model
    }

    /// Options for Alibaba Cloud's Qwen-Omni-Realtime models: its own
    /// transcription model and voice, and no noise reduction field (the
    /// service documents none).
    public static func qwen(model: String) -> OpenAIRealtimeOptions {
        var o = OpenAIRealtimeOptions(model: model)
        o.dialect = .qwen
        o.voice = "Tina"
        o.transcriptionModel = "qwen3-asr-flash-realtime"
        o.noiseReduction = nil
        // Its voice detection ends a turn at the short pauses inside a
        // sentence when given 300 ms, and the model then acts on half of it.
        o.silenceMilliseconds = 700
        return o
    }

    /// Qwen realtime models in Alibaba Cloud's documentation (checked
    /// 2026-12-20), the default first.
    public static let knownQwenModels = ["qwen3.8-omni-flash-realtime", "qwen3.5-omni-plus-realtime", "qwen3.5-omni-flash-realtime"]
}

/// The realtime protocols this backend speaks. They share the event names
/// of the session, the audio buffer, function calls and responses.
public enum RealtimeDialect: String, Hashable, Sendable {
    /// OpenAI's Realtime API.
    case openAI
    /// Alibaba Cloud Model Studio's Qwen-Omni-Realtime: microphone audio at
    /// 16 kHz, screen frames through an image buffer that is committed with
    /// the user's speech (JPEG, at most 256 KB as base64, after the first
    /// audio), tools declared under `function`, and no way to delete an
    /// item or to put an earlier conversation back.
    case qwen

    var limits: LiveLimits {
        switch self {
        case .openAI: LiveLimits(maxFramesPerSecond: 0.5, audioSampleRate: 24_000, prefersCrops: true)
        case .qwen: LiveLimits(maxFramesPerSecond: 0.5, audioSampleRate: 16_000, outputSampleRate: 24_000, prefersCrops: false)
        }
    }
}

extension VendorDescriptor {
    /// This vendor at the address of Qwen's realtime service: the same host
    /// as `address` (a workspace's own domain, which the newer models
    /// need) or as the vendor's own address, under `/api-ws/v1`.
    public func qwenRealtime(address: String?) -> VendorDescriptor? {
        let source = address.flatMap { try? ServiceAddress($0) } ?? baseURL
        guard let source, let base = try? ServiceAddress("https://\(source.host)/api-ws/v1") else { return nil }
        var v = self
        v.baseURL = base
        return v
    }
}

/// Why a realtime call was refused locally.
public enum RealtimeSessionError: Error, Hashable, Sendable {
    /// `connect` has not finished (or was not called).
    case notConnected
    /// The session was closed.
    case closed
    /// `connect` was called twice.
    case alreadyConnected
    /// Audio that is not whole 16-bit samples.
    case badAudio
}

/// The OpenAI Realtime API over one WebSocket (`/realtime?model=…`):
/// microphone audio in at 24 kHz with server voice activity detection (the
/// user can talk over the model), screen frames as separate image items
/// (at most one every two seconds, only the newest `keepImages` kept),
/// function calling, and the model's voice out at 24 kHz.
///
/// Every connection goes through `ProviderTransport.openSocket`: it needs
/// the user's consent for this vendor and address for voice, screen,
/// request and app text, and the API key from the keychain. Signing in
/// with ChatGPT is not used here: OpenAI's documentation for that route
/// says audio input is not supported.
///
/// A drop is retried after 1, 2 and 4 seconds (`reconnectDelays`). A new
/// connection is a new, empty session, so the recent conversation is put
/// back first (`RealtimeHistory`). Tool calls are handed out once per call
/// id for the whole session (`RealtimeCallLedger`), so a call that already
/// ran is never run again after a reconnect. `close()` ends everything at
/// once, also a reconnect that is waiting.
public actor OpenAIRealtimeBackend: LiveBackend {
    public nonisolated let limits: LiveLimits
    public nonisolated let events: AsyncThrowingStream<LiveEvent, any Error>

    public nonisolated let options: OpenAIRealtimeOptions
    private let feed: AsyncThrowingStream<LiveEvent, any Error>.Continuation
    private let transport: ProviderTransport
    private let vendor: VendorDescriptor
    private let clock: any SessionClock

    private enum State { case idle, connecting, open, reconnecting, closed }
    private enum Outgoing {
        case text(String)
        case reply(ToolCall, JSONValue)
    }

    private var state: State = .idle
    private var socket: ProviderSocket?
    /// Bumped for every connection; work of an older one is ignored.
    private var generation = 0
    private var instructions = ""
    private var tools: [ToolSpec] = []
    private var readTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var connectTask: Task<ProviderSocket, any Error>?
    /// The socket being set up (closed at once by `close()`).
    private var establishing: ProviderSocket?

    private var ledger = RealtimeCallLedger()
    private var history = RealtimeHistory()
    /// Call ids the current connection's conversation holds.
    private var callsInSession: Set<String> = []
    /// Text and tool results that arrived while reconnecting.
    private var pending: [Outgoing] = []

    private var images: [String] = []
    /// Audio went out on this connection (Qwen takes images only after it).
    private var audioSent = false
    private var imageSeq = 0
    private var lastFrameAt: Double?

    private var currentResponse: String?
    /// A reply the user talked over or cancelled: its remaining voice is dropped.
    private var mutedResponse: String?
    private var replyText = ""
    /// Call ids whose output the current connection's conversation holds.
    private var outputsInSession: Set<String> = []

    /// Frames sent and dropped (too soon after the last), for the bench.
    public private(set) var framesSent = 0
    public private(set) var framesDropped = 0
    public private(set) var reconnects = 0

    public init(
        vendor: VendorDescriptor, transport: ProviderTransport, options: OpenAIRealtimeOptions,
        clock: any SessionClock = SystemSessionClock()
    ) {
        self.vendor = vendor
        self.transport = transport
        self.options = options
        self.clock = clock
        limits = options.dialect.limits
        (events, feed) = AsyncThrowingStream<LiveEvent, any Error>.makeStream(bufferingPolicy: .unbounded)
    }

    // MARK: - Session

    public func connect(instructions: String, tools: [ToolSpec]) async throws {
        guard state == .idle else { throw state == .closed ? RealtimeSessionError.closed : RealtimeSessionError.alreadyConnected }
        self.instructions = instructions
        self.tools = tools
        state = .connecting
        let opening = Task { try await self.establish() }
        connectTask = opening
        do {
            let socket = try await opening.value
            connectTask = nil
            guard state == .connecting else {
                socket.close()
                throw RealtimeSessionError.closed
            }
            install(socket)
            await log("live_connect", ["outcome": .code("open")])
        } catch {
            connectTask = nil
            if state == .closed { throw RealtimeSessionError.closed }
            state = .idle
            await log("live_connect", ["outcome": .code("failed"), "reason": .code(Self.reason(error))])
            throw ProviderError.wrap(Self.providerError(error))
        }
    }

    public func close() async {
        guard state != .closed else { return }
        state = .closed
        readTask?.cancel()
        reconnectTask?.cancel()
        connectTask?.cancel()
        readTask = nil
        reconnectTask = nil
        connectTask = nil
        socket?.close()
        socket = nil
        establishing?.close()
        establishing = nil
        pending.removeAll()
        feed.finish()
        await log("live_close", [:])
    }

    /// Stops the model's current reply at once: its remaining voice is
    /// dropped here and the vendor is told to cancel it.
    public func cancelReply() async {
        guard state == .open, let socket else { return }
        mutedResponse = currentResponse
        try? await socket.send(RealtimeClientEvent.cancelResponse)
    }

    // MARK: - Input

    public func send(audio: Data) async throws {
        try requireUsable()
        guard audio.count % 2 == 0 else { throw RealtimeSessionError.badAudio }
        guard state == .open, let socket, !audio.isEmpty else { return }  // dropped while reconnecting
        do {
            try await socket.send(RealtimeClientEvent.appendAudio(audio))
            audioSent = true
        } catch TransportRefusal.undeclaredImage {
            // Audio whose base64 happens to start like an image on a
            // connection without screenshots: drop this piece only.
        } catch {
            try await endIfRefused(error)
        }
    }

    public func send(frame: Frame, note: String?) async throws {
        try await send(frame: frame, note: note, throttled: true)
    }

    /// The result of steps: one extra frame, so the model need not ask
    /// whether they worked. The regular frames then wait their interval.
    public func sendAfterSteps(frame: Frame, note: String) async throws {
        try await send(frame: frame, note: note, throttled: false)
    }

    private func send(frame: Frame, note: String?, throttled: Bool) async throws {
        try requireUsable()
        guard state == .open, let socket else { return }
        let now = clock.now()
        if throttled, let last = lastFrameAt, now - last < 1 / limits.maxFramesPerSecond {
            framesDropped += 1
            return
        }
        guard options.carries.contains(.screenshots) else { throw TransportRefusal.undeclaredImage }
        if options.dialect == .qwen {
            try await sendToImageBuffer(frame, on: socket, at: now)
            return
        }
        imageSeq += 1
        let itemID = "img_\(imageSeq)"
        lastFrameAt = now
        do {
            try await socket.send(RealtimeClientEvent.image(itemID: itemID, jpeg: frame.jpeg, note: note))
            framesSent += 1
            images.append(itemID)
            while images.count > max(1, options.keepImages) {
                try await socket.send(RealtimeClientEvent.deleteItem(images.removeFirst()))
            }
        } catch {
            try await endIfRefused(error)
        }
    }

    /// Qwen: the frame joins the image buffer, which the service commits
    /// with the user's next words. It takes no note and no deleting.
    private func sendToImageBuffer(_ frame: Frame, on socket: ProviderSocket, at now: Double) async throws {
        guard audioSent, let jpeg = JPEGFit.fit(frame.jpeg, maxBytes: RealtimeClientEvent.qwenImageBytes) else {
            framesDropped += 1
            return
        }
        lastFrameAt = now
        do {
            try await socket.send(RealtimeClientEvent.bufferedImage(jpeg))
            framesSent += 1
        } catch {
            try await endIfRefused(error)
        }
    }

    public func send(text: String) async throws {
        try requireUsable()
        await deliver(.text(text))
    }

    public func reply(to call: ToolCall, _ result: JSONValue) async throws {
        try requireUsable()
        switch ledger.answer(call.id, result) {
        case .duplicate, .unknown: return
        case .send: history.add(.output(callID: call.id, result))
        }
        await deliver(.reply(call, result))
    }

    // MARK: - Connection

    /// Opens a socket, waits for the session, configures it and waits until
    /// the vendor accepted the configuration.
    private func establish() async throws -> ProviderSocket {
        let model = options.model.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._"))) ?? ""
        let request = ProviderRequest(method: .get, path: "/realtime?model=\(model)", carries: options.carries, timeout: 20)
        let socket = try await transport.openSocket(request, to: vendor)
        guard state == .connecting || state == .reconnecting else {
            socket.close()
            throw RealtimeSessionError.closed
        }
        establishing = socket
        defer { establishing = nil }
        do {
            try await socket.send(RealtimeClientEvent.sessionUpdate(instructions: instructions, tools: tools, options: options))
            try await Self.awaitSession(on: socket, clock: clock, timeout: options.setupTimeout)
            return socket
        } catch {
            socket.close()
            throw error
        }
    }

    /// Reads until the vendor accepted the session configuration. A vendor
    /// that says nothing for `timeout` seconds counts as a dropped connection.
    private static func awaitSession(on socket: ProviderSocket, clock: any SessionClock, timeout: Double) async throws {
        let timedOut = TimeoutFlag()
        let timeoutError = ProviderError(.network, code: "session_setup_timeout")
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                do {
                    while true {
                        switch RealtimeServerEvent(json: try await socket.receive()) {
                        case .sessionUpdated: return
                        case .error(let error): throw error
                        default: continue
                        }
                    }
                } catch {
                    throw timedOut.isSet ? timeoutError : error
                }
            }
            group.addTask {
                try await clock.sleep(seconds: timeout)
                timedOut.set()
                socket.close()  // ends the read above
                throw timeoutError
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    private func install(_ socket: ProviderSocket) {
        generation += 1
        self.socket = socket
        state = .open
        audioSent = false
        images.removeAll()
        lastFrameAt = nil
        currentResponse = nil
        mutedResponse = nil
        replyText = ""
        let gen = generation
        readTask = Task { await self.read(socket, generation: gen) }
    }

    private func read(_ socket: ProviderSocket, generation gen: Int) async {
        do {
            while !Task.isCancelled {
                let text = try await socket.receive()
                guard gen == generation, state == .open else { return }
                await handle(RealtimeServerEvent(json: text))
            }
        } catch {
            await dropped(error, generation: gen)
        }
    }

    private func dropped(_ error: any Error, generation gen: Int) async {
        guard gen == generation, state == .open else { return }
        socket?.close()
        socket = nil
        if !Self.isRetryable(error) {
            await fail(error)
            return
        }
        state = .reconnecting
        if !replyText.isEmpty { history.add(.assistant(replyText)) }
        replyText = ""
        reconnectTask = Task { await self.reconnect(after: error) }
    }

    private func reconnect(after error: any Error) async {
        var last = error
        for (index, delay) in options.reconnectDelays.enumerated() {
            guard state == .reconnecting else { return }
            feed.yield(.reconnecting(attempt: index + 1))
            await log("live_reconnect", ["attempt": .int(index + 1), "reason": .code(Self.reason(last))])
            do {
                try await clock.sleep(seconds: delay)
            } catch {
                return  // closed meanwhile
            }
            guard state == .reconnecting else { return }
            do {
                let socket = try await establish()
                guard state == .reconnecting else {
                    socket.close()
                    return
                }
                reconnects += 1
                callsInSession = []
                outputsInSession = []
                do {
                    try await restore(on: socket)
                } catch {
                    socket.close()
                    throw error
                }
                guard state == .reconnecting else {
                    socket.close()
                    return
                }
                install(socket)
                feed.yield(.resumed)
                let queued = pending
                pending.removeAll()
                for item in queued { await deliver(item) }
                return
            } catch {
                last = error
                if !Self.isRetryable(error) { break }
            }
        }
        guard state == .reconnecting else { return }
        await fail(last)
    }

    /// Puts the recent conversation back into a fresh session.
    private func restore(on socket: ProviderSocket) async throws {
        // Qwen documents no way to put earlier turns back: the new session
        // starts empty, and calls still running are answered as they end.
        if options.dialect == .qwen { return }
        for entry in history.replay(running: Set(ledger.running.keys)) {
            switch entry {
            case .user(let text): try await socket.send(RealtimeClientEvent.userText(text))
            case .assistant(let text): try await socket.send(RealtimeClientEvent.assistantText(text))
            case .call(let call):
                try await socket.send(RealtimeClientEvent.functionCall(call))
                callsInSession.insert(call.id)
            case .output(let id, let result):
                try await socket.send(RealtimeClientEvent.functionOutput(callID: id, result))
                outputsInSession.insert(id)
            }
        }
    }

    private func fail(_ error: any Error) async {
        guard state != .closed else { return }
        state = .closed
        socket?.close()
        socket = nil
        pending.removeAll()
        await log("live_end", ["reason": .code(Self.reason(error))])
        feed.finish(throwing: ProviderError.wrap(Self.providerError(error)))
    }

    /// Sends now, or keeps it for after the reconnect.
    private func deliver(_ item: Outgoing) async {
        guard state == .open, let socket else {
            if state == .reconnecting { pending.append(item) }
            return
        }
        do {
            switch item {
            case .text(let text):
                try await socket.send(RealtimeClientEvent.userText(text))
                history.add(.user(text))
            case .reply(let call, let result):
                if !callsInSession.contains(call.id) {
                    try await socket.send(RealtimeClientEvent.functionCall(call))
                    callsInSession.insert(call.id)
                }
                // Put back with the conversation after a reconnect already.
                if !outputsInSession.contains(call.id) {
                    try await socket.send(RealtimeClientEvent.functionOutput(callID: call.id, result))
                    outputsInSession.insert(call.id)
                }
            }
            try await socket.send(RealtimeClientEvent.createResponse)
        } catch let refusal as TransportRefusal {
            // Consent withdrawn: the session ends.
            await fail(refusal)
        } catch {
            // The connection dropped under it: send it after the reconnect.
            if state == .open || state == .reconnecting { pending.append(item) }
        }
    }

    // MARK: - Events

    private func handle(_ event: RealtimeServerEvent) async {
        switch event {
        case .responseCreated(let id):
            currentResponse = id
            replyText = ""
        case .audioDelta(let id, let pcm):
            if id != mutedResponse { feed.yield(.audio(pcm)) }
        case .textDelta(let id, let text):
            if id != mutedResponse {
                replyText += text
                feed.yield(.modelTranscript(text))
            }
        case .userTranscriptDelta(let text):
            feed.yield(.userTranscript(text, final: false))
        case .userTranscriptDone(let text):
            history.add(.user(text))
            feed.yield(.userTranscript(text, final: true))
        case .speechStarted:
            // The user talks over the model: stop its voice here at once;
            // the vendor cancels the reply on its side.
            mutedResponse = currentResponse
            feed.yield(.userSpeaking(true))
        case .speechStopped:
            feed.yield(.userSpeaking(false))
        case .functionCall(let call):
            callsInSession.insert(call.id)
            switch ledger.arrive(call) {
            case .new:
                history.add(.call(call))
                feed.yield(.toolCall(call))
            case .running:
                break  // its answer follows when it finishes
            case .answered(let result):
                // Already ran: never run it twice. Answer it again unless
                // this conversation holds the answer already.
                guard let socket, !outputsInSession.contains(call.id) else { return }
                outputsInSession.insert(call.id)
                try? await socket.send(RealtimeClientEvent.functionOutput(callID: call.id, result))
                try? await socket.send(RealtimeClientEvent.createResponse)
            }
        case .responseDone(let id, let status, let usage):
            if status == "cancelled" { feed.yield(.interrupted) }
            if let usage, usage.total > 0 { feed.yield(.usage(usage)) }
            if !replyText.isEmpty { history.add(.assistant(replyText)) }
            replyText = ""
            if currentResponse == id { currentResponse = nil }
            feed.yield(.turnComplete)
        case .error(let error):
            feed.yield(.warning(code: error.code ?? error.kindCode))
        case .sessionCreated, .sessionUpdated, .other, .unreadable:
            break
        }
    }

    // MARK: - Helpers

    private func requireUsable() throws {
        switch state {
        case .closed: throw RealtimeSessionError.closed
        case .idle, .connecting: throw RealtimeSessionError.notConnected
        case .open, .reconnecting: return
        }
    }

    /// A send the transport refused because the consent was withdrawn ends
    /// the session and throws; a dropped connection does not (the read
    /// loop reconnects).
    private func endIfRefused(_ error: any Error) async throws {
        guard let refusal = error as? TransportRefusal else { return }
        if case .consentNeeded = refusal { await fail(refusal) }
        throw refusal
    }

    /// Drops worth reconnecting after: the network, the server closing the
    /// socket, the vendor being busy. Not: refused consent, a missing or
    /// wrong key, a model this key cannot use, a spent quota.
    static func isRetryable(_ error: any Error) -> Bool {
        switch error {
        case is TransportRefusal, is RealtimeSessionError:
            return false
        case let failure as SocketFailure:
            switch failure {
            case .closed: return true
            case .unsupported: return false
            case .handshake(let status, _): return status == 408 || status == 429 || status >= 500
            }
        case let error as ProviderError:
            switch error.kind {
            case .network, .overloaded, .truncated: return true
            case .rateLimited: return true
            default: return false
            }
        case is URLError:
            return true
        default:
            return true
        }
    }

    /// Handshake refusals as provider errors (401 → unauthorized, …).
    static func providerError(_ error: any Error) -> any Error {
        if case .handshake(let status, let headers) = error as? SocketFailure {
            return ProviderError.http(status: status, headers: headers, body: Data())
        }
        if case .closed = error as? SocketFailure { return ProviderError(.network, code: "socket_closed") }
        return error
    }

    static func reason(_ error: any Error) -> String {
        switch providerError(error) {
        case let e as ProviderError: e.kindCode
        case let r as TransportRefusal: r.code
        case is CancellationError: "cancelled"
        case is RealtimeSessionError: "session"
        default: "error"
        }
    }

    private func log(_ kind: String, _ fields: [String: LogValue]) async {
        guard let log = transport.log else { return }
        var fields = fields
        fields["vendor"] = .code(vendor.id)
        await log.event(kind, fields)
    }
}

/// Set once a wait ran out of time.
private final class TimeoutFlag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}
