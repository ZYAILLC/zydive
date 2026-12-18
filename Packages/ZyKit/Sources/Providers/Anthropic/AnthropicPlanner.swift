// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// How an Anthropic Messages request is built for one model.
public struct AnthropicOptions: Hashable, Sendable {
    /// `max_tokens`, which the protocol requires. Thinking counts against
    /// it on models that always think.
    public var maxTokens: Int
    /// The `anthropic-version` header.
    public var apiVersion: String
    /// Optional top-level fields (the model's lowest thinking setting, for
    /// example `output_config`). They never replace the fields the planner
    /// sets, and they are left out when the model refuses them.
    public var extraFields: [String: JSONValue]
    /// Ask the vendor to finish a declined reply on its fallback model
    /// (`fallbacks: "default"` with its beta header). Also left out when the
    /// model refuses it.
    public var refusalFallback: Bool
    /// Mark the system prompt for the prompt cache.
    public var cacheSystemPrompt: Bool
    public var retry: RetryPolicy
    /// Below the vendor's base address.
    public var path: String
    /// Seconds without any bytes before the request fails.
    public var timeout: TimeInterval

    public init(
        maxTokens: Int, apiVersion: String, extraFields: [String: JSONValue] = [:], refusalFallback: Bool = false,
        cacheSystemPrompt: Bool = true, retry: RetryPolicy = .standard, path: String = "/messages",
        timeout: TimeInterval = 60
    ) {
        self.maxTokens = maxTokens
        self.apiVersion = apiVersion
        self.extraFields = extraFields
        self.refusalFallback = refusalFallback
        self.cacheSystemPrompt = cacheSystemPrompt
        self.retry = retry
        self.path = path
        self.timeout = timeout
    }

    /// The API version Anthropic documents today. Requests on it may not
    /// carry `temperature`, `top_p` or `top_k`.
    public static let currentAPIVersion = "2026-10-21"
    /// The version servers that copy the protocol were built against; used
    /// for every address other than Anthropic's own.
    public static let compatibleAPIVersion = "2023-06-01"
    /// The beta header value that turns on `fallbacks`.
    public static let fallbackBeta = "server-side-fallback-2026-07-01"
    /// Models whose declined replies have a server-side fallback.
    public static let fallbackModels: Set<String> = [
        "claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5",
    ]

    /// The options for `model` at `vendor`: the vendor's lowest thinking
    /// setting for the model, the refusal fallback where Anthropic offers
    /// it, one retry before any text. `listed` is the model as the models
    /// endpoint described it; when it says the model takes no `effort`, the
    /// effort setting is left out.
    public static func apiKey(
        vendor: VendorDescriptor, model: String, listed: AnthropicModel? = nil, maxTokens: Int = 8192
    ) -> AnthropicOptions {
        var extra: [String: JSONValue] = [:]
        if case .object(let fields)? = vendor.thinking.minimum(for: model) { extra = fields }
        if let listed, !listed.supportsLowEffort, case .object(var config)? = extra["output_config"] {
            config["effort"] = nil
            extra["output_config"] = config.isEmpty ? nil : .object(config)
        }
        let official = isAnthropic(vendor)
        return AnthropicOptions(
            maxTokens: maxTokens, apiVersion: official ? currentAPIVersion : compatibleAPIVersion, extraFields: extra,
            refusalFallback: official && fallbackModels.contains(model))
    }

    /// Anthropic's own service, not a server that copies its protocol.
    static func isAnthropic(_ vendor: VendorDescriptor) -> Bool {
        vendor.id == "anthropic" && vendor.region != .custom
    }

    /// Whether the request has fields that can be left out.
    var hasOptionalFields: Bool {
        refusalFallback || extraFields.keys.contains { !Self.ownFields.contains($0) && !samplingFieldsRefused(has: $0) }
    }

    /// Fields only the planner sets.
    static let ownFields: Set<String> = ["model", "max_tokens", "system", "messages", "stream", "fallbacks"]
    /// Sampling fields, refused on the current API version.
    static let samplingFields: Set<String> = ["temperature", "top_p", "top_k"]

    func samplingFieldsRefused(has name: String) -> Bool {
        apiVersion >= Self.currentAPIVersion && Self.samplingFields.contains(name)
    }

    /// Words in a 400 error's message that point at an optional field.
    static let optionalFieldWords = ["thinking", "output_config", "effort", "fallback", "anthropic-beta"]
}

/// A planner that speaks Anthropic Messages (`POST <base>/messages`).
///
/// Each request is the system prompt as one `system` text block marked for
/// the prompt cache, and one user message whose content is the frame as a
/// base64 JPEG `image` block, then the round's context as `text` (images
/// before text, as Anthropic recommends), with `stream: true`. No sampling
/// parameters are sent. Requests go through the provider transport, so
/// consent, address and key checks apply; the reply is read by
/// `StreamingCall`.
///
/// When the vendor answers 400 to a request with optional fields and its
/// message names one of them, the request is sent once more without them
/// (only before any text), and the model is remembered so later requests
/// leave them out.
public struct AnthropicPlanner: Planner, ConnectionPrewarming {
    public let info: ModelInfo
    public let vendor: VendorDescriptor
    public let options: AnthropicOptions
    let transport: ProviderTransport
    let memory: AnthropicFieldMemory
    let warmer: ConnectionWarmer
    let log: AppLog?
    let sleep: @Sendable (Double) async throws -> Void

