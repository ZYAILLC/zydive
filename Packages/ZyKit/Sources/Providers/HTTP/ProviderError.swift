// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// Why a model request failed, the same for every protocol.
///
/// It keeps what helps a user or a support request: the HTTP status, the
/// vendor's error code and parameter, and the request id. The vendor's own
/// message is kept only scrubbed of anything that looks like a key or token
/// and cut short (`SecretScrubber`), so the error can be shown and logged.
public struct ProviderError: Error, Hashable, Sendable, CustomStringConvertible {
    public enum Kind: Hashable, Sendable {
        /// The key or sign-in is not accepted.
        case unauthorized
        /// Access is refused; `region` is true when the vendor says the
        /// country or region is not supported.
        case forbidden(region: Bool)
        /// The plan's, key's or app's usage limit is reached. Not retried.
        case quotaExceeded
        /// Too many requests; `retryAfter` in seconds when the vendor said.
        case rateLimited(retryAfter: Double?)
        /// The model does not exist or this key cannot use it.
        case modelUnavailable
        /// The request holds something this vendor or model does not take;
        /// `param` names the field when the vendor said which.
        case unsupported(param: String?)
        /// The vendor is overloaded or had an internal error.
        case overloaded
        /// The connection failed, timed out or dropped before the reply began.
        case network
        /// The reply is not what the protocol says (no events, bad JSON, an
        /// unexpected status).
        case badReply
        /// The reply stopped before the protocol's completion event.
        case truncated
        /// The model declined to answer.
        case refused
    }

    public var kind: Kind
    /// HTTP status, when the error came with one.
    public var status: Int?
    /// The vendor's error code (`invalid_api_key`, `insufficient_quota`, ...), when it gave one.
    public var code: String?
    /// The request field the vendor objected to, when it named one.
    public var param: String?
    /// The vendor's request id (`x-request-id`, `request-id`), for support.
    public var requestID: String?
    /// The vendor's message, scrubbed and at most 200 characters.
    public var message: String?

