import AppCore
import Foundation

/// A request an adapter wants to send to its vendor. It names a path below
/// the vendor's base address, never a full address, and never carries the
/// key: the transport adds both.
public struct ProviderRequest: Sendable, CustomStringConvertible {
    public enum Method: String, Sendable {
        case get = "GET"
        case post = "POST"
    }

    public var method: Method
    /// Below the vendor's base address, starting with `/`; may carry a query.
    public var path: String
    /// Extra headers (content type, API version). Auth and cookie headers
    /// are refused: only the transport sets them.
    public var headers: [String: String]
    public var body: Data?
    /// The kinds of user content in the body. Empty for requests without
    /// any (checking a key, listing models).
    public var carries: Set<ConsentCategory>
    public var timeout: TimeInterval

    public init(
        method: Method = .post, path: String, headers: [String: String] = [:], body: Data? = nil,
        carries: Set<ConsentCategory>, timeout: TimeInterval = 60
    ) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
        self.carries = carries
        self.timeout = timeout
    }

    /// The method only: the path and body can hold user content.
    public var description: String { "ProviderRequest(\(method.rawValue))" }
}

/// A request the transport has cleared: consent checked, address checked,
/// key added. Only `ProviderTransport` can make one (the initializer is
/// private to its file), and a `NetworkWire` sends nothing else, so no
/// request reaches the network without passing the checks.
public struct ClearedRequest: Sendable, CustomStringConvertible {
    public let urlRequest: URLRequest
    public let vendor: String

    fileprivate init(urlRequest: URLRequest, vendor: String) {
        self.urlRequest = urlRequest
        self.vendor = vendor
    }

    /// Without the address or headers (they can hold the key).
    public var description: String { "ClearedRequest(\(vendor))" }
}

/// A response as it arrives: status and headers first, then the body in
/// pieces. Ending the body stream (or cancelling the task reading it)
/// closes the connection.
public struct WireResponse: Sendable {
    public let status: Int
    /// Header names lowercased.
    public let headers: [String: String]
    public let body: AsyncThrowingStream<Data, any Error>

    public init(status: Int, headers: [String: String], body: AsyncThrowingStream<Data, any Error>) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// Sends cleared requests. `URLSessionWire` in the app; recording fakes in tests.
public protocol NetworkWire: Sendable {
    func open(_ request: ClearedRequest) async throws -> WireResponse
    /// Opens a WebSocket (realtime sessions). Wires that only speak HTTP
    /// keep the default, which refuses.
    func openSocket(_ request: ClearedRequest) async throws -> any SocketConnection
}

/// Why the transport did not send a request. Carries codes only.
public enum TransportRefusal: Error, Hashable, Sendable, CustomStringConvertible {
    /// The user has not agreed (or not to these kinds of content, or not
    /// under the current notice). Ask with `ConsentNeed`, then try again.
    case consentNeeded(vendor: String, ConsentNeed)
    /// The custom-vendor template has no address.
    case noAddress
    /// The path is not below the vendor's base address.
    case pathNotAllowed
    /// The adapter tried to set a header only the transport may set.
    case headerNotAllowed(String)
    /// The body holds an image but the request did not declare screenshots.
    case undeclaredImage
    /// The vendor needs a key and none is saved.
    case missingKey

    public var description: String {
        switch self {
        case .consentNeeded(let vendor, let need): "consent needed for \(vendor) (\(need.reason.rawValue))"
        case .noAddress: "no address"
        case .pathNotAllowed: "path not allowed"
        case .headerNotAllowed(let name): "header not allowed: \(name)"
        case .undeclaredImage: "image in a request that does not declare screenshots"
        case .missingKey: "missing key"
        }
    }

