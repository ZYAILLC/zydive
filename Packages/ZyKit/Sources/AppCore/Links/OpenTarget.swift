// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What `open "name"` may open: an app, a plain folder, a web link or a mail
/// draft. Nothing else: no files, no `file:` links, no other URL schemes
/// (they would hand the name to whatever app claims the scheme), and no
/// links with a user name or password in them.
///
/// Pure: the file system is injected, so tests need no real apps. Paths
/// resolve only to existing plain folders (never a file, a package or a
/// program); names resolve to a well-known home folder ("downloads",
/// "desktop") or to `<name>.app` in the usual application folders,
/// case-insensitively. Nothing here launches anything.
public enum OpenTarget: Equatable, Sendable {
    case folder(path: String)
    case app(path: String)
    /// An http(s) link, or a mailto draft (never sent on its own).
    case link(URL)

    public enum LinkError: String, Error, Sendable {
        case scheme = "open_scheme_refused"
        case invalid = "open_invalid_url"

        /// Fixed English feedback for the model.
        public var feedback: String {
            switch self {
            case .scheme: LinkCheck.refused
            case .invalid: LinkCheck.invalid
            }
        }
    }

    /// Longest name `open` takes (Unicode scalars).
    public static let maxName = 200

    /// The link `name` names, nil when it has no URL scheme (an app or folder
    /// name). A name with a scheme never falls through to an app lookup: a
    /// refused scheme or a malformed link throws.
    ///
    /// Both readings must accept the link: the grammar's (Python's
    /// `urllib.parse`, as the parity data checks it) and Foundation's, which
    /// is what actually opens it.
    public static func linkURL(_ name: String) throws(LinkError) -> URL? {
        let text = Py.strip(name.scalars)
        guard hasScheme(text) else { return nil }
        if let error = LinkCheck.error(text) { throw error == LinkCheck.refused ? .scheme : .invalid }
        let string = text.string
        let scheme = Py.lower(Array(text.prefix { $0 != ":" })).string
        guard text.count <= maxName, !text.contains("\\"), let decoded = string.removingPercentEncoding,
            decoded.rangeOfCharacter(from: .controlCharacters) == nil,
            let url = URL(string: string, encodingInvalidCharacters: false),
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.user == nil, parts.password == nil, url.scheme?.lowercased() == scheme
        else { throw .invalid }
        if scheme == "mailto" {
            guard parts.host == nil, parts.fragment == nil,
                parts.percentEncodedPath.range(of: #"^[^@/:,;?&%]+@[\w.-]+$"#, options: .regularExpression) != nil,
                (parts.queryItems ?? []).allSatisfy({
                    ["subject", "body"].contains($0.name.lowercased()) && $0.value != nil
                })
            else { throw .invalid }
        } else {
            guard let host = parts.percentEncodedHost, !host.isEmpty, !host.contains("%"),
                parts.port.map({ (1...65535).contains($0) }) ?? true
            else { throw .invalid }
        }
        return url
    }

    /// `^[a-zA-Z][a-zA-Z0-9+.-]*:`: the name starts with a URL scheme.
    static func hasScheme(_ s: Scalars) -> Bool {
        guard let f = s.first, Py.isASCIIAlpha(f) else { return false }
        for c in s.dropFirst() {
            if c == ":" { return true }
            if !(Py.isASCIIAlpha(c) || Py.isASCIIDigit(c) || c == "+" || c == "." || c == "-") { return false }
        }
        return false
    }

    /// Spoken folder names -> path under the home folder ("" = home itself),
    /// or an absolute path.
    public static let folders: [String: String] = [
        "home": "", "home folder": "", "desktop": "Desktop", "documents": "Documents", "downloads": "Downloads",
        "pictures": "Pictures", "music": "Music", "movies": "Movies", "public": "Public",
        "applications": "/Applications",
    ]

    public static func appDirectories(home: String) -> [String] {
        [
            "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
            home + "/Applications",
        ]
    }

    /// An app or plain folder by name or path (no links).
    /// - Parameters:
    ///   - isFolder: true when `path` is an existing plain folder (not a package).
    ///   - list: the entry names of a directory.
    public static func resolve(
        _ name: String, home: String, isFolder: (String) -> Bool, list: (String) -> [String]
    ) -> OpenTarget? {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !n.contains("\0"), n.unicodeScalars.count <= maxName else { return nil }
        if n.hasPrefix("/") || n == "~" || n.hasPrefix("~/") {
            let raw = n.hasPrefix("~") ? home + n.dropFirst() : n
            let path = (raw as NSString).standardizingPath
            return isFolder(path) ? .folder(path: path) : nil
        }
        let low = n.lowercased()
        if let sub = folders[low] {
            let path = sub.hasPrefix("/") ? sub : sub.isEmpty ? home : home + "/" + sub
            if isFolder(path) { return .folder(path: path) }
        }
        guard !n.contains("/") else { return nil }
        let want = low.hasSuffix(".app") ? low : low + ".app"
        for dir in appDirectories(home: home) {
            if let hit = list(dir).first(where: { $0.lowercased() == want }) { return .app(path: dir + "/" + hit) }
        }
        return nil
    }

    /// What `open "name"` opens: a link when the name has a URL scheme
    /// (throws for refused or malformed links), else an app or folder; nil
    /// when nothing matches.
    public static func classify(
        _ name: String, home: String, isFolder: (String) -> Bool, list: (String) -> [String]
    ) throws(LinkError) -> OpenTarget? {
        if let url = try linkURL(name) { return .link(url) }
        return resolve(name, home: home, isFolder: isFolder, list: list)
    }
}
