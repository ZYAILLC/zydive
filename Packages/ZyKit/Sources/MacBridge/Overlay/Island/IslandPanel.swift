// Portions derived from Freefall (MIT). See NOTICE.
import AppKit

/// The island's window: transparent, borderless and non-activating, above
/// the menu bar on every Space and over full-screen apps.
///
/// - Clicking it never makes this app the active one, so the app the user
///   works in stays frontmost (a confirmation click included).
/// - It cannot become key unless `keyAllowed` is set, which only the text
///   box does; `lendKeyboard` / `returnKeyboard` take and give back focus.
/// - It ignores the mouse except while the pointer is over the visible
///   island (`PointerTracker` switches that), so clicks on its transparent
///   parts reach whatever is below. A view returning nil from `hitTest`
///   would not do that: the click would still go to this window.
/// - The frame never changes with the content; the island animates inside.
public final class IslandPanel: NSPanel {
    /// Above the menu bar and status items, below pop-up menus and alerts.
    public static let islandLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    public static let behavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
    ]

    /// Set while the text box has the keyboard.
    public private(set) var keyAllowed = false
    /// The app that had the keyboard before the island took it.
    private var lentBy: NSRunningApplication?
    /// Called on every left mouse down inside the panel with the point in
    /// window coordinates, before the view gets it (the text box takes the
    /// keyboard on its first click).
    public var onMouseDown: ((CGPoint) -> Void)?

    public init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = Self.islandLevel
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        animationBehavior = .none
        collectionBehavior = Self.behavior
        // Screen sharing and the user's own screenshots still show the
        // island; frames for models leave this app out by process.
        sharingType = .readOnly
        setFrame(frame, display: false)
    }

    public override var canBecomeKey: Bool { keyAllowed }
    public override var canBecomeMain: Bool { false }

    /// The island sits over the menu bar; AppKit must not push it below.
    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    public override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { onMouseDown?(event.locationInWindow) }
        super.sendEvent(event)
    }

    /// Takes the keyboard for the text box without activating the app; the
    /// app that had it is remembered for `returnKeyboard`.
    public func lendKeyboard(frontmost: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) {
        if let front = frontmost, front.processIdentifier != getpid() { lentBy = front }
        keyAllowed = true
        makeKey()
    }

    /// Gives the keyboard back to the app that had it.
    public func returnKeyboard() {
        let wasKey = isKeyWindow
        keyAllowed = false
        if wasKey {
            makeFirstResponder(nil)
            // Ordering out and in again hands key focus back to the active
            // app's key window without activating anything.
            let visible = isVisible
            orderOut(nil)
            if visible { orderFrontRegardless() }
        }
        if NSApp.isActive, let previous = lentBy, !previous.isTerminated { previous.activate() }
        lentBy = nil
    }
}