    /// A short code for the log.
    var code: String {
        switch self {
        case .consentNeeded: "consent_needed"
        case .noAddress: "no_address"
        case .pathNotAllowed: "path_not_allowed"
        case .headerNotAllowed: "header_not_allowed"
        case .undeclaredImage: "undeclared_image"
        case .missingKey: "missing_key"
        }
    }
}

/// The one way requests leave for a model vendor. Every adapter sends
/// through it; nothing else in this module opens a connection (a source
/// check in the tests keeps it that way).
///
/// Before each request it checks, in order: the vendor has an address;
/// the path stays below it; the adapter set no auth or cookie header; a
/// body with an image declares screenshots; the user agreed to this vendor,
/// at this address, for every kind of content the request carries, under
/// the current notice. Only then does it read the key and add it, check the
/// consent once more (it may have been withdrawn meanwhile), and hand the
/// request to the wire. A refused request never reaches the wire.
public struct ProviderTransport: Sendable {
    public let consents: any ConsentChecking
    public let credentials: any CredentialSource
    public let wire: any NetworkWire
    public let log: AppLog?
    private let clock: @Sendable () -> Double

    public init(
        consents: any ConsentChecking, credentials: any CredentialSource, wire: any NetworkWire, log: AppLog? = nil,
        clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.consents = consents
        self.credentials = credentials
        self.wire = wire
        self.log = log
        self.clock = clock
    }

    /// Header names only the transport sets (lowercased).
    static let reservedHeaders: Set<String> = [
        "authorization", "proxy-authorization", "x-api-key", "x-goog-api-key", "api-key", "cookie", "host",
    ]

    /// Sends `request` to `vendor` once every check passes; throws
    /// `TransportRefusal` otherwise, or the wire's error.
    public func send(_ request: ProviderRequest, to vendor: VendorDescriptor) async throws -> WireResponse {
        let start = clock()
        do {
            let cleared = try await clear(request, for: vendor)
            let response = try await wire.open(cleared)
            await record(vendor, outcome: "sent", status: response.status, start: start)
            return response
        } catch let refusal as TransportRefusal {
            await record(vendor, outcome: "refused", reason: refusal.code, start: start)
            throw refusal
        } catch {
            await record(vendor, outcome: "failed", reason: (error as? URLError).map { "url_\(-$0.code.rawValue)" } ?? "error", start: start)
            throw error
        }
    }

    /// Opens a WebSocket to `vendor` (realtime sessions) after the same
    /// checks as `send`: the request must be a GET below the vendor's base
    /// address, and the user must have agreed to every kind of content the
    /// session will carry. The address goes from https to wss (http to ws
    /// for this Mac) only after the checks. The returned socket checks the
    /// consent again before every message it sends.
    public func openSocket(_ request: ProviderRequest, to vendor: VendorDescriptor) async throws -> ProviderSocket {
        let start = clock()
        do {
            guard request.method == .get, request.body == nil else { throw TransportRefusal.pathNotAllowed }
            let cleared = try await clear(request, for: vendor)
            guard let base = vendor.baseURL, let url = cleared.urlRequest.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            else { throw TransportRefusal.pathNotAllowed }
            parts.scheme = parts.scheme == "http" ? "ws" : "wss"
            var upgraded = cleared.urlRequest
            upgraded.url = parts.url
            let connection = try await wire.openSocket(ClearedRequest(urlRequest: upgraded, vendor: vendor.id))
            await record(vendor, outcome: "socket_open", start: start)
            return ProviderSocket(
                vendor: vendor.id, connection: connection, consents: consents,
                scope: ConsentScope(vendor: vendor.id, address: base, categories: request.carries))
        } catch let refusal as TransportRefusal {
            await record(vendor, outcome: "refused", reason: refusal.code, start: start)
            throw refusal
        } catch let failure as SocketFailure {
            var status: Int?
            if case .handshake(let s, _) = failure { status = s }
            await record(vendor, outcome: "failed", status: status, reason: "socket", start: start)
            throw failure
        } catch {
            await record(vendor, outcome: "failed", reason: (error as? URLError).map { "url_\(-$0.code.rawValue)" } ?? "error", start: start)
            throw error
        }
    }

