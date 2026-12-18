import AppCore
import Foundation

/// Gemini's error bodies, classified.
///
/// Gemini answers with `{"error":{"code":400,"message":"...","status":
/// "INVALID_ARGUMENT","details":[...]}}` (in a list without `alt=sse`). The
/// generic classifier reads the numeric `code` and the HTTP status only,
/// which gets several Gemini cases wrong: a bad key is a 400
/// (`API_KEY_INVALID` in the details), an unsupported country is a 400
/// `FAILED_PRECONDITION`, and every 429 mentions "quota" even when it is a
/// per-minute rate limit that passes in seconds. This reads the gRPC
/// `status`, the `ErrorInfo` reason, `BadRequest` field violations,
/// `QuotaFailure` quota ids and `RetryInfo` delays as well.
enum GeminiErrors {
    /// The most of an error body that is read.
    static let bodyLimit = 64 * 1024

    /// An HTTP error answer. Bodies that are not Gemini's error shape (a
    /// proxy's page, another JSON) go to the generic classifier.
    static func http(status: Int, headers: [String: String], body: Data) -> ProviderError {
        let any = try? JSONSerialization.jsonObject(with: body.prefix(bodyLimit))
        let object = (any as? [String: Any]) ?? ((any as? [Any])?.first as? [String: Any])
        guard let object, let error = object["error"] as? [String: Any], error["status"] is String else {
            return ProviderError.http(status: status, headers: headers, body: body)
        }
        return classify(error, httpStatus: status, reportedStatus: status, headers: headers)
    }

    /// An error reported inside the stream: `{"error":{...}}` as an event.
    static func streamed(_ object: [String: Any]) -> ProviderError {
        guard let error = object["error"] as? [String: Any] else {
            return ProviderError.streamed(object, fallback: .badReply)
        }
        let status = (error["code"] as? NSNumber)?.intValue
        return classify(error, httpStatus: status, reportedStatus: nil, headers: [:])
    }

