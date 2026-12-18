// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation
import Synchronization

/// How a Gemini request is built.
public struct GeminiOptions: Hashable, Sendable {
    /// `generationConfig.maxOutputTokens`. Gemini counts thinking tokens
    /// against it, so it is set higher than for protocols that do not.
    public var maxOutputTokens: Int?
    /// `generationConfig.temperature`; nil leaves the model's default
    /// (Gemini 3 and later ask for their default, and 3.6 and later ignore it).
    public var temperature: Double?
    /// `generationConfig.thinkingConfig`; nil sends none.
    public var thinkingConfig: [String: JSONValue]?
    /// Whether a 400 answer to a request with `thinkingConfig` is sent once
    /// more without it (some models refuse a setting the rules expect them
    /// to take). Only before any text, as every retry.
    public var retryWithoutThinking: Bool
    public var retry: RetryPolicy
    /// Seconds without any bytes before the request fails.
    public var timeout: TimeInterval

    public init(
        maxOutputTokens: Int?, temperature: Double?, thinkingConfig: [String: JSONValue]?,
        retryWithoutThinking: Bool = true, retry: RetryPolicy, timeout: TimeInterval = 60
    ) {
        self.maxOutputTokens = maxOutputTokens
        self.temperature = temperature
        self.thinkingConfig = thinkingConfig
        self.retryWithoutThinking = retryWithoutThinking
        self.retry = retry
        self.timeout = timeout
    }

    /// The API-key route for `model`: its lowest thinking setting
    /// (`GeminiThinking`; for names it does not recognise, the vendor
    /// table's `generationConfig.thinkingConfig`), temperature 0.2 on 2.x
    /// models only, a token cap, one retry before any text.
    public static func apiKey(vendor: VendorDescriptor, model: String, maxOutputTokens: Int? = 4096) -> GeminiOptions {
        let bare = GeminiModelName.bare(model)
        let thinking: [String: JSONValue]?
        switch GeminiThinking.lowest(for: bare) {
        case .unknown:
            if case .object(let fields)? = vendor.thinking.minimum(for: bare),
                case .object(let generation)? = fields["generationConfig"],
                case .object(let config)? = generation["thinkingConfig"]
            {
                thinking = config
            } else {
                thinking = nil
            }
        case let known:
            thinking = known.thinkingConfig
        }
        let major = GeminiThinking.version(of: bare.lowercased())?.major
        return GeminiOptions(
            maxOutputTokens: maxOutputTokens, temperature: major == 2 ? 0.2 : nil, thinkingConfig: thinking,
            retry: .standard)
    }
}

/// A planner that speaks Gemini (`POST <base>/models/<model>:streamGenerateContent?alt=sse`).
///
/// Each request is the system prompt as `systemInstruction` and one user
/// turn: the frame as `inlineData` (`image/jpeg`, base64) first, which the
/// vendor recommends for a single image, then the round's context as text.
/// Gemini answers with points on a 0–1000 grid whatever the prompt says, so
/// the model's coordinate space is always `norm1000`. Requests go through
/// the provider transport (consent, address and key checks; the key goes in
/// `x-goog-api-key`, never in the address); the reply is read by
/// `StreamingCall`.
public struct GeminiPlanner: Planner, ConnectionPrewarming {
    public let info: ModelInfo
    public let vendor: VendorDescriptor
    public let options: GeminiOptions
    let transport: ProviderTransport
    let warmer: ConnectionWarmer
    let log: AppLog?
    let sleep: @Sendable (Double) async throws -> Void
    let fallback: ThinkingFallback

    /// `info.coordinates` is replaced by `norm1000`.
    public init(
        info: ModelInfo, vendor: VendorDescriptor, transport: ProviderTransport, options: GeminiOptions,
        warmer: ConnectionWarmer? = nil, log: AppLog? = nil,
        sleep: @escaping @Sendable (Double) async throws -> Void = StreamingCall<GeminiEventDecoder>.realSleep
    ) {
        self.info = ModelInfo(
            vendor: info.vendor, model: GeminiModelName.bare(info.model), displayName: info.displayName,
            seesImages: info.seesImages, coordinates: .norm1000)
        self.vendor = vendor
        self.options = options
        self.warmer = warmer ?? ConnectionWarmer(transport: transport)
        // Gemini's error answers are classified at the wire, below the
        // transport's checks (see `GeminiErrorWire`).
        self.transport = ProviderTransport(
            consents: transport.consents, credentials: transport.credentials,
            wire: GeminiErrorWire(inner: transport.wire), log: transport.log)
        self.log = log
        self.sleep = sleep
        self.fallback = ThinkingFallback()
    }

    public var path: String { "/models/\(info.model):streamGenerateContent?alt=sse" }

