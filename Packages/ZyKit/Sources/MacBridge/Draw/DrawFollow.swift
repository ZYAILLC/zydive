// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import ApplicationServices
import CoreGraphics
import Foundation

/// What reading a followed window or element found.
public enum FollowRead: Equatable, Sendable {
    /// Its frame now, global points.
    case frame(CGRect)
    /// It closed, was minimized or no longer exists: its drawings go.
    case gone
    /// No answer this time (a slow app): leave its drawings where they are.
    case unknown
}

/// A window or element that drawings follow. `read` is called off the main
/// thread, about 8 times a second while such drawings are up.
public protocol DrawFollowTarget: Sendable {
    /// The same window or element gives the same key (a window's CGWindowID
    /// when known), so drawings on one window share one reading.
    var key: UInt32 { get }
    func read() -> FollowRead
}

/// A window or element read through accessibility, with the existing
/// element reader (`AXNode`): its position and size, and for a window
/// whether it is minimized.
public struct AXFollowTarget: DrawFollowTarget {
    public let node: AXNode
    public let key: UInt32
    public let isWindow: Bool

    public init(node: AXNode, key: UInt32, isWindow: Bool) {
        self.node = node
        self.key = key
        self.isWindow = isWindow
    }

    public func read() -> FollowRead {
        let (err, position) = node.read(kAXPositionAttribute)
        switch err {
        case .success: break
        case .invalidUIElement: return .gone
        // An app that quit does not say its elements are invalid: the read
        // just fails. Its drawings go once its process is gone.
        default: return Self.isRunning(node.pid) ? .unknown : .gone
        }
        if isWindow, (node.attr(kAXMinimizedAttribute) as? Bool) == true { return .gone }
        let (sizeErr, size) = node.read(kAXSizeAttribute)
        if sizeErr == .invalidUIElement { return .gone }
        guard let frame = AXNode.frame(position: position, size: size) else { return .unknown }
        return Self.classify(frame)
    }

    /// Whether a process with this pid still exists.
    static func isRunning(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// A zero-size frame means the element is no longer laid out.
    static func classify(_ frame: CGRect) -> FollowRead {
        frame.width > 0 && frame.height > 0 ? .frame(frame) : .gone
    }
}

/// A window known only to the window server (no accessibility): its bounds
/// while it is on screen.
public struct CGWindowFollowTarget: DrawFollowTarget {
    public let key: UInt32

    public init(windowID: UInt32) { key = windowID }

    public func read() -> FollowRead {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(key)) as? [[String: Any]] else {
            return .unknown
        }
        guard let w = list.first, (w[kCGWindowIsOnscreen as String] as? Bool) == true,
            let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b)
        else { return .gone }
        return .frame(r)
    }
}

/// Finds the window a drawing at a point sits on, so the drawing can follow it.
public protocol DrawWindowLocator: Sendable {
    /// The frontmost normal window under `p` (global points) that is not
    /// this app's, preferably of process `pid`.
    func window(at p: CGPoint, pid: pid_t?) -> (any DrawFollowTarget)?
}

/// The window server says which window is under the point; accessibility
/// gives that window's element, read from then on.
public struct LiveWindowLocator: DrawWindowLocator {
    public init() {}

    public func window(at p: CGPoint, pid: pid_t?) -> (any DrawFollowTarget)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        let hits = list.compactMap { w -> WindowInfo? in
            guard let owner = w[kCGWindowOwnerPID as String] as? pid_t,
                let id = w[kCGWindowNumber as String] as? UInt32,
                let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b)
            else { return nil }
            return WindowInfo(id: id, pid: owner, layer: (w[kCGWindowLayer as String] as? Int) ?? 0,
                              alpha: (w[kCGWindowAlpha as String] as? Double) ?? 1, frame: r)
        }
        guard let hit = Self.pick(hits, at: p, pid: pid, excluding: me) else { return nil }
        if AXIsProcessTrusted(), let node = Self.axWindow(pid: hit.pid, frame: hit.frame) {
            return AXFollowTarget(node: node, key: hit.id, isWindow: true)
        }
        return CGWindowFollowTarget(windowID: hit.id)
    }

    struct WindowInfo: Equatable {
        var id: UInt32
        var pid: pid_t
        var layer: Int
        var alpha: Double
        var frame: CGRect
    }

    /// Front to back: the first normal visible window under `p` that is not
    /// ours; one of `pid`'s when that process has one there.
    static func pick(_ windows: [WindowInfo], at p: CGPoint, pid: pid_t?, excluding me: pid_t) -> WindowInfo? {
        let under = windows.filter { $0.layer == 0 && $0.pid != me && $0.alpha > 0 && $0.frame.contains(p) }
        if let pid, let own = under.first(where: { $0.pid == pid }) { return own }
        return under.first
    }

    /// The accessibility window with this frame (within 2 points).
    static func axWindow(pid: pid_t, frame: CGRect) -> AXNode? {
        AXNode.application(pid: pid).windows.first { w in
            guard let f = w.frame else { return false }
            return abs(f.minX - frame.minX) <= 2 && abs(f.minY - frame.minY) <= 2 && abs(f.width - frame.width) <= 2
                && abs(f.height - frame.height) <= 2
        }
    }
}