    public init(
        _ kind: Kind, status: Int? = nil, code: String? = nil, param: String? = nil, requestID: String? = nil,
        message: String? = nil
    ) {
        self.kind = kind
        self.status = status
        self.code = code.map { SecretScrubber.scrub($0, limit: 80) }
        self.param = param.map { SecretScrubber.scrub($0, limit: 80) }
        self.requestID = requestID.map { SecretScrubber.scrub($0, limit: 120) }
        self.message = message.map { SecretScrubber.scrub($0) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A short name of the kind, for logs and tests.
    public var kindCode: String {
        switch kind {
        case .unauthorized: "unauthorized"
        case .forbidden(let region): region ? "forbidden_region" : "forbidden"
        case .quotaExceeded: "quota_exceeded"
        case .rateLimited: "rate_limited"
        case .modelUnavailable: "model_unavailable"
        case .unsupported: "unsupported"
        case .overloaded: "overloaded"
        case .network: "network"
        case .badReply: "bad_reply"
        case .truncated: "truncated"
        case .refused: "refused"
        }
    }

    /// Whether sending the same request again may work: a dropped or
    /// failed connection, an overloaded vendor, a short rate limit.
    public var isTransient: Bool {
        switch kind {
        case .network, .overloaded, .truncated, .rateLimited: true
        default: false
        }
    }

    /// Already scrubbed: safe to show and log.
    public var description: String {
        var parts = [kindCode]
        if let status { parts.append("HTTP \(status)") }
        if let code { parts.append(code) }
        if let param { parts.append("param \(param)") }
        if let requestID { parts.append("request \(requestID)") }
        var out = parts.joined(separator: ", ")
        if let message { out += ": " + message }
        return out
    }
}

extension ProviderError: PlannerFailureReporting {
    public var plannerFailure: PlannerFailure {
        switch kind {
        case .quotaExceeded: .quota
        case .unauthorized, .forbidden, .modelUnavailable, .unsupported, .refused: .fatal
        case .rateLimited, .overloaded, .network, .badReply, .truncated: .network
        }
    }
}

/// A request the transport refused (no consent, no key, a bad path) cannot
/// work by sending it again: the task stops and says why.
extension TransportRefusal: PlannerFailureReporting {
    public var plannerFailure: PlannerFailure { .fatal }
}

// MARK: classification

extension ProviderError {
    /// Header names (lowercased) that carry a request id.
    static let requestIDHeaders = ["x-request-id", "request-id", "x-amzn-requestid", "x-goog-request-id", "cf-ray"]

    /// The request id among `headers` (names lowercased), if any.
    public static func requestID(in headers: [String: String]) -> String? {
        for name in requestIDHeaders {
            if let value = headers[name], !value.isEmpty { return value }
        }
        return nil
    }

    /// An HTTP error answer: status, headers (names lowercased) and the
    /// start of its body.
    public static func http(status: Int, headers: [String: String], body: Data) -> ProviderError {
        let detail = ErrorDetail(json: body)
        let requestID = requestID(in: headers)
        var kind = kindFor(code: detail.code, type: detail.type, message: detail.message) ?? kindFor(status: status, detail: detail)
        if case .rateLimited = kind { kind = .rateLimited(retryAfter: retryAfter(headers)) }
        if case .unsupported(nil) = kind, let param = detail.param { kind = .unsupported(param: param) }
        let message = detail.message ?? (detail.isJSON ? nil : String(decoding: body.prefix(400), as: UTF8.self))
        return ProviderError(
            kind, status: status, code: detail.code ?? detail.type, param: detail.param, requestID: requestID,
            message: message)
    }

    /// An error reported inside the stream (`error` events, failed
    /// responses). `fallback` is the kind when the code says nothing.
    public static func streamed(_ object: [String: Any], fallback: Kind = .badReply, requestID: String? = nil)
        -> ProviderError
    {
        let detail = ErrorDetail(object: object)
        var kind = kindFor(code: detail.code, type: detail.type, message: detail.message) ?? fallback
        if case .unsupported(nil) = kind, let param = detail.param { kind = .unsupported(param: param) }
        return ProviderError(
            kind, status: nil, code: detail.code ?? detail.type, param: detail.param, requestID: requestID,
            message: detail.message)
    }

    /// Any error that ended a request: passes `ProviderError` and
    /// `TransportRefusal` through, turns URL errors into `.network`.
    /// Cancellation is not a provider error and is returned as is.
    public static func wrap(_ error: any Error) -> any Error {
        switch error {
        case is ProviderError, is TransportRefusal, is CancellationError:
            return error
        case let url as URLError:
            if url.code == .cancelled { return CancellationError() }
            return ProviderError(.network, code: "url_\(-url.code.rawValue)")
        default:
            return ProviderError(.network)
        }
    }

    /// The kind a vendor error code or type names, if it names one.
    static func kindFor(code: String?, type: String?, message: String?) -> Kind? {
        for raw in [code, type].compactMap({ $0?.lowercased() }) {
            switch raw {
            case "insufficient_quota", "quota_exceeded", "billing_hard_limit_reached", "billing_not_active",
                "subscription_sharing_usage_limit_exceeded", "usage_limit_reached", "credit_balance_too_low",
                "resource_exhausted_quota":
                return .quotaExceeded
            case "invalid_api_key", "invalid_authentication", "authentication_error", "unauthenticated",
                "invalid_token", "token_expired", "permission_denied_key":
                return .unauthorized
            case "unsupported_country_region_territory", "unsupported_country", "unsupported_region",
                "country_not_supported", "region_not_supported":
                return .forbidden(region: true)
            case "permission_error", "permission_denied", "forbidden":
                return .forbidden(region: mentionsRegion(message))
            case "model_not_found", "model_not_available", "not_found_error", "model_not_supported":
                return .modelUnavailable
            case "rate_limit_exceeded", "rate_limit_error", "too_many_requests":
                return .rateLimited(retryAfter: nil)
            case "unsupported_parameter", "unsupported_value", "unknown_parameter", "invalid_parameter",
                "subscription_sharing_unsupported_capability":
                return .unsupported(param: nil)
            case "server_error", "overloaded_error", "overloaded", "service_unavailable", "internal_error",
                "api_error", "server_is_overloaded", "unavailable":
                return .overloaded
            case "content_filter", "refusal", "content_policy_violation":
                return .refused
            default:
                if raw.hasPrefix("billing_") || raw.hasSuffix("_quota_exceeded") { return .quotaExceeded }
                continue
            }
        }
        return nil
    }

    static func kindFor(status: Int, detail: ErrorDetail) -> Kind {
        switch status {
        case 401: return .unauthorized
        case 402: return .quotaExceeded
        case 403: return .forbidden(region: mentionsRegion(detail.message))
        case 404: return .modelUnavailable
        case 408: return .network
        case 413: return .unsupported(param: detail.param)
        case 400, 415, 422: return .unsupported(param: detail.param)
        case 429:
            return mentionsQuota(detail.message) ? .quotaExceeded : .rateLimited(retryAfter: nil)
        case 500, 502, 503, 504, 520...529: return .overloaded
        default: return .badReply
        }
    }

    static func mentionsRegion(_ message: String?) -> Bool {
        guard let m = message?.lowercased() else { return false }
        return ["country", "region", "territory", "location is not supported"].contains { m.contains($0) }
    }

    static func mentionsQuota(_ message: String?) -> Bool {
        guard let m = message?.lowercased() else { return false }
        return ["quota", "billing", "credit balance", "usage limit"].contains { m.contains($0) }
    }

    /// `Retry-After` (seconds; an HTTP date is ignored) or `retry-after-ms`.
    static func retryAfter(_ headers: [String: String]) -> Double? {
        if let ms = headers["retry-after-ms"].flatMap(Double.init), ms.isFinite, ms >= 0 { return ms / 1000 }
        if let s = headers["retry-after"].flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }), s.isFinite,
            s >= 0
        {
            return s
        }
        return nil
    }
}

