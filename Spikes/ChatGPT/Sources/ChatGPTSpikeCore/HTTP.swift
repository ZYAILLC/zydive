import Foundation

/// Endpoints. Defaults are the production values from the official docs;
/// `--issuer` / `--api-base` point them at the local mock server.
public struct Endpoints: Sendable {
    public var issuer: URL
    public var apiBase: URL
    public static let resource = "https://api.openai.com/v1"

    public init(issuer: URL = URL(string: "https://auth.openai.com")!,
                apiBase: URL = URL(string: "https://api.openai.com/v1")!) {
        self.issuer = issuer
        self.apiBase = apiBase
    }

    /// Only https, or plain http to this machine (for the mock server).
    public static func allowed(_ url: URL) -> Bool {
        if url.scheme == "https" { return true }
        return url.scheme == "http" && ["127.0.0.1", "localhost", "::1", "[::1]"].contains(url.host ?? "")
    }
}

/// Unified error for every provider call: a stable code, a readable message,
/// and the HTTP status, parameter and request id when the server sent them.
public struct SpikeError: Error, CustomStringConvertible, Sendable {
    public var code: String
    public var message: String
    public var httpStatus: Int?
    public var param: String?
    public var requestID: String?

    public init(_ code: String, _ message: String = "", httpStatus: Int? = nil, param: String? = nil, requestID: String? = nil) {
        self.code = code
        self.message = message
        self.httpStatus = httpStatus
        self.param = param
        self.requestID = requestID
    }

    public var description: String {
        var s = "[\(code)]"
        if let h = httpStatus { s += " http=\(h)" }
        if let p = param { s += " param=\(p)" }
        if let r = requestID { s += " request_id=\(r)" }
        if !message.isEmpty { s += " " + Redact.text(message) }
        return s
    }

    /// Maps an HTTP error body (structured `error`, OAuth `error`, or `detail`).
    public static func fromHTTP(status: Int, body: Data, requestID: String?) -> SpikeError {
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if let err = obj?["error"] as? [String: Any] {
            let code = (err["code"] as? String) ?? (err["type"] as? String) ?? "http_\(status)"
            return SpikeError(code, err["message"] as? String ?? "", httpStatus: status, param: err["param"] as? String, requestID: requestID)
        }
        if let code = obj?["error"] as? String { // OAuth style
            return SpikeError(code, obj?["error_description"] as? String ?? "", httpStatus: status, requestID: requestID)
        }
        if let detail = obj?["detail"] as? String { // direct-route admission
            return SpikeError("http_\(status)", detail, httpStatus: status, requestID: requestID)
        }
        let text = String(decoding: body.prefix(300), as: UTF8.self)
        return SpikeError("http_\(status)", text, httpStatus: status, requestID: requestID)
    }
}

public enum Redact {
    /// Removes anything that looks like a bearer token or JWT before display.
    public static func text(_ s: String) -> String {
        var out = s
        let patterns = [#"eyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]*"#, #"(?i)bearer\s+[A-Za-z0-9._\-]+"#,
                        #"(?i)(access|refresh|id)_token[=:]\s*"?[A-Za-z0-9._\-]+"#]
        for p in patterns {
            out = out.replacingOccurrences(of: p, with: "<redacted>", options: .regularExpression)
        }
        return out
    }
}

public enum HTTP {
    /// No URL cache, no cookies; system proxy settings are kept.
    public static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 120
        return URLSession(configuration: c)
    }()

    public static func formBody(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let s = fields.map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: allowed)!)=\(v.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
        return Data(s.utf8)
    }

    public static func postForm(_ url: URL, _ fields: [(String, String)]) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = formBody(fields)
        return try await send(req)
    }

    public static func get(_ url: URL, bearer: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let b = bearer { req.setValue("Bearer \(b)", forHTTPHeaderField: "Authorization") }
        return try await send(req)
    }

    public static func send(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = req.url, Endpoints.allowed(url) else { throw SpikeError("insecure_url", req.url?.absoluteString ?? "") }
        do {
            let (d, r) = try await session.data(for: req)
            guard let h = r as? HTTPURLResponse else { throw SpikeError("network", "no HTTP response") }
            return (d, h)
        } catch let e as SpikeError {
            throw e
        } catch {
            throw SpikeError("network", error.localizedDescription)
        }
    }

    public static func requestID(_ r: HTTPURLResponse) -> String? {
        r.value(forHTTPHeaderField: "x-request-id") ?? r.value(forHTTPHeaderField: "openai-request-id")
    }
}
