import Foundation

/// The mark on every mouse and keyboard event this app posts
/// (`kCGEventSourceUserData`). The input monitor ignores events that carry
/// it, so the app's own clicks and keys never count as the user taking over.
public enum InputEventTag {
    /// Written to `CGEventField.eventSourceUserData` of each posted event.
    public static let userData: Int64 = 0x5A59_D1BE

    /// Whether an observed event was posted by this app.
    public static func isOurs(_ userData: Int64) -> Bool { userData == Self.userData }
}
