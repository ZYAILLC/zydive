// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// How a Responses request is built for one route.
public struct ResponsesOptions: Hashable, Sendable {
    public enum Route: Hashable, Sendable {
        /// An API key (OpenAI, xAI, a compatible server).
        case apiKey
        /// The ChatGPT plan: stricter about which fields it takes.
        case chatGPTPlan
    }

    public var route: Route
    /// `max_output_tokens`; sent on the API-key route only.
    public var maxOutputTokens: Int?
    /// More top-level fields (the vendor's lowest thinking setting, for
    /// example `reasoning`). They never replace the fields the planner
    /// sets, and on the ChatGPT plan route the fields it refuses are dropped.
    public var extraFields: [String: JSONValue]
    public var retry: RetryPolicy
    /// The frame's `detail` ("original" keeps the pixels as sent, which
    /// OpenAI recommends where coordinates matter); nil sends none.
    public var imageDetail: String?
    /// Below the vendor's base address.
    public var path: String
    /// Seconds without any bytes before the request fails.
    public var timeout: TimeInterval

    public init(
        route: Route, maxOutputTokens: Int?, extraFields: [String: JSONValue] = [:], retry: RetryPolicy,
        path: String = "/responses", timeout: TimeInterval = 60
    ) {
        self.route = route
        self.maxOutputTokens = maxOutputTokens
        self.extraFields = extraFields
        self.retry = retry
        self.path = path
        self.timeout = timeout
    }

    /// The API-key route for `model` at `vendor`: the vendor's lowest
    /// thinking setting, a token cap, one retry before any text.
    public static func apiKey(vendor: VendorDescriptor, model: String, maxOutputTokens: Int? = 2048) -> ResponsesOptions {
        var extra: [String: JSONValue] = [:]
        if case .object(let fields)? = vendor.thinking.minimum(for: model) { extra = fields }
        return ResponsesOptions(route: .apiKey, maxOutputTokens: maxOutputTokens, extraFields: extra, retry: .standard)
    }

    /// The ChatGPT plan route: no token cap, no automatic retry (its usage
    /// errors are handled by the sign-in code, not by sending again).
    public static func chatGPTPlan(extraFields: [String: JSONValue] = [:]) -> ResponsesOptions {
        ResponsesOptions(route: .chatGPTPlan, maxOutputTokens: nil, extraFields: extraFields, retry: .never)
    }

    /// Fields the ChatGPT plan route refuses.
    public static let refusedOnChatGPTPlan: Set<String> = [
        "max_output_tokens", "temperature", "top_p", "user", "metadata", "previous_response_id", "truncation",
        "prompt", "background", "conversation", "safety_identifier", "max_tool_calls", "moderation", "multi_agent",
        "prompt_cache_retention", "top_logprobs",
    ]

    /// Fields only the planner sets.
    static let ownFields: Set<String> = ["model", "instructions", "input", "stream", "store", "max_output_tokens"]
}

/// A planner that speaks OpenAI Responses (`POST <base>/responses`).
///
/// Each request is the system prompt as `instructions` and one user message
/// whose content is the round's context as `input_text`, then the frame as
/// `input_image` (a `data:image/jpeg;base64,` URI), with `stream: true` and
/// `store: false`. Requests go through the provider transport, so consent,
/// address and key checks apply; the reply is read by `StreamingCall`.
public struct ResponsesPlanner: Planner, ConnectionPrewarming {
    public let info: ModelInfo
    public let vendor: VendorDescriptor
    public let options: ResponsesOptions
    let transport: ProviderTransport
    let warmer: ConnectionWarmer
    let log: AppLog?
    let sleep: @Sendable (Double) async throws -> Void

    public init(
        info: ModelInfo, vendor: VendorDescriptor, transport: ProviderTransport, options: ResponsesOptions,
        warmer: ConnectionWarmer? = nil, log: AppLog? = nil,
        sleep: @escaping @Sendable (Double) async throws -> Void = StreamingCall<ResponsesEventDecoder>.realSleep
    ) {
        self.info = info
        self.vendor = vendor
        self.transport = transport
        self.options = options
        self.warmer = warmer ?? ConnectionWarmer(transport: transport)
        self.log = log
        self.sleep = sleep
    }

    public func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        let body: Data
        do {
            body = try Self.body(for: request, model: info.model, options: options)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: ProviderError(.badReply, code: "request_not_encodable")) }
        }
        var carries = ConsentCategory.task
        if request.frame == nil { carries.remove(.screenshots) }
        let providerRequest = ProviderRequest(
            method: .post, path: options.path,
            headers: ["Content-Type": "application/json", "Accept": "text/event-stream"], body: body, carries: carries,
            timeout: options.timeout)
        return StreamingCall(
            transport: transport, vendor: vendor, request: providerRequest, retry: options.retry, log: log, sleep: sleep,
            makeDecoder: { ResponsesEventDecoder() }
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

    /// The JSON body for `request`.
    static func body(for request: PlanRequest, model: String, options: ResponsesOptions) throws -> Data {
        var content: [[String: Any]] = [["type": "input_text", "text": request.context]]
        if let frame = request.frame {
            var image: [String: Any] = [
                "type": "input_image", "image_url": "data:image/jpeg;base64," + frame.jpeg.base64EncodedString(),
            ]
            if let detail = options.imageDetail { image["detail"] = detail }
            content.append(image)
        }
        var body: [String: Any] = [:]
        for (name, value) in options.extraFields where !ResponsesOptions.ownFields.contains(name) {
            if options.route == .chatGPTPlan, ResponsesOptions.refusedOnChatGPTPlan.contains(name) { continue }
            body[name] = value.foundationObject
        }
        body["model"] = model
        body["instructions"] = request.instructions
        body["input"] = [["type": "message", "role": "user", "content": content]]
        body["stream"] = true
        body["store"] = false
        if options.route == .apiKey, let cap = options.maxOutputTokens { body["max_output_tokens"] = cap }
        return try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes, .sortedKeys])
    }
}

extension JSONValue {
    /// The value as `JSONSerialization` objects.
    var foundationObject: Any {
        switch self {
        case .null: NSNull()
        case .bool(let b): b
        case .number(let n): n.rounded() == n && abs(n) < 1e15 ? Int(n) as Any : n as Any
        case .string(let s): s
        case .array(let a): a.map(\.foundationObject)
        case .object(let o): o.mapValues(\.foundationObject)
        }
    }
}