    /// Classifies the inner `error` object.
    ///
    /// `httpStatus` is the answer's status (or the body's `code` for an
    /// error inside the stream); `reportedStatus` is what goes into the
    /// error's `status` (nil for errors inside a 200 stream).
    static func classify(
        _ error: [String: Any], httpStatus: Int?, reportedStatus: Int?, headers: [String: String]
    ) -> ProviderError {
        let grpc = (error["status"] as? String)?.uppercased()
        let message = error["message"] as? String
        let details = (error["details"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
        let reasons = details.compactMap { $0["reason"] as? String }
        let fields = details.flatMap { detail in
            ((detail["fieldViolations"] as? [Any]) ?? []).compactMap { ($0 as? [String: Any])?["field"] as? String }
        }
        let quotaIDs = details.flatMap { detail in
            ((detail["violations"] as? [Any]) ?? []).compactMap { violation -> String? in
                guard let v = violation as? [String: Any] else { return nil }
                return (v["quotaId"] as? String) ?? (v["quotaMetric"] as? String)
            }
        }
        let retryDelay = details.lazy.compactMap { ($0["retryDelay"] as? String).flatMap(Self.seconds) }.first
        let param = fields.first ?? (mentions(message, ["thinking"]) ? "generationConfig.thinkingConfig" : nil)

        let kind = kindFor(
            grpc: grpc, httpStatus: httpStatus, reasons: reasons, quotaIDs: quotaIDs, message: message,
            retryAfter: retryDelay ?? ProviderError.retryAfter(headers), param: param)
        return ProviderError(
            kind, status: reportedStatus, code: reasons.first ?? grpc ?? httpStatus.map(String.init), param: param,
            requestID: ProviderError.requestID(in: headers), message: message)
    }

    static func kindFor(
        grpc: String?, httpStatus: Int?, reasons: [String], quotaIDs: [String], message: String?,
        retryAfter: Double?, param: String?
    ) -> ProviderError.Kind {
        if reasons.contains(where: { $0.uppercased().hasPrefix("API_KEY") }) { return .unauthorized }
        let region = mentions(message, ["country", "region", "territory", "location is not supported"])
        switch grpc {
        case "UNAUTHENTICATED":
            return .unauthorized
        case "PERMISSION_DENIED":
            // A blocked or leaked key needs a new key, like a wrong one.
            if mentions(message, ["api key"]) { return .unauthorized }
            return .forbidden(region: region)
        case "FAILED_PRECONDITION":
            // The free tier is not offered in the user's country and billing is off.
            if region { return .forbidden(region: true) }
            if mentions(message, ["billing", "prepay", "credit"]) { return .quotaExceeded }
            return .unsupported(param: param)
        case "INVALID_ARGUMENT", "OUT_OF_RANGE":
            if region { return .forbidden(region: true) }
            return .unsupported(param: param)
        case "NOT_FOUND":
            return .modelUnavailable
        case "RESOURCE_EXHAUSTED":
            return resourceExhausted(httpStatus: httpStatus, quotaIDs: quotaIDs, message: message, retryAfter: retryAfter)
        case "ABORTED", "INTERNAL", "UNAVAILABLE", "UNKNOWN", "DATA_LOSS":
            return .overloaded
        case "CANCELLED", "DEADLINE_EXCEEDED":
            return .network
        case "UNIMPLEMENTED":
            return .unsupported(param: param)
        default:
            switch httpStatus {
            case 401: return .unauthorized
            case 402: return .quotaExceeded
            case 403: return .forbidden(region: region)
            case 404: return .modelUnavailable
            case 429: return resourceExhausted(httpStatus: 429, quotaIDs: quotaIDs, message: message, retryAfter: retryAfter)
            case 400, 413, 415, 422: return .unsupported(param: param)
            case 500, 502, 503, 504: return .overloaded
            default: return .badReply
            }
        }
    }

    /// A spent prepaid balance (402), a daily or spend quota, or a limit of
    /// zero (the free tier does not cover the model) are `.quotaExceeded`:
    /// waiting a few seconds does not help. Per-minute request and token
    /// limits are `.rateLimited` with the delay Gemini suggests.
    ///
    /// Every Gemini 429 says "You exceeded your current quota, please check
    /// your plan and billing details", so those words decide nothing; the
    /// `QuotaFailure` quota ids do, and the message only when they are missing.
    static func resourceExhausted(httpStatus: Int?, quotaIDs: [String], message: String?, retryAfter: Double?)
        -> ProviderError.Kind
    {
        if httpStatus == 402 { return .quotaExceeded }
        if mentions(message, ["limit: 0", "prepay", "credit balance", "credits are depleted"]) { return .quotaExceeded }
        let long = quotaIDs.contains { id in
            let lower = id.lowercased()
            return lower.contains("perday") || lower.contains("daily") || lower.contains("spend")
        }
        if long { return .quotaExceeded }
        if quotaIDs.isEmpty, mentions(message, ["per day", "daily", "spend"]) { return .quotaExceeded }
        return .rateLimited(retryAfter: retryAfter)
    }

    /// `RetryInfo.retryDelay` (`"17s"`, `"0.5s"`) in seconds.
    static func seconds(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix("s"), let value = Double(trimmed.dropLast()), value.isFinite, value >= 0 else {
            return nil
        }
        return value
    }

    static func mentions(_ message: String?, _ words: [String]) -> Bool {
        guard let lower = message?.lowercased() else { return false }
        return words.contains { lower.contains($0) }
    }
}

/// Classifies Gemini's HTTP error answers before the streaming call sees
/// them: an answer outside 2xx is read (at most 64 KB) and thrown as the
/// classified `ProviderError`; every other answer passes through unchanged.
///
/// It wraps the wire, not the transport, so every request still passes the
/// transport's checks first. The transport then records such an answer as
/// a failed request rather than one sent with a status; the streaming
/// call's own `provider_error` entry carries the status and code.
struct GeminiErrorWire: NetworkWire {
    let inner: any NetworkWire

    func open(_ request: ClearedRequest) async throws -> WireResponse {
        let response = try await inner.open(request)
        guard !(200..<300).contains(response.status) else { return response }
        var body = Data()
        for try await chunk in response.body {
            body.append(chunk.prefix(GeminiErrors.bodyLimit - body.count))
            if body.count >= GeminiErrors.bodyLimit { break }
        }
        throw GeminiErrors.http(status: response.status, headers: response.headers, body: body)
    }
}
