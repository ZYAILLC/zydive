// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// How a chat completions request is built for one vendor and model.
public struct ChatCompletionsOptions: Hashable, Sendable {
    public enum ImageEncoding: Hashable, Sendable {
        /// `data:image/jpeg;base64,<…>`: the usual form.
        case dataURI
        /// The base64 text alone, for a vendor whose documentation says so.
        case bareBase64
    }

    /// `max_tokens`; nil leaves it out.
    public var maxTokens: Int?
    /// `temperature`; nil leaves it out.
    public var temperature: Double?
    /// Sends `stream_options: {"include_usage": true}`.
    public var includeUsage: Bool
    /// More top-level fields: the vendor's lowest thinking setting for the
    /// model. They never replace the fields the planner sets.
    public var extraFields: [String: JSONValue]
    public var imageEncoding: ImageEncoding
    public var retry: RetryPolicy
    /// Below the vendor's base address.
    public var path: String
    /// Seconds without any bytes before the request fails.
    public var timeout: TimeInterval

    public init(
        maxTokens: Int? = 2048, temperature: Double? = 0.2, includeUsage: Bool = true,
        extraFields: [String: JSONValue] = [:], imageEncoding: ImageEncoding = .dataURI, retry: RetryPolicy = .standard,
        path: String = "/chat/completions", timeout: TimeInterval = 60
    ) {
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.includeUsage = includeUsage
        self.extraFields = extraFields
        self.imageEncoding = imageEncoding
        self.retry = retry
        self.path = path
        self.timeout = timeout
    }

    /// The options for `model` at `vendor`: the vendor's lowest thinking
    /// setting for that model, a token cap, `temperature` 0.2, usage in the
    /// stream, one retry before any text. Images go as data URIs unless the
    /// vendor entry says its base64 must go without the prefix.
    public static func forVendor(_ vendor: VendorDescriptor, model: String, maxTokens: Int? = 2048)
        -> ChatCompletionsOptions
    {
        var extra: [String: JSONValue] = [:]
        if case .object(let fields)? = vendor.thinking.minimum(for: model) { extra = fields }
        return ChatCompletionsOptions(
            maxTokens: maxTokens, extraFields: extra,
            imageEncoding: vendor.limits.dataURIPrefix == false ? .bareBase64 : .dataURI)
    }

    /// Fields only the planner sets; a request without one of them is not a
    /// chat completions request, so they are never dropped.
    static let requiredFields: Set<String> = ["model", "messages", "stream"]
}

/// A planner that speaks OpenAI-compatible chat completions
/// (`POST <base>/chat/completions`): OpenRouter, Mistral, Qwen, Doubao,
/// Zhipu, Kimi, DeepSeek, MiniMax, Ollama, LM Studio and custom servers.
///
/// Each request is a `system` message with the system prompt and one `user`
/// message whose content is the frame as an `image_url` part (a data URI),
/// then the round's context as a `text` part, with `stream: true`. A round
/// without a frame sends the context as plain text and does not declare
/// screenshots. The optional fields are `max_tokens`, `temperature`,
/// `stream_options.include_usage` and the vendor's thinking fields.
///
/// When the server answers 400 (or 422) and names one of the optional
/// fields, in the error's `param` or its message, that field is dropped and
/// the request is sent once more, before any text has arrived; the field
/// is remembered on this Mac for this vendor, address and model, so later
/// requests leave it out from the start. A 400 that names no optional
/// field is not retried.
///
/// Requests go through the provider transport, so consent, address and key
/// checks apply; the reply is read by `StreamingCall`.
public struct ChatCompletionsPlanner: Planner, ConnectionPrewarming {
    public let info: ModelInfo
    public let vendor: VendorDescriptor
    public let options: ChatCompletionsOptions
    let transport: ProviderTransport
    let memory: any RefusedFieldMemory
    let warmer: ConnectionWarmer
    let log: AppLog?
    let sleep: @Sendable (Double) async throws -> Void

    public init(
        info: ModelInfo, vendor: VendorDescriptor, transport: ProviderTransport, options: ChatCompletionsOptions,
        memory: any RefusedFieldMemory, warmer: ConnectionWarmer? = nil, log: AppLog? = nil,
        sleep: @escaping @Sendable (Double) async throws -> Void = StreamingCall<ChatCompletionsEventDecoder>.realSleep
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

    var memoryKey: RefusedFieldKey { RefusedFieldKey(vendor: vendor, model: info.model) }

    public func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        let (stream, out) = AsyncThrowingStream<PlanEvent, any Error>.makeStream()
        let task = Task { await run(request, into: out) }
        out.onTermination = { termination in
            if case .cancelled = termination { task.cancel() }
        }
        return stream
    }