    private func clear(_ request: ProviderRequest, for vendor: VendorDescriptor) async throws -> ClearedRequest {
        guard let base = vendor.baseURL else { throw TransportRefusal.noAddress }
        guard RequestPath.isAllowed(request.path), let url = URL(string: base.normalized + request.path),
            base.contains(url)
        else { throw TransportRefusal.pathNotAllowed }
        for (name, value) in request.headers {
            let lower = name.lowercased()
            guard !Self.reservedHeaders.contains(lower), Self.isHeaderText(name), Self.isHeaderText(value) else {
                throw TransportRefusal.headerNotAllowed(Self.reservedHeaders.contains(lower) ? lower : "invalid")
            }
        }
        if let body = request.body, !request.carries.contains(.screenshots), ImageSniffer.containsImage(body) {
            throw TransportRefusal.undeclaredImage
        }
        let scope = ConsentScope(vendor: vendor.id, address: base, categories: request.carries)
        try requireConsent(scope)

        var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpShouldHandleCookies = false
        urlRequest.httpBody = request.body
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        if vendor.auth.scheme != .none {
            if let secret = try await credentials.credential(for: vendor.id) {
                switch vendor.auth.scheme {
                case .bearer:
                    urlRequest.setValue("Bearer " + secret.unprotectedValue, forHTTPHeaderField: "Authorization")
                case .xAPIKey:
                    urlRequest.setValue(secret.unprotectedValue, forHTTPHeaderField: "x-api-key")
                case .xGoogAPIKey:
                    urlRequest.setValue(secret.unprotectedValue, forHTTPHeaderField: "x-goog-api-key")
                case .none:
                    break
                }
            } else if vendor.auth.required {
                throw TransportRefusal.missingKey
            }
        }
        // Reading the key may have waited; the user may have withdrawn the
        // consent meanwhile.
        try requireConsent(scope)
        return ClearedRequest(urlRequest: urlRequest, vendor: vendor.id)
    }

    private func requireConsent(_ scope: ConsentScope) throws {
        if case .needed(let need) = consents.check(scope) {
            throw TransportRefusal.consentNeeded(vendor: scope.vendor, need)
        }
    }

    /// Printable ASCII and tabs only: no line breaks that could add headers.
    private static func isHeaderText(_ text: String) -> Bool {
        text.utf8.allSatisfy { ($0 >= 0x20 && $0 < 0x7F) || $0 == 0x09 }
    }

    private func record(_ vendor: VendorDescriptor, outcome: String, status: Int? = nil, reason: String? = nil, start: Double) async {
        guard let log else { return }
        var fields: [String: LogValue] = [
            "vendor": .code(vendor.id), "outcome": .code(outcome), "ms": .ms(clock() - start),
        ]
        if vendor.region == .custom { fields["custom"] = .bool(true) }
        if let status { fields["status"] = .int(status) }
        if let reason { fields["reason"] = .code(reason) }
        await log.event("provider_request", fields)
    }
}

/// Finds images in a request body: data URIs and base64 JPEG, PNG, GIF or
/// WebP data starting a JSON string or following a comma (JSON escapes
/// slashes or not), and raw image bytes, so an adapter cannot send a
/// screenshot under a request that declares none.
enum ImageSniffer {
    static let markers: [[UInt8]] = {
        var out = ["data:image/", "data:image\\/"]
        for start in ["/9j/", "\\/9j\\/", "iVBORw0KGgo", "R0lGOD", "UklGR"] {
            out.append("\"" + start)
            out.append("," + start)
        }
        return out.map { Array($0.utf8) }
    }()
    /// Raw image file headers, in case a body carries bytes, not base64.
    static let rawMagic: [[UInt8]] = [[0xFF, 0xD8, 0xFF], [0x89, 0x50, 0x4E, 0x47]]

    static func containsImage(_ body: Data) -> Bool {
        let bytes = [UInt8](body)
        if rawMagic.contains(where: { bytes.starts(with: $0) }) { return true }
        return markers.contains { marker in contains(bytes, marker) }
    }

    private static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard let first = needle.first, haystack.count >= needle.count else { return false }
        var i = 0
        let last = haystack.count - needle.count
        while i <= last {
            if haystack[i] == first && haystack[i..<(i + needle.count)].elementsEqual(needle) { return true }
            i += 1
        }
        return false
    }
}
