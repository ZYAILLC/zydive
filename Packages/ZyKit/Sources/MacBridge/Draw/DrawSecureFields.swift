import AppKit
import CoreGraphics
import Foundation
import LegacyCapture

/// Password fields an app shows now, for the drawing overlay: nothing is
/// drawn over one.
public enum DrawSecureFields {
    /// Frames (global points) of the secure text fields in `pid`'s windows,
    /// read through accessibility with the password mask's own scan. Slow
    /// apps are cut off after a short deadline; call it off the main thread.
    /// This app's own windows have none worth scanning.
    public static func frames(pid: pid_t) -> [CGRect] {
        guard pid > 0, pid != getpid() else { return [] }
        return SecureFieldMask.scanSecure(pid: pid).rects
    }

    /// The app in front now (read on the main thread), whose fields matter
    /// for a drawing that names no app.
    @MainActor public static var frontPID: pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }
}
