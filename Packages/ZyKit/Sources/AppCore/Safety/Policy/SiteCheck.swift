import Foundation

/// The new-site check: a model must not carry information out through a web
/// address. An address is questioned when its site is neither in the user's
/// own words nor already opened in this task, and when an opened site's
/// address carries a long query (over 100 characters). The safety gate puts
/// the question to its judge, which is told the address and the user's own
/// words; the user is asked when the judge finds it risky or does not
/// answer, and always when there is no judge. Applies to `open` links and
/// to Return in a browser's address bar. `mailto` drafts are never sent on
/// their own and pass.
public enum SiteCheck {
    /// Longest query (with the fragment) an address may carry without asking.
    public static let maxQuery = 100

    /// Second-level labels used under country domains (`example.co.uk`,
    /// `example.com.cn`): the site is then the last three labels.
    static let secondLevel: Set<String> = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go"]

    /// The site of a host: lowercased, without a trailing dot or `www.`,
    /// cut to the registrable part (`news.bbc.co.uk` -> `bbc.co.uk`). An IP
    /// address is its own site.
    public static func site(ofHost host: String) -> String {
        var h = host.lowercased()
        while h.hasSuffix(".") { h.removeLast() }
        if h.hasPrefix("[") || h.allSatisfy({ $0.isNumber || $0 == "." }) { return h }
        var labels = h.split(separator: ".", omittingEmptySubsequences: true).map(String.init)
        if labels.first == "www" { labels.removeFirst() }
        guard labels.count > 2 else { return labels.joined(separator: ".") }
        let n = labels.count
        let keep = labels[n - 1].count == 2 && secondLevel.contains(labels[n - 2]) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    public static func site(of url: URL) -> String? {
        guard let host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        return site(ofHost: host)
    }

    /// Characters in the query and fragment.
    static func queryLength(_ url: URL) -> Int {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return Int.max }
        return (parts.percentEncodedQuery?.count ?? 0) + (parts.percentEncodedFragment?.count ?? 0)
    }

    /// Whether the user's own words name the site: its registrable name
    /// (`bilibili.com`) or the full host appears in them as a whole name. A
    /// site the model inferred ("open Bilibili" -> bilibili.com) is not named
    /// and asks once, showing the full host.
    static func named(_ site: String, host: String, in userText: String) -> Bool {
        let text = userText.lowercased()
        return [site, host.lowercased()].contains { name in
            // As a whole name: "notbilibili.com" does not name bilibili.com.
            // Only ASCII letters and digits glue to a host name: Chinese text
            // written right against it ("打开bilibili.com") still names it.
            let pattern = #"(?<![A-Za-z0-9_-])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![A-Za-z0-9_-])"#
            return text.range(of: pattern, options: .regularExpression) != nil
        }
    }

    /// An address that is a site's front page and nothing else: http(s),
    /// no user name or password, no path, query or fragment. It carries
    /// nothing but the site's name, so nothing can leave through it.
    public static func isBare(_ address: String?) -> Bool {
        guard let address, let parts = URLComponents(string: address), let scheme = parts.scheme?.lowercased(),
            scheme == "http" || scheme == "https", let host = parts.host, !host.isEmpty
        else { return false }
        return parts.user == nil && parts.password == nil && (parts.path.isEmpty || parts.path == "/")
            && parts.query == nil && parts.fragment == nil
    }

    public enum Result: Hashable, Sendable {
        /// Fine to open.
        case pass
        /// Ask: the site is new to this task.
        case newSite(host: String)
        /// Ask: the address carries a long query.
        case longQuery(host: String)
        /// Ask: the address could not be read.
        case unreadable
    }

    /// The check for an http(s) address. `visited`: sites opened in this task.
    public static func check(_ url: URL, userText: String, visited: Set<String>) -> Result {
        let scheme = url.scheme?.lowercased()
        if scheme == "mailto" { return .pass }
        guard scheme == "http" || scheme == "https", let host = url.host(percentEncoded: false), let site = site(of: url)
        else { return .unreadable }
        let known = visited.contains(site) || named(site, host: host, in: userText)
        guard known else { return .newSite(host: host.lowercased()) }
        // Not followed from a link on a page: the model wrote the address.
        if queryLength(url) > maxQuery { return .longQuery(host: host.lowercased()) }
        return .pass
    }

    /// What an address bar holds: an address (with or without a scheme), a
    /// search, or nothing readable.
    public enum AddressBarValue: Hashable, Sendable {
        case address(URL)
        case search(String)
        case unreadable
    }

    /// Reads an address bar's value the way a browser would: text with a
    /// scheme, or one word with a dot in it (`example.com/path`), is an
    /// address; other text is a search.
    public static func addressBarValue(_ value: String?) -> AddressBarValue {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return .unreadable }
        if raw.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*://"#, options: .regularExpression) != nil
            || raw.lowercased().hasPrefix("mailto:")
        {
            return URL(string: raw).map(AddressBarValue.address) ?? .unreadable
        }
        let oneWord = !raw.contains(where: \.isWhitespace)
        let hostPart = raw.split(separator: "/", maxSplits: 1).first.map(String.init) ?? raw
        if oneWord, hostPart.contains("."), !hostPart.hasPrefix("."), !hostPart.hasSuffix(".") {
            return URL(string: "https://" + raw).map(AddressBarValue.address) ?? .unreadable
        }
        if oneWord, hostPart.hasPrefix("localhost") {
            return URL(string: "http://" + raw).map(AddressBarValue.address) ?? .unreadable
        }
        return .search(raw)
    }

    /// The check for Return in an address bar. A search passes unless it is
    /// long enough to carry data out.
    public static func checkAddressBar(_ value: String?, userText: String, visited: Set<String>) -> Result {
        switch addressBarValue(value) {
        case .unreadable: return .unreadable
        case .address(let url): return check(url, userText: userText, visited: visited)
        case .search(let text): return text.count > maxQuery ? .longQuery(host: "") : .pass
        }
    }
}
