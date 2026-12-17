import Foundation

/// Why screen capture could not start or ended. Finite, so the interface can
/// show its own bilingual text per case; descriptions never name the shared
/// app or contain system error text.
public enum CaptureError: String, Error, Hashable, Sendable, CaseIterable, CustomStringConvertible {
    /// Screen Recording permission is missing or was revoked.
    case permissionMissing = "permission_missing"
    /// The display to share is not connected.
    case displayNotFound = "display_not_found"
    /// The app to share is not running (or its process is gone).
    case appNotRunning = "app_not_running"
    /// The app to share has no normal window on screen. Nothing else is
    /// captured instead.
    case noCapturableWindow = "no_capturable_window"
    /// The app to share is this app itself; its windows are never captured.
    case ownProcess = "own_process"
    /// The shared app quit (or its pid now names another process) during capture.
    case targetExited = "target_exited"
    /// ScreenCaptureKit stopped the stream (for example, the user stopped sharing).
    case streamFailed = "stream_failed"
    /// `stop()` (or another `start`) interrupted this start.
    case stopped
    /// `resume()` with nothing started.
    case notStarted = "not_started"

    public var description: String { "capture error: \(rawValue)" }
}
