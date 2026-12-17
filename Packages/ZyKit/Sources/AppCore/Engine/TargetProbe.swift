// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What an element looks like when it is read again just before acting.
public enum ElementRecheck: Sendable {
    /// Could not be read (no accessibility, timeout): no verdict.
    case unknown
    /// The element is gone.
    case gone
    /// The element as it is now, in the table's pixel space.
    case found(UIElementInfo)
    /// Still there, but no longer what the table listed (it moved, was
    /// renamed, or another element took its place); the reason is for logs
    /// and the model. Used when the reader cannot give the element's new
    /// place in the table's pixel space.
    case changed(String)
}

/// Live facts about the target app that the runner reads just before a line
/// runs. The Mac implementation reads accessibility and the window list;
/// tests use a fake. Every method may answer "unknown" (the defaults), and
/// the runner then decides as if it had no information.
public protocol TargetProbe: Sendable {
    /// The app in front now.
    func frontApp() async -> AppRef?
    /// Brings the app forward. True when it reads back as frontmost.
    func activate(_ app: AppExpectation) async -> Bool
    /// The app that `open "target"` opens or brings forward (for a link, the
    /// default browser); nil when unknown.
    func appForOpen(_ target: String) async -> AppRef?
    /// The running process of an app, with its start time.
    func process(for app: AppRef) async -> TargetProcess?
    /// The element with keyboard focus.
    func focus() async -> FocusInfo?
    /// macOS secure keyboard input is on.
    func secureInput() async -> Bool
    /// The element under a point of the frame (screenshot pixels).
    func element(atX x: Int, y: Int, frame: Frame) async -> PointHit?
    /// The element of the table read again.
    func reread(_ element: UIElementInfo, in table: ElementTable) async -> ElementRecheck
    /// Which table elements sit inside a web page, by number.
    func webArea(of table: ElementTable) async -> [Int: Bool]
}

extension TargetProbe {
    public func frontApp() async -> AppRef? { nil }
    public func activate(_ app: AppExpectation) async -> Bool { false }
    public func appForOpen(_ target: String) async -> AppRef? { nil }
    public func process(for app: AppRef) async -> TargetProcess? { nil }
    public func focus() async -> FocusInfo? { nil }
    public func secureInput() async -> Bool { false }
    public func element(atX x: Int, y: Int, frame: Frame) async -> PointHit? { nil }
    public func reread(_ element: UIElementInfo, in table: ElementTable) async -> ElementRecheck { .unknown }
    public func webArea(of table: ElementTable) async -> [Int: Bool] { [:] }
}

/// The app keys should go to: the one `open` started, or the round's target.
public struct AppExpectation: Hashable, Sendable {
    /// Name as written in `open`, or the app's name.
    public let name: String
    public let bundleID: String?
    public let pid: Int32?

    public init(name: String, bundleID: String? = nil, pid: Int32? = nil) {
        self.name = name
        self.bundleID = bundleID
        self.pid = pid
    }

    public init(_ app: AppRef) {
        self.init(name: app.name, bundleID: app.bundleID, pid: app.pid)
    }

    /// Is `front` this app? By pid, then bundle id, then loosely by name:
    /// "Chrome" matches "Google Chrome", and a folder path opens in Finder.
    public func matches(_ front: AppRef) -> Bool {
        if let pid, pid == front.pid { return true }
        if let id = bundleID?.lowercased(), let other = front.bundleID?.lowercased() { return id == other }
        return Self.sameApp(name, front.name)
    }

    static func sameApp(_ opened: String, _ front: String) -> Bool {
        func clean(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if t.hasSuffix(".app") { t = String(t.dropLast(4)) }
            return t.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let a = clean(opened)
        let b = clean(front)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b || containsWords(a, b) || containsWords(b, a) { return true }
        // Only a folder path opens in Finder; any other name in front of
        // Finder means the app did not come forward.
        return b == "finder" && (a.hasPrefix("/") || a.hasPrefix("~"))
    }

    /// Whether the words of `part` appear, in order and side by side, in
    /// `whole`: "chrome" is in "google chrome", "mail" is not in "gmail".
    static func containsWords(_ whole: String, _ part: String) -> Bool {
        let w = whole.split(whereSeparator: \.isWhitespace)
        let p = part.split(whereSeparator: \.isWhitespace)
        guard !p.isEmpty, p.count <= w.count else { return false }
        for start in 0...(w.count - p.count) where Array(w[start..<(start + p.count)]) == p { return true }
        return false
    }
}
