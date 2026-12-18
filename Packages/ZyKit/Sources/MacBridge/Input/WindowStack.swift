// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// One on-screen window as the window server lists it, in Quartz global
/// points (origin top-left of the main display, Y down).
public struct WindowInfo: Hashable, Sendable {
    public var id: CGWindowID
    public var ownerPID: pid_t
    public var ownerName: String?
    public var layer: Int
    public var alpha: Double
    public var bounds: CGRect

    public init(id: CGWindowID, ownerPID: pid_t, ownerName: String? = nil, layer: Int = 0, alpha: Double = 1, bounds: CGRect) {
        self.id = id
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.layer = layer
        self.alpha = alpha
        self.bounds = bounds
    }
}

/// Where a window of the target process is: its number and bounds.
public struct WindowPlacement: Hashable, Sendable {
    public var id: CGWindowID
    public var bounds: CGRect

    public init(id: CGWindowID, bounds: CGRect) {
        self.id = id
        self.bounds = bounds
    }
}

public enum WindowStack {
    /// Every on-screen window, front to back, all layers, except the window
    /// server's own windows at the cursor level (`isPointerOverlay`).
    public static func onScreen() -> [WindowInfo] {
        guard
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return [] }
        let me = getuid()
        return rows.compactMap { w in
            guard let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                let b = w[kCGWindowBounds as String] as? [String: Any]
            else { return nil }
            func num(_ k: String) -> Double { (b[k] as? NSNumber)?.doubleValue ?? 0 }
            let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            if isPointerOverlay(layer: layer, ownerUID: { ProcessLookup.userID(pid: pid) }, me: me) { return nil }
            return WindowInfo(
                id: id, ownerPID: pid, ownerName: w[kCGWindowOwnerName as String] as? String, layer: layer,
                alpha: (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1,
                bounds: CGRect(x: num("X"), y: num("Y"), width: num("Width"), height: num("Height")))
        }
    }

    /// The window level of the pointer.
    static let cursorLevel = Int(CGWindowLevelForKey(.cursorWindow))

    /// A window the window server draws at the cursor level: the pointer
    /// itself while the screen is being recorded, and the recording
    /// indicator. They sit over everything, the pointer right where a press
    /// without a point goes down, yet never take a click. Only windows of a
    /// process that runs as another user than this one (the window server
    /// runs as its own user) are left out, so no app of the user can hide a
    /// window from the checks this way.
    static func isPointerOverlay(layer: Int, ownerUID: () -> uid_t?, me: uid_t) -> Bool {
        guard layer == cursorLevel, let uid = ownerUID() else { return false }
        return uid != me && uid != 0
    }

    /// The windows an event at a point would be meant for, front to back,
    /// marked when the target owns them. Floating panels, banners, the Dock,
    /// the menu bar and menus count like any window: what is on top is what
    /// the screenshot showed there. Fully transparent windows are dropped.
    /// This app's own windows are dropped when `ownBlocks` is false: they are
    /// left out of every screenshot, and input sent to the target process
    /// never passes through them (background mode). Takeover, where real
    /// events do hit them, keeps them as blockers.
    public static func clickStack(_ windows: [WindowInfo], target: pid_t, own: pid_t, ownBlocks: Bool) -> [StackedWindow] {
        windows.compactMap { w in
            if w.alpha <= 0 { return nil }
            if w.ownerPID == own, !ownBlocks { return nil }
            return StackedWindow(
                x: w.bounds.minX, y: w.bounds.minY, w: w.bounds.width, h: w.bounds.height,
                isTarget: w.ownerPID == target && w.ownerPID != own, owner: w.ownerName)
        }
    }

    /// The target's frontmost on-screen window that holds `p`, else nil.
    public static func placement(of pid: pid_t, at p: CGPoint, in windows: [WindowInfo]) -> WindowPlacement? {
        windows.first { $0.ownerPID == pid && $0.alpha > 0 && $0.bounds.contains(p) }
            .map { WindowPlacement(id: $0.id, bounds: $0.bounds) }
    }

    /// Any on-screen normal window of the target, for events without a point.
    public static func anyWindow(of pid: pid_t, in windows: [WindowInfo]) -> WindowPlacement? {
        windows.first { $0.ownerPID == pid && $0.layer == 0 && $0.alpha > 0 }
            .map { WindowPlacement(id: $0.id, bounds: $0.bounds) }
    }

    /// The on-screen windows as input sees them: like `onScreen()`, but the
    /// Dock's screen-sized window, transparent except for the Dock itself,
    /// counts only where the Dock's items are.
    public static func onScreenForInput() -> [WindowInfo] {
        let list = onScreen()
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return list
        }
        let pid = dock.processIdentifier
        guard list.contains(where: { $0.ownerPID == pid }) else { return list }
        return replacingDockWindows(list, dockPID: pid, regions: dockRegions(pid: pid))
    }

    /// The frames of the Dock's item lists, or nil when the Dock shows
    /// anything else (Mission Control and the like cover the screen for
    /// real) or cannot be read.
    static func dockRegions(pid: pid_t) -> [CGRect]? {
        let app = AXHandle.application(pid: pid)
        let children = app.children
        guard !children.isEmpty, children.allSatisfy({ $0.role == "AXList" }) else { return nil }
        let frames = children.compactMap(\.frame)
        return frames.count == children.count ? frames : nil
    }

    /// Replaces each Dock window by the parts of it the Dock's items cover.
    /// Without `regions` the windows stay as they are (they then block).
    static func replacingDockWindows(_ windows: [WindowInfo], dockPID: pid_t, regions: [CGRect]?) -> [WindowInfo] {
        guard let regions else { return windows }
        return windows.flatMap { w -> [WindowInfo] in
            guard w.ownerPID == dockPID else { return [w] }
            return regions.compactMap { r in
                let part = r.intersection(w.bounds)
                guard !part.isNull, !part.isEmpty else { return nil }
                var piece = w
                piece.bounds = part
                return piece
            }
        }
    }
}