    /// Sends the request, and once more without a refused optional field.
    private func run(_ request: PlanRequest, into out: AsyncThrowingStream<PlanEvent, any Error>.Continuation) async {
        let key = memoryKey
        var omitted = memory.refusedFields(for: key)
        var droppedOnce = false
        while true {
            let body: [String: Any]
            let data: Data
            do {
                body = Self.body(for: request, model: info.model, options: options, omitting: omitted)
                data = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes, .sortedKeys])
            } catch {
                out.finish(throwing: ProviderError(.badReply, code: "request_not_encodable"))
                return
            }
            var sawText = false
            do {
                for try await event in call(data, carriesFrame: request.frame != nil).events() {
                    if case .text = event { sawText = true }
                    out.yield(event)
                }
                // A cancelled consumer ends the inner stream without an error.
                if Task.isCancelled { out.finish(throwing: CancellationError()) } else { out.finish() }
                return
            } catch {
                if !sawText, !Task.isCancelled, let failure = error as? ProviderError {
                    let refused = Self.refusedOptionalFields(failure, in: body)
                    if !refused.isEmpty {
                        // Remembered even when not sent again, so the next
                        // request leaves it out from the start.
                        memory.remember(refused, for: key)
                        await record(refused, retrying: !droppedOnce)
                        if !droppedOnce {
                            droppedOnce = true
                            omitted.formUnion(refused)
                            continue
                        }
                    }
                }
                out.finish(throwing: error)
                return
            }
        }
    }

    private func call(_ body: Data, carriesFrame: Bool) -> StreamingCall<ChatCompletionsEventDecoder> {
        var carries = ConsentCategory.task
        if !carriesFrame { carries.remove(.screenshots) }
        let providerRequest = ProviderRequest(
            method: .post, path: options.path,
            headers: ["Content-Type": "application/json", "Accept": "text/event-stream"], body: body, carries: carries,
            timeout: options.timeout)
        return StreamingCall(
            transport: transport, vendor: vendor, request: providerRequest, retry: options.retry, log: log, sleep: sleep,
            makeDecoder: { ChatCompletionsEventDecoder() })
    }

    private func record(_ fields: Set<String>, retrying: Bool) async {
        guard let log else { return }
        for field in fields.sorted() {
            await log.event(
                "provider_field_refused",
                [
                    "vendor": .code(vendor.id), "model": .code(info.model), "field": .code(field),
                    "retry": .bool(retrying),
                ])
        }
    }

    /// Opens the connection ahead of the first request (see `ConnectionWarmer`).
    @discardableResult
    public func prewarm() async -> ConnectionWarmer.Outcome {
        await warmer.warm(vendor)
    }

    public func prewarmConnection() async {
        await prewarm()
    }

    // MARK: the body

    /// The JSON body for `request`, without the optional fields in `omitting`.
    static func body(
        for request: PlanRequest, model: String, options: ChatCompletionsOptions, omitting: Set<String> = []
    ) -> [String: Any] {
        let user: Any
        if let frame = request.frame {
            let base64 = frame.jpeg.base64EncodedString()
            let url = options.imageEncoding == .dataURI ? "data:image/jpeg;base64," + base64 : base64
            user = [
                ["type": "image_url", "image_url": ["url": url]],
                ["type": "text", "text": request.context],
            ]
        } else {
            user = request.context
        }
        var body: [String: Any] = [:]
        for (name, value) in options.extraFields where !ChatCompletionsOptions.requiredFields.contains(name) {
            body[name] = value.foundationObject
        }
        if let cap = options.maxTokens { body["max_tokens"] = cap }
        if let temperature = options.temperature { body["temperature"] = temperature }
        if options.includeUsage { body["stream_options"] = ["include_usage": true] }
        for name in omitting where !ChatCompletionsOptions.requiredFields.contains(name) { body[name] = nil }
        body["model"] = model
        body["messages"] = [
            ["role": "system", "content": request.instructions],
            ["role": "user", "content": user],
        ]
        body["stream"] = true
        return body
    }

    // MARK: refused fields

    /// The optional fields of `body` that `error` says the server refused:
    /// for a 400 or 422 classified as unsupported, the field its `param`
    /// names (`stream_options.include_usage` names `stream_options`), else
    /// every optional field its message names as a whole word. Empty when
    /// it names none (then the request is not sent again).
    static func refusedOptionalFields(_ error: ProviderError, in body: [String: Any]) -> Set<String> {
        guard case .unsupported(let param) = error.kind, let status = error.status, status == 400 || status == 422
        else { return [] }
        let optional = Set(body.keys).subtracting(ChatCompletionsOptions.requiredFields)
        guard !optional.isEmpty else { return [] }
        for raw in [param, error.param].compactMap({ $0 }) {
            for word in words(in: raw) where optional.contains(word) { return [word] }
        }
        guard let message = error.message else { return [] }
        return optional.intersection(words(in: message))
    }

    /// The identifier-like words of `text` (letters, digits, `_`).
    static func words(in text: String) -> [String] {
        text.split { !($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_")) }.map(String.init)
    }
}
