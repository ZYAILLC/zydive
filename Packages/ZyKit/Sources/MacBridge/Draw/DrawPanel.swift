// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import LegacyCapture

/// One transparent panel per display for the drawings. It never takes the
/// mouse (every click goes to the app under it, whatever is drawn), never
/// becomes key or main and never activates this app. It sits above normal
/// windows and one level under the island, on every Space and over
/// full-screen apps. Frames for models leave it out unless the overlay
/// allows it (only while explaining), through `OwnWindows`.
public final class DrawPanel: NSPanel {
    /// Above normal and floating windows, one level under the island.
    public static let drawLevel = NSWindow.Level(rawValue: IslandPanel.islandLevel.rawValue - 1)

    public static let behavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
    ]

    public let display: DisplayGeometry
    let canvas: DrawCanvasView

    /// The AppKit frame (bottom-left origin of the main display) of the panel for `d`.
    public static func frame(for d: DisplayGeometry, mainHeight: Double) -> CGRect {
        CGRect(OverlayGeometry.appKitFrame(of: d, mainHeight: mainHeight))
    }

    public init(display d: DisplayGeometry, mainHeight: Double, scene: @escaping @MainActor () -> DrawScene?) {
        display = d
        let frame = Self.frame(for: d, mainHeight: mainHeight)
        canvas = DrawCanvasView(frame: CGRect(origin: .zero, size: frame.size), scene: scene)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = Self.drawLevel
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        super.ignoresMouseEvents = true
        acceptsMouseMovedEvents = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        collectionBehavior = Self.behavior
        // The user's own screenshots and screen sharing still show the
        // drawings; frames for models leave them out by window (OwnWindows).
        sharingType = .readOnly
        contentView = canvas
        setFrame(frame, display: false)
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    /// Always true: setting it to false does nothing, so no code path can
    /// make the drawings block a click.
    public override var ignoresMouseEvents: Bool {
        get { true }
        set { super.ignoresMouseEvents = true }
    }

    /// Mouse events never reach the drawings, even if the window server
    /// delivered one.
    public override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .mouseMoved, .scrollWheel, .mouseEntered,
            .mouseExited:
            return
        default:
            super.sendEvent(event)
        }
    }

    /// The panel covers its whole display, menu bar included.
    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Draws the scene of its panel's display. Never a hit-test target.
final class DrawCanvasView: NSView {
    let scene: @MainActor () -> DrawScene?

    init(frame: CGRect, scene: @escaping @MainActor () -> DrawScene?) {
        self.scene = scene
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let s = scene(), let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        DrawRenderer.render(s, in: ctx)
    }
}

// MARK: - Surfaces: the overlay's panels, or fakes in tests

/// One display's drawing surface.
@MainActor public protocol DrawSurface: AnyObject {
    var display: DisplayGeometry { get }
    /// The window number frames and click checks know it by.
    var windowID: UInt32 { get }
    func show()
    func redraw()
    func remove()
}

/// Makes the surfaces; `scene` gives what a surface shows now.
@MainActor public protocol DrawSurfaceMaker {
    func make(for display: DisplayGeometry, mainHeight: Double, scene: @escaping @MainActor () -> DrawScene?) -> any DrawSurface
}

extension DrawPanel: DrawSurface {
    public var windowID: UInt32 { UInt32(max(0, windowNumber)) }

    public func show() {
        orderFrontRegardless()
        OwnWindows.set(windowNumber, ignoresMouseEvents: true)
    }

    public func redraw() { canvas.needsDisplay = true }

    public func remove() {
        OwnWindows.set(windowNumber, ignoresMouseEvents: false)
        orderOut(nil)
    }
}

/// Real panels on the real displays.
public struct PanelSurfaceMaker: DrawSurfaceMaker {
    public init() {}

    public func make(for display: DisplayGeometry, mainHeight: Double, scene: @escaping @MainActor () -> DrawScene?) -> any DrawSurface {
        DrawPanel(display: display, mainHeight: mainHeight, scene: scene)
    }
}

/// The displays drawings go on.
@MainActor public protocol DrawScreens {
    /// Active displays in global points, main display first.
    func displays() -> [DisplayGeometry]
    /// Height of the main display (AppKit's origin is its bottom-left).
    var mainHeight: Double { get }
}

public struct LiveDrawScreens: DrawScreens {
    public init() {}
    public func displays() -> [DisplayGeometry] { Displays.all() }
    public var mainHeight: Double { CGDisplayBounds(CGMainDisplayID()).height }
}