/// The fields of a vendor's error body, whatever its shape:
/// `{"error":{"code","type","message","param"}}`, `{"error":"text"}`,
/// `[{"error":{...}}]` (Gemini), `{"type":"error","error":{...}}`
/// (Anthropic), `{"code","message"}`, `{"detail":"..."}`.
struct ErrorDetail {
    var code: String?
    var type: String?
    var message: String?
    var param: String?
    var isJSON = false

    init() {}

    init(json body: Data) {
        let any = try? JSONSerialization.jsonObject(with: body.prefix(64 * 1024))
        if let list = any as? [Any], let first = list.first as? [String: Any] {
            self.init(object: first)
        } else if let object = any as? [String: Any] {
            self.init(object: object)
        } else {
            self.init()
            isJSON = any != nil
        }
    }

    init(object: [String: Any]) {
        var err: [String: Any] = object
        if let inner = object["error"] as? [String: Any] {
            err = inner
        } else if let text = object["error"] as? String {
            message = text
        } else if let response = object["response"] as? [String: Any] {
            if let inner = response["error"] as? [String: Any] {
                err = inner
            } else if let details = response["incomplete_details"] as? [String: Any] {
                err = details
            }
        }
        code = Self.text(err["code"]) ?? Self.text(err["status"]) ?? Self.text(err["reason"])
        type = Self.text(err["type"]).flatMap { $0 == "error" ? nil : $0 }
        message = message ?? Self.text(err["message"]) ?? Self.text(object["detail"]) ?? Self.text(err["detail"])
        param = Self.text(err["param"])
        isJSON = true
    }

    private static func text(_ value: Any?) -> String? {
        switch value {
        case let s as String: return s.isEmpty ? nil : s
        case let n as NSNumber: return n.stringValue
        case let d as [String: Any]: return text(d["message"]) ?? text(d["msg"])
        default: return nil
        }
    }
}
