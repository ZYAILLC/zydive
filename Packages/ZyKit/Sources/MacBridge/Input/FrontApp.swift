import AppKit
import ApplicationServices
import Foundation

/// The app in front right now, for checks made just before input goes out.
public enum FrontApp {
    /// The process of the app that has the keyboard focus, asked of the
    /// system on every call.
    ///
    /// `NSWorkspace.frontmostApplication` is refreshed only when this
    /// process's main run loop turns, so read from the input queue, an event
    /// tap thread or while the main thread is busy it can still name the app
    /// that was in front before. The accessibility focused application comes
    /// from the system each time; Launch Services is the fallback when
    /// accessibility cannot answer (no permission).
    public static func pid() -> pid_t? {
        var value: CFTypeRef?
        let system = AXUIElementCreateSystemWide()
        if AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        {
            var pid: pid_t = 0
            // The type ID was checked just above.
            if AXUIElementGetPid(value as! AXUIElement, &pid) == .success, pid > 0 { return pid }
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier
    }
}