    public func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        guard GeminiModelName.isSafe(info.model) else {
            return AsyncThrowingStream { $0.finish(throwing: ProviderError(.modelUnavailable, code: "model_name_not_allowed")) }
        }
        let thinking = fallback.dropsThinking(for: info.model) ? nil : options.thinkingConfig
        let (stream, out) = AsyncThrowingStream<PlanEvent, any Error>.makeStream()
        let task = Task { await run(request, thinking: thinking, into: out) }
        out.onTermination = { termination in
            if case .cancelled = termination { task.cancel() }
        }
        return stream
    }

    /// One call; when it fails with a 400 before any text and carried a
    /// thinking setting, one more without it (and without a further
    /// automatic retry, so a round sends at most two requests). A model that
    /// then answers is remembered and gets no thinking setting from then on.
    private func run(
        _ request: PlanRequest, thinking: [String: JSONValue]?, into out: AsyncThrowingStream<PlanEvent, any Error>.Continuation
    ) async {
        var thinking = thinking
        var dropped = false
        while true {
            let events: AsyncThrowingStream<PlanEvent, any Error>
            do {
                // The request without thinking is itself the one retry: it is not retried again.
                events = try call(request, thinking: thinking, retry: dropped ? .never : options.retry)
            } catch {
                out.finish(throwing: ProviderError(.badReply, code: "request_not_encodable"))
                return
            }
            var sawText = false
            do {
                for try await event in events {
                    if case .text(let text) = event, !text.isEmpty {
                        sawText = true
                        if dropped, !text.allSatisfy(\.isWhitespace) { fallback.remember(info.model) }
                    }
                    out.yield(event)
                }
                if Task.isCancelled {
                    out.finish(throwing: CancellationError())
                } else {
                    out.finish()
                }
                return
            } catch {
                if Task.isCancelled || error is CancellationError {
                    out.finish(throwing: CancellationError())
                    return
                }
                if !sawText, !dropped, thinking != nil, options.retryWithoutThinking,
                    let failure = error as? ProviderError, failure.status == 400, case .unsupported = failure.kind
                {
                    dropped = true
                    thinking = nil
                    await record(failure)
                    continue
                }
                out.finish(throwing: error)
                return
            }
        }
    }

    private func call(_ request: PlanRequest, thinking: [String: JSONValue]?, retry: RetryPolicy) throws
        -> AsyncThrowingStream<PlanEvent, any Error>
    {
        let body = try Self.body(for: request, options: options, thinking: thinking)
        var carries = ConsentCategory.task
        if request.frame == nil { carries.remove(.screenshots) }
        let providerRequest = ProviderRequest(
            method: .post, path: path,
            headers: ["Content-Type": "application/json", "Accept": "text/event-stream"], body: body, carries: carries,
            timeout: options.timeout)
        return StreamingCall(
            transport: transport, vendor: vendor, request: providerRequest, retry: retry, log: log, sleep: sleep,
            makeDecoder: { GeminiEventDecoder() }
        ).events()
    }

    /// Opens the connection ahead of the first request (see `ConnectionWarmer`).
    @discardableResult
    public func prewarm() async -> ConnectionWarmer.Outcome {
        await warmer.warm(vendor)
    }

    public func prewarmConnection() async {
        await prewarm()
    }

    /// The JSON body for `request`, with `thinking` as the thinking setting.
    static func body(for request: PlanRequest, options: GeminiOptions, thinking: [String: JSONValue]?) throws -> Data {
        var parts: [[String: Any]] = []
        if let frame = request.frame {
            parts.append(["inlineData": ["mimeType": "image/jpeg", "data": frame.jpeg.base64EncodedString()]])
        }
        parts.append(["text": request.context])
        var generation: [String: Any] = ["candidateCount": 1]
        if let cap = options.maxOutputTokens { generation["maxOutputTokens"] = cap }
        if let temperature = options.temperature { generation["temperature"] = temperature }
        if let thinking, !thinking.isEmpty {
            generation["thinkingConfig"] = JSONValue.object(thinking).foundationObject
        }
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": request.instructions]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": generation,
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes, .sortedKeys])
    }

    private func record(_ failure: ProviderError) async {
        guard let log else { return }
        var fields: [String: LogValue] = [
            "vendor": .code(vendor.id), "model": .code(info.model), "error": .code(failure.kindCode),
        ]
        if let code = failure.code { fields["code"] = .code(code) }
        await log.event("provider_thinking_dropped", fields)
    }
}

/// Models that refused their thinking setting and answered without it,
/// for the life of the planner.
final class ThinkingFallback: Sendable {
    private let models = Mutex<Set<String>>([])

    func remember(_ model: String) { models.withLock { _ = $0.insert(model) } }
    func dropsThinking(for model: String) -> Bool { models.withLock { $0.contains(model) } }
}
