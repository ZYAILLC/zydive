// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What an instant command asks for. `Instant.plan` turns it into ordinary
/// command lines, which then go through the safety gate and the run mode
/// exactly like lines a model wrote. `.stop` is the exception: it stops the
/// current task and plans no line.
public enum InstantIntent: Hashable, Sendable {
    /// `open "name"`: an app, a folder or an http(s) link.
    case open(String)
    /// A scroll by screenshot pixels (one notch is `Instant.notchPixels`).
    case scroll(dx: Int, dy: Int)
    /// A scroll by pages of the frame height; down is positive.
    case scrollPages(Double)
    /// The last scroll again, scaled (1 = again, 0.5 = a little more).
    case repeatScroll(dx: Int, dy: Int, scale: Double)
    /// One key chord, canonical key names.
    case press([String])
    /// A click at the pointer.
    case click(button: MouseButton, count: Int)
    /// Text typed into the focused element.
    case type(String)
    /// Stop the current task without asking a model.
    case stop
}

/// A matched command that cannot run here. The UI shows a message for the
/// code; nothing here is user-facing text.
public enum InstantError: Error, Hashable, Sendable {
    /// No screenshot yet, so there is nothing to scroll or click on.
    case noFrame
    /// A click needs the pointer over the shared screen.
    case pointerNotOnScreen
    /// `open` refuses the address; the reason is the parser's fixed feedback
    /// (`open_scheme_refused: ...` or `open_invalid_url: ...`).
    case openRefused(String)
    /// The address is longer than `open` accepts.
    case openTooLong
    /// A planned line did not parse (a bug, never expected).
    case unparsable(String)

    /// Stable code the UI looks up its English and Chinese text by.
    public var code: String {
        switch self {
        case .noFrame: "instant_no_frame"
        case .pointerNotOnScreen: "instant_pointer_not_on_screen"
        case .openRefused(let reason): reason.hasPrefix("open_scheme_refused") ? "open_scheme_refused" : "open_invalid_url"
        case .openTooLong: "open_too_long"
        case .unparsable: "instant_unparsable"
        }
    }
}

/// The last scroll that ran in this session, in screenshot pixels.
public struct LastScroll: Hashable, Sendable {
    /// `SessionClock` seconds when it ran.
    public var at: Double
    public var dx: Int
    public var dy: Int

    public init(at: Double, dx: Int, dy: Int) {
        self.at = at
        self.dx = dx
        self.dy = dy
    }
}

/// Remembers the last scroll that ran, so "again", "a little more" and
/// "再来一次" can repeat it within `Instant.repeatWindow` seconds.
public struct InstantMemory: Hashable, Sendable {
    public private(set) var lastScroll: LastScroll?

    public init(lastScroll: LastScroll? = nil) { self.lastScroll = lastScroll }

    /// Record a command that ran at `at` (`SessionClock` seconds). Only
    /// scrolls are remembered; other commands leave the memory as it was.
    public mutating func recordExecuted(_ command: Command, at: Double) {
        if case .scroll(_, _, let dx, let dy) = command, dx != 0 || dy != 0 {
            lastScroll = LastScroll(at: at, dx: dx, dy: dy)
        }
    }

    public mutating func forget() { lastScroll = nil }
}

/// The app input goes to: the target app, else the frontmost app. Some
/// shortcuts (find, back, forward, reload, tabs) run locally only in a known
/// browser.
public struct InstantApp: Hashable, Sendable {
    public var name: String
    public var bundleID: String?

    public init(name: String, bundleID: String? = nil) {
        self.name = name
        self.bundleID = bundleID
    }

    public init(_ app: AppRef) { self.init(name: app.name, bundleID: app.bundleID) }
}

/// What the matcher may know about the moment besides the words.
public struct InstantContext: Sendable {
    /// The last scroll that ran in this session.
    public var lastScroll: LastScroll?
    /// `SessionClock` seconds now; repeats need it.
    public var now: Double?
    /// The app input goes to; nil when unknown (browser-only shortcuts then
    /// go to the model).
    public var app: InstantApp?
    /// Resolves "open X" names to installed apps and common folders. Without
    /// one, Chinese "打开 X" only opens web addresses and English `open X`
    /// passes the name on unchanged.
    public var resolver: (any OpenNameResolver)?
    /// The text came from speech recognition: "open X" may then fix a
    /// misheard app name a little more (`NameTolerance.spoken`). Nothing
    /// else changes.
    public var spoken: Bool

    public init(
        lastScroll: LastScroll? = nil, now: Double? = nil, app: InstantApp? = nil,
        resolver: (any OpenNameResolver)? = nil, spoken: Bool = false
    ) {
        self.lastScroll = lastScroll
        self.now = now
        self.app = app
        self.resolver = resolver
        self.spoken = spoken
    }

    /// How close an "open X" name must be to an installed app's name.
    var nameTolerance: NameTolerance { spoken ? .spoken : .typed }

    /// The last scroll when it ran at most `Instant.repeatWindow` seconds ago.
    var recentScroll: LastScroll? {
        guard let last = lastScroll, let now, (0...Instant.repeatWindow).contains(now - last.at),
            last.dx != 0 || last.dy != 0
        else { return nil }
        return last
    }
}
