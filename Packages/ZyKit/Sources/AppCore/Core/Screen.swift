import Foundation

/// An app as seen on screen: display name, bundle id and process id.
public struct AppRef: Hashable, Sendable, Codable {
    public let name: String
    public let bundleID: String?
    public let pid: Int32

    public init(name: String, bundleID: String?, pid: Int32) {
        self.name = name
        self.bundleID = bundleID
        self.pid = pid
    }
}

/// One captured, already masked screenshot plus what is needed to act on it.
///
/// `jpeg` never contains unmasked secure fields: a frame is only built after
/// masking finished, and a capture that cannot be masked is held instead
/// (see `ScreenEvent.held`).
public struct Frame: Sendable {
    /// Increases by one per frame within a session.
    public let seq: UInt32
    public let jpeg: Data
    /// Pixels; the long edge is at most 1280.
    public let width: Int
    public let height: Int
    /// `SessionClock` seconds.
    public let capturedAt: Double
    /// Screenshot pixels <-> global screen points.
    public let mapping: Mapping
    /// Region that changed since the previous frame; nil when unknown.
    public let changed: PixelRect?
    public let windowCount: Int?
    /// The app the task acts on: the app in front when the whole screen is
    /// shared, the shared app when one app is shared (even while another
    /// app is in front).
    public let frontApp: AppRef?

    public init(
        seq: UInt32, jpeg: Data, width: Int, height: Int, capturedAt: Double, mapping: Mapping,
        changed: PixelRect?, windowCount: Int?, frontApp: AppRef?
    ) {
        self.seq = seq
        self.jpeg = jpeg
        self.width = width
        self.height = height
        self.capturedAt = capturedAt
        self.mapping = mapping
        self.changed = changed
        self.windowCount = windowCount
        self.frontApp = frontApp
    }

    /// The whole frame as a rectangle.
    public var bounds: PixelRect { PixelRect(x: 0, y: 0, width: width, height: height) }
}

/// What the user shares with the model.
public enum ShareScope: Hashable, Sendable, Codable {
    /// One whole display; nil means the display under the pointer.
    case display(id: UInt32?)
    /// Only the windows of one app.
    case app(bundleID: String)
}

/// Why capture is paused. Nothing is planned while frames are held.
public enum HoldReason: String, Hashable, Sendable, Codable {
    /// A secure field could not be located reliably, so the frame cannot be masked.
    case cannotMask = "cannot_mask"
    /// An app on the user's "never look" list is visible.
    case excludedAppVisible = "excluded_app_visible"
    /// Screen recording permission is missing or was revoked.
    case permissionMissing = "permission_missing"
    /// The shared display or app went away (unplugged, quit).
    case sourceGone = "source_gone"
    /// The screen is locked, asleep (lid closed) or the screen saver is running.
    case screenLocked = "screen_locked"
    /// The user switched Spaces (or a full-screen app took over), so the
    /// screen no longer shows what the task was working on.
    case spaceChanged = "space_changed"
}

public enum ScreenEvent: Sendable {
    case frame(Frame)
    case held(HoldReason)
    case resumed
    case failed(any Error)
}

/// Produces masked frames for the current share scope.
public protocol ScreenSource: Sendable {
    func start(_ scope: ShareScope) async throws
    func stop() async
    var events: AsyncStream<ScreenEvent> { get }
}
