import Foundation

/// The base address of a model service, checked and in one normal form.
///
/// Rules (the same for built-in vendors and addresses the user types):
/// - `https`, or plain `http` only for this Mac: exactly `localhost`,
///   `127.0.0.1` or `::1`. Any other name may resolve off this Mac, so it
///   must use https.
/// - A host is required; user names and passwords (`user:pass@host`),
///   queries and fragments are refused, so nothing secret or ambiguous
///   rides along in the address.
///
/// Normal form: lowercase scheme and host, no default port (443 for https,
/// 80 for http), no trailing slash. Two addresses are the same service only
/// when their normal forms are equal; a consent covers exactly one.
public struct ServiceAddress: Hashable, Sendable, CustomStringConvertible {
    public enum Problem: String, Error, Hashable, Sendable {
        case empty
        case notAnAddress = "not_an_address"
        /// Neither https nor http.
        case unsupportedScheme = "unsupported_scheme"
        /// Plain http to a host that is not this Mac.
        case plainHTTPNotLocal = "plain_http_not_local"
        case missingHost = "missing_host"
        case hasCredentials = "has_credentials"
        case hasQueryOrFragment = "has_query_or_fragment"
        case tooLong = "too_long"
    }

    /// `https` or `http`.
    public let scheme: String
    /// Lowercase, without the brackets of an IPv6 literal.
    public let host: String
    /// nil for the scheme's default port.
    public let port: Int?
    /// The percent-encoded path without a trailing slash; empty for the root.
    public let path: String

    /// The hosts plain http is allowed for.
    public static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1"]

    /// Checks `raw` (surrounding white space is ignored).
    public init(_ raw: String) throws(Problem) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw .empty }
        guard text.utf8.count <= 2048 else { throw .tooLong }
        guard let c = URLComponents(string: text), let rawScheme = c.scheme else { throw .notAnAddress }
        let scheme = rawScheme.lowercased()
        guard scheme == "https" || scheme == "http" else { throw .unsupportedScheme }
        guard c.percentEncodedUser == nil, c.percentEncodedPassword == nil else { throw .hasCredentials }
        guard c.percentEncodedQuery == nil, c.percentEncodedFragment == nil else { throw .hasQueryOrFragment }
        var host = (c.percentEncodedHost ?? "").lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty else { throw .missingHost }
        if scheme == "http", !Self.loopbackHosts.contains(host) { throw .plainHTTPNotLocal }
        let defaultPort = scheme == "https" ? 443 : 80
        var path = c.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        self.scheme = scheme
        self.host = host
        self.port = c.port == defaultPort ? nil : c.port
        self.path = path
    }

    /// Checks a URL.
    public init(_ url: URL) throws(Problem) {
        try self.init(url.absoluteString)
    }

    /// True when requests stay on this Mac (a loopback host).
    public var isOnThisMac: Bool { Self.loopbackHosts.contains(host) }

    /// The normal form, for example `https://api.openai.com/v1`.
    public var normalized: String {
        let h = host.contains(":") ? "[\(host)]" : host
        let p = port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(h)\(p)\(path)"
    }

    public var description: String { normalized }

    /// The address as a URL.
    public var url: URL {
        // The parts were read from a valid URL, so the normal form parses.
        URL(string: normalized)!
    }

    /// True when `url` goes to this service: the same scheme, host and port,
    /// and a path at or below this address's path (`/v1` covers `/v1/models`,
    /// never `/v10` or `/v1/../admin`).
    public func contains(_ url: URL) -> Bool {
        guard let other = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let otherScheme = other.scheme?.lowercased(), otherScheme == scheme,
            other.percentEncodedUser == nil, other.percentEncodedPassword == nil
        else { return false }
        var otherHost = (other.percentEncodedHost ?? "").lowercased()
        if otherHost.hasPrefix("["), otherHost.hasSuffix("]") { otherHost = String(otherHost.dropFirst().dropLast()) }
        guard otherHost == host else { return false }
        let defaultPort = scheme == "https" ? 443 : 80
        let otherPort = other.port == defaultPort ? nil : other.port
        guard otherPort == port else { return false }
        let otherPath = other.percentEncodedPath
        let segments = otherPath.split(separator: "/", omittingEmptySubsequences: false)
        // Dot segments and encoded slashes could climb out of the base path
        // on a server that decodes them.
        for segment in segments {
            let decoded = segment.removingPercentEncoding ?? String(segment)
            if decoded == "." || decoded == ".." || decoded.contains("/") || decoded.contains("\\") { return false }
        }
        if path.isEmpty { return true }
        return otherPath == path || otherPath.hasPrefix(path + "/")
    }
}