    public init(
        info: ModelInfo, vendor: VendorDescriptor, transport: ProviderTransport, options: AnthropicOptions,
        memory: AnthropicFieldMemory = AnthropicFieldMemory(), warmer: ConnectionWarmer? = nil, log: AppLog? = nil,
        sleep: @escaping @Sendable (Double) async throws -> Void = StreamingCall<AnthropicEventDecoder>.realSleep
    ) {
        self.info = info
        self.vendor = vendor
        self.transport = transport
        self.options = options
        self.memory = memory
        self.warmer = warmer ?? ConnectionWarmer(transport: transport)
        self.log = log
        self.sleep = sleep
    }

    public func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        let (stream, out) = AsyncThrowingStream<PlanEvent, any Error>.makeStream()
        let task = Task { await run(request, into: out) }
        out.onTermination = { termination in
            if case .cancelled = termination { task.cancel() }
        }
        return stream
    }

    /// Opens the connection ahead of the first request (see `ConnectionWarmer`).
    @discardableResult
    public func prewarm() async -> ConnectionWarmer.Outcome {
        await warmer.warm(vendor)
    }

    public func prewarmConnection() async {
        await prewarm()
    }

    private var memoryKey: String { AnthropicFieldMemory.key(vendor: vendor, model: info.model) }

    private func run(_ request: PlanRequest, into out: AsyncThrowingStream<PlanEvent, any Error>.Continuation) async {
        var optional = options.hasOptionalFields && !memory.refusesOptionalFields(memoryKey)
        while true {
            let call: StreamingCall<AnthropicEventDecoder>
            do {
                call = try makeCall(request, optional: optional)
            } catch {
                out.finish(throwing: ProviderError(.badReply, code: "request_not_encodable"))
                return
            }
            var sawText = false
            do {
                for try await event in call.events() {
                    if case .text = event { sawText = true }
                    out.yield(event)
                }
                out.finish()
                return
            } catch {
                let refined = Self.refine(error)
                if optional, !sawText, !Task.isCancelled, Self.blamesOptionalField(refined) {
                    optional = false
                    memory.rememberRefusal(memoryKey)
                    if let log { await log.event("provider_fields_dropped", ["vendor": .code(vendor.id)]) }
                    continue
                }
                out.finish(throwing: refined)
                return
            }
        }
    }

    private func makeCall(_ request: PlanRequest, optional: Bool) throws -> StreamingCall<AnthropicEventDecoder> {
        let body = try Self.body(for: request, model: info.model, options: options, optional: optional)
        var carries = ConsentCategory.task
        if request.frame == nil { carries.remove(.screenshots) }
        let providerRequest = ProviderRequest(
            method: .post, path: options.path, headers: Self.headers(options: options, optional: optional), body: body,
            carries: carries, timeout: options.timeout)
        return StreamingCall(
            transport: transport, vendor: vendor, request: providerRequest, retry: options.retry, log: log,
            sleep: sleep, makeDecoder: { AnthropicEventDecoder() })
    }

    /// The request headers (the transport adds the key).
    static func headers(options: AnthropicOptions, optional: Bool) -> [String: String] {
        var headers = [
            "Content-Type": "application/json", "Accept": "text/event-stream", "anthropic-version": options.apiVersion,
        ]
        if optional, options.refusalFallback { headers["anthropic-beta"] = AnthropicOptions.fallbackBeta }
        return headers
    }

    /// The JSON body for `request`; without the optional fields unless `optional`.
    static func body(for request: PlanRequest, model: String, options: AnthropicOptions, optional: Bool = true) throws
        -> Data
    {
        var content: [[String: Any]] = []
        if let frame = request.frame {
            content.append([
                "type": "image",
                "source": ["type": "base64", "media_type": "image/jpeg", "data": frame.jpeg.base64EncodedString()],
            ])
        }
        // An empty text block is refused; with an image the text can go.
        if !request.context.isEmpty || content.isEmpty {
            content.append(["type": "text", "text": request.context])
        }
        var body: [String: Any] = [:]
        if optional {
            for (name, value) in options.extraFields where !AnthropicOptions.ownFields.contains(name) {
                if options.samplingFieldsRefused(has: name) { continue }
                body[name] = value.foundationObject
            }
            if options.refusalFallback { body["fallbacks"] = "default" }
        }
        body["model"] = model
        body["max_tokens"] = options.maxTokens
        if !request.instructions.isEmpty {
            var block: [String: Any] = ["type": "text", "text": request.instructions]
            if options.cacheSystemPrompt { block["cache_control"] = ["type": "ephemeral"] }
            body["system"] = [block]
        }
        body["messages"] = [["role": "user", "content": content]]
        body["stream"] = true
        return try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes, .sortedKeys])
    }

    /// Anthropic reports an empty credit balance as a 400 invalid request;
    /// it is a quota problem, not a field the request should leave out.
    static func refine(_ error: any Error) -> any Error {
        guard var failure = error as? ProviderError, case .unsupported = failure.kind,
            ProviderError.mentionsQuota(failure.message)
        else { return error }
        failure.kind = .quotaExceeded
        return failure
    }

    /// A 400 whose parameter or message names an optional field.
    static func blamesOptionalField(_ error: any Error) -> Bool {
        guard let failure = error as? ProviderError, case .unsupported = failure.kind, failure.status == 400 else {
            return false
        }
        let said = [failure.param, failure.message].compactMap { $0?.lowercased() }.joined(separator: " ")
        return AnthropicOptions.optionalFieldWords.contains { said.contains($0) }
    }
}
