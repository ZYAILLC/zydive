// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Where the update manifest is and which addresses an update may come
/// from. Every request and every redirect is checked against it.
public struct UpdateFeed: Sendable, Equatable {
    public let manifestURL: URL
    /// Hosts (with `:port` when not the default) that may answer.
    public let allowedHosts: Set<String>
    /// Plain HTTP to 127.0.0.1 or localhost: the local test feed only. The
    /// app always uses `github`, which allows HTTPS and nothing else.
    public let allowsLoopbackHTTP: Bool

    /// GitHub release downloads redirect to these hosts.
    public static let githubHosts: Set<String> = [
        "github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com",
    ]

    /// The real feed: the latest release's `latest.json` on GitHub, over HTTPS.
    public static let github = UpdateFeed(
        manifestURL: Brand.updateManifestURL, allowedHosts: githubHosts, allowsLoopbackHTTP: false)

    init(manifestURL: URL, allowedHosts: Set<String>, allowsLoopbackHTTP: Bool) {
        self.manifestURL = manifestURL
        self.allowedHosts = allowedHosts
        self.allowsLoopbackHTTP = allowsLoopbackHTTP
    }

    /// A feed served by a test server on this Mac (`http://127.0.0.1:<port>`).
    /// Nil for anything that is not a loopback address with a port.
    public static func loopback(_ manifestURL: URL) -> UpdateFeed? {
        guard manifestURL.scheme == "http", let host = manifestURL.host(), isLoopback(host),
            let port = manifestURL.port
        else { return nil }
        return UpdateFeed(manifestURL: manifestURL, allowedHosts: ["\(host):\(port)"], allowsLoopbackHTTP: true)
    }

    /// Whether a request to `url` may be made: HTTPS to an allowed host on
    /// the default port, or (test feed only) plain HTTP to its loopback
    /// host and port. Never with a user name or password in the address.
    public func permits(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased(), url.user == nil,
            url.password == nil
        else { return false }
        switch scheme {
        case "https":
            let netloc = url.port.map { $0 == 443 ? host : "\(host):\($0)" } ?? host
            return allowedHosts.contains(netloc)
        case "http":
            guard allowsLoopbackHTTP, Self.isLoopback(host), let port = url.port else { return false }
            return allowedHosts.contains("\(host):\(port)")
        default:
            return false
        }
    }

    static func isLoopback(_ host: String) -> Bool {
        host == "127.0.0.1" || host == "localhost"
    }
}
