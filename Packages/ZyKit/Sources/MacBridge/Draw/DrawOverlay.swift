// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import LegacyCapture

/// Something that happened to the drawings that the model should hear about.
public struct DrawNotice: Equatable, Sendable {
    public var event: DrawEvent
    /// Names (`@id`) of the drawings concerned, when they have names.
    public var ids: [String]
    public var cause: DrawEventCause

    public init(_ event: DrawEvent, ids: [String] = [], cause: DrawEventCause) {
        self.event = event
        self.ids = ids
        self.cause = cause
    }

    /// The feedback line for the model (fixed English).
    public var line: String { DrawFeedback.line(event, ids: ids, by: cause) }
}

/// Why a drawing was not shown; `reason` is fixed English for the model.
public enum DrawRefusal: Error, Equatable, Sendable {
    /// The user turned drawing off.
    case paused
    /// Too many drawings (on screen or kept).
    case limit(String)
    /// No place on screen: no frame for the line, or the element is gone.
    case unplaced(DrawCommand.Shape)
    /// It would cover a password field.
    case coversPassword

    public var reason: String {
        switch self {
        case .paused: "draw_paused: the user turned drawing off"
        case .limit(let s): s
        case .unplaced(let shape): "draw_unplaced: \(shape.rawValue) has no place on screen (no frame or element)"
        case .coversPassword: "draw_refused: the drawing would cover a password field"
        }
    }
}

/// What a drawing is drawn on, as the caller resolved it.
public struct DrawTarget: Sendable {
    /// The frame the line was written for (screenshot pixels to points).
    public var mapping: Mapping?
    /// For `#N` drawings: the element's frame now, global points.
    public var element: CGRect?
    /// For `#N` drawings: the element, read again as it moves.
    public var follow: (any DrawFollowTarget)?
    /// The window the drawing is on, when the caller knows it. Otherwise
    /// the overlay finds the window under the drawing.
    public var window: (any DrawFollowTarget)?
    /// The task's target process: its window wins where windows overlap.
    public var pid: pid_t?

    public init(
        mapping: Mapping? = nil, element: CGRect? = nil, follow: (any DrawFollowTarget)? = nil,
        window: (any DrawFollowTarget)? = nil, pid: pid_t? = nil
    ) {
        self.mapping = mapping
        self.element = element
        self.follow = follow
        self.window = window
        self.pid = pid
    }
}

/// Owns the drawing panels (one per display) and every drawing on them.
///
/// - Drawings appear on every display they touch, in Quartz global points
///   (negative coordinates and Retina included, through `Mapping`).
/// - They follow their window (and `#N` drawings their element) as it moves,
///   read about 8 times a second off the main thread; when the window
///   closes or is minimized, or the element goes away, they go too.
/// - They fade after a few seconds unless kept (`keep`, answers); `clear`
///   and Esc remove them all; turning drawing off clears them and refuses
///   new ones; at most 24 are up at once, 8 of them kept.
/// - Nothing is drawn over a password field.
/// - With Reduce Motion, drawings and the pointer appear in place at once.
/// - The panels never take the mouse and are left out of the frames models
///   see, except while explaining (`setVisibleToModel`).
@MainActor public final class DrawOverlay {
    public private(set) var board = DrawBoard()
    public private(set) var pointer: DrawPointer?
    public private(set) var paused = false
    /// Frames sent to the model include the drawings (only while explaining).
    public private(set) var visibleToModel = false
    public private(set) var surfaces: [any DrawSurface] = []
    public private(set) var displays: [DisplayGeometry] = []
    /// Called with what the model should hear: cleared, dismissed, moved, paused.
    public var onNotice: ((DrawNotice) -> Void)?
    /// Frames of password fields on screen now (global points); nothing is
    /// drawn over one.
    public var secureFields: @MainActor () -> [CGRect] = { [] }

    private let clock: any SessionClock
    private let screens: any DrawScreens
    private let maker: any DrawSurfaceMaker
    private let locator: any DrawWindowLocator
    private let reduceMotionSetting: @MainActor () -> Bool
    private let pointerLocation: @MainActor () -> CGPoint
    private let publish: @MainActor ([UInt32], Bool) -> Void
    private let runsTimer: Bool

    /// Windows drawings sit on, by key, with their last origin.
    private(set) var windows: [UInt32: any DrawFollowTarget] = [:]
    private(set) var windowOrigins: [UInt32: CGPoint] = [:]
    /// Elements `#N` drawings follow, by drawing id, with their last frame.
    private(set) var elements: [String: any DrawFollowTarget] = [:]
    private(set) var elementFrames: [String: CGRect] = [:]
    /// Drawings that moved and when they last did: the model hears one
    /// `moved` per drawing once it has stood still for `settle` seconds.
    private var lastMoved: [String: Double] = [:]
    static let settle = 0.5
    /// How often followed windows and elements are read.
    static let trackInterval = 0.125

    private var lastTrack = -Double.infinity
    private var tracking = false
    private var timer: Timer?
    private var timerInterval: TimeInterval?
    /// Follows display changes (live overlays only).
    nonisolated(unsafe) private var screenObserver: (any NSObjectProtocol)?

    public init(
        clock: any SessionClock = SystemSessionClock(),
        screens: any DrawScreens = LiveDrawScreens(),
        maker: any DrawSurfaceMaker = PanelSurfaceMaker(),
        locator: any DrawWindowLocator = LiveWindowLocator(),
        reduceMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
        pointerLocation: @escaping @MainActor () -> CGPoint = { Displays.pointer },
        publish: @escaping @MainActor ([UInt32], Bool) -> Void = { OwnWindows.setDrawWindows($0, visible: $1) },
        runsTimer: Bool = true
    ) {
        self.clock = clock
        self.screens = screens
        self.maker = maker
        self.locator = locator
        self.reduceMotionSetting = reduceMotion
        self.pointerLocation = pointerLocation
        self.publish = publish
        self.runsTimer = runsTimer
        if runsTimer {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.displaysChanged() }
            }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    public var items: [DrawItem] { board.items }
    public var reduceMotion: Bool { reduceMotionSetting() }
    public var isShown: Bool { !surfaces.isEmpty }
    /// Window numbers of the panels (for the capture filter and click checks).
    public var windowIDs: [UInt32] { surfaces.map(\.windowID) }

    // MARK: panels

    /// Puts a panel on every display.
    public func show() {
        for s in surfaces { s.remove() }
        displays = screens.displays()
        let mainHeight = screens.mainHeight
        surfaces = displays.map { d in
            let bounds = CGRect(OverlayGeometry.frame(of: d))
            return maker.make(for: d, mainHeight: mainHeight) { [weak self] in self?.scene(for: bounds) }
        }
        for s in surfaces { s.show() }
        publish(windowIDs, visibleToModel)
        redraw()
    }

    public func hide() {
        for s in surfaces { s.remove() }
        surfaces = []
        publish([], visibleToModel)
        stopTimer()
    }

    /// Displays were added, removed or rearranged: one panel per display
    /// again. Drawings left on no display go; an answer the overlay placed
    /// moves to the main display.
    public func displaysChanged() {
        let now = screens.displays()
        if isShown {
            show()
        } else {
            displays = now
        }
        var gone: [DrawItem] = []
        for item in board.items {
            if DrawLayout.isFreeAnswer(item) {
                let a = item.place.anchor
                if !displays.contains(where: { $0.contains(a.x, a.y) }), let main = displays.first {
                    board.setPlace(id: item.id, Self.freePlace(on: main))
                }
                continue
            }
            let onSome = displays.contains { DrawLayout.shows(item, on: CGRect(OverlayGeometry.frame(of: $0)), displays: displays) }
            if !onSome, let it = board.dismiss(id: item.id) { gone.append(it) }
        }
        removed(gone, cause: .overlay)
        redraw()
    }

    /// Lets the model see the drawings in its frames (while explaining) or not.
    public func setVisibleToModel(_ on: Bool) {
        visibleToModel = on
        publish(windowIDs, on)
    }

    // MARK: drawing

    /// Shows `d`. Throws when drawing is off, there are too many drawings,
    /// it has no place on screen, or it would cover a password field.
    /// Returns the ids of drawings it pushed out.
    @discardableResult
    public func draw(_ d: DrawCommand, on target: DrawTarget = DrawTarget()) async throws(DrawRefusal) -> [String] {
        if paused { throw .paused }
        if d.shape == .erase {
            erase(d, mapping: target.mapping)
            return []
        }
        if displays.isEmpty { displays = screens.displays() }
        let item = try place(d, on: target)
        var window = target.window
        if window == nil, d.element == nil, !DrawLayout.isFreeAnswer(item) {
            // Coordinates: find the window under the drawing so it can follow it.
            let at = Self.windowProbe(item)
            let locator = self.locator, pid = target.pid
            window = await Task.detached { locator.window(at: at, pid: pid) }.value
        }
        // Where the window is now, so a move right after drawing is not missed.
        var origin: CGPoint?
        if let w = window, windowOrigins[w.key] == nil {
            switch await Task.detached(operation: { w.read() }).value {
            case .frame(let f): origin = f.origin
            case .gone: window = nil
            case .unknown: break
            }
        }
        if paused { throw .paused }
        return try add(item, window: window, origin: origin, element: target.follow.map { ($0, target.element) })
    }

    /// The drawing as it will be placed, refused when it has no place or covers a password field.
    private func place(_ d: DrawCommand, on target: DrawTarget) throws(DrawRefusal) -> DrawItem {
        let now = clock.now()
        let placement: DrawPlacement
        if d.shape == .answer, d.element == nil, d.x == nil {
            let p = pointerLocation()
            guard let home = OverlayGeometry.display(for: ScreenPoint(p), in: displays) else { throw .unplaced(d.shape) }
            placement = Self.freePlace(on: home)
        } else {
            let el = target.element.map { ScreenRect($0) }
            let bounds = el.flatMap { e in OverlayGeometry.display(for: ScreenPoint(x: e.midX, y: e.midY), in: displays) }
                .map(OverlayGeometry.frame(of:))
            guard let p = DrawGeometry.place(d, mapping: target.mapping, element: el, bounds: bounds) else {
                throw .unplaced(d.shape)
            }
            placement = p
        }
        var drawTime = DrawLimits.drawOn
        if [.stroke, .pen, .marker].contains(d.shape) {
            drawTime = Polyline.duration(placement.points, speed: Double(d.speed ?? 900))
        }
        let item = DrawItem(command: d, place: placement, start: now, drawTime: drawTime, onElement: d.element != nil)
        let fields = secureFields()
        if !fields.isEmpty {
            let b = OverlayGeometry.display(for: placement.anchor, in: displays).map { CGRect(OverlayGeometry.frame(of: $0)) }
            let cover = DrawLayout.cover(of: item, bounds: b)
            if cover.contains(where: { c in fields.contains { $0.intersects(c) } }) { throw .coversPassword }
        }
        return item
    }

    private func add(
        _ item: DrawItem, window: (any DrawFollowTarget)?, origin: CGPoint?, element: ((any DrawFollowTarget), CGRect?)?
    ) throws(DrawRefusal) -> [String] {
        var item = item
        item.window = window?.key
        // A drawing replaced by name keeps nothing of the old one's tracking.
        let replaced = item.name.flatMap { n in board.items.first { $0.name == n }?.id }
        let evicted: [String]
        do {
            evicted = try board.add(item)
        } catch {
            switch error {
            case .limit(let s): throw .limit(s)
            }
        }
        for id in evicted { forget(id) }
        if let replaced { forget(replaced) }
        if let window {
            windows[window.key] = window
            if windowOrigins[window.key] == nil, let origin { windowOrigins[window.key] = origin }
        }
        if let (follow, frame) = element {
            elements[item.id] = follow
            if let frame { elementFrames[item.id] = frame }
        }
        if !isShown { show() }
        changed()
        return evicted
    }

    /// The window to look for under a coordinate drawing: where an arrow
    /// points, the middle of a shape, the anchor of a badge or text.
    static func windowProbe(_ item: DrawItem) -> CGPoint {
        switch item.command.shape {
        case .arrow, .line: return CGPoint(item.place.points.last ?? item.place.anchor)
        case .step, .label, .text, .card, .answer: return CGPoint(item.place.anchor)
        default: return CGPoint(x: item.place.rect.midX, y: item.place.rect.midY)
        }
    }

    /// Where the overlay puts an answer given no place: its display's middle
    /// (the card goes to the top-right corner of that display).
    static func freePlace(on d: DisplayGeometry) -> DrawPlacement {
        let c = ScreenPoint(x: d.x + d.widthPt / 2, y: d.y + d.heightPt / 2)
        return DrawPlacement(rect: ScreenRect(x: c.x, y: c.y, width: 0, height: 0), anchor: c)
    }

    /// `erase @id` or `erase X Y W H`.
    private func erase(_ d: DrawCommand, mapping: Mapping?) {
        if d.x == nil, let name = d.id {
            if let it = board.erase(name: name) { forget(it.id) }
        } else if let p = DrawGeometry.place(d, mapping: mapping) {
            for it in board.erase(touching: p.rect) { forget(it.id) }
        }
        changed()
    }

    /// `clear` from the model (no notice), or Esc and the stop switch from
    /// the user (the model hears that the user cleared them). The pointer goes too.
    public func clear(byUser: Bool) {
        let names = board.items.compactMap(\.name)
        let had = board.clear() > 0 || pointer != nil
        pointer = nil
        windows.removeAll()
        windowOrigins.removeAll()
        elements.removeAll()
        elementFrames.removeAll()
        lastMoved.removeAll()
        guard had else { return }
        if byUser { onNotice?(DrawNotice(.cleared, ids: names, cause: .user)) }
        changed()
    }

    /// Turns drawing off (clearing everything and refusing new drawings) or on.
    public func setPaused(_ on: Bool) {
        guard on != paused else { return }
        paused = on
        if on { clear(byUser: false) }
        onNotice?(DrawNotice(on ? .paused : .resumed, cause: .user))
    }

    // MARK: the pointer

    /// Points at `p` (global points) with an optional label (`point X Y`, `point #N`).
    public func point(at p: CGPoint, label: String? = nil) throws(DrawRefusal) {
        if paused { throw .paused }
        movePointer(to: p, label: label, purpose: .point)
    }

    /// Shows where ZyDive clicks in the background; the system pointer stays put.
    public func showClick(at p: CGPoint) {
        guard !paused else { return }
        movePointer(to: p, label: nil, purpose: .click)
    }

    private func movePointer(to p: CGPoint, label: String?, purpose: DrawPointer.Purpose) {
        let now = clock.now()
        let from = pointer.map { $0.tip(at: now, reduceMotion: reduceMotion) }
        pointer = DrawPointer(from: from, to: ScreenPoint(p), label: label, purpose: purpose, start: now)
        if !isShown { show() }
        changed()
    }

    // MARK: frames

    /// What the panel on display `bounds` shows now.
    public func scene(for bounds: CGRect) -> DrawScene {
        let items = board.items.filter { DrawLayout.shows($0, on: bounds, displays: displays) }
        var p = pointer
        if let tip = pointer.map({ CGPoint($0.tip(at: clock.now(), reduceMotion: reduceMotion)) }),
            !bounds.insetBy(dx: -DrawStyle.pointerSize, dy: -DrawStyle.pointerSize).contains(tip)
        {
            p = nil
        }
        return DrawScene(items: items, pointer: p, time: clock.now(), bounds: bounds, reduceMotion: reduceMotion)
    }

    /// One frame: drop faded drawings, report settled moves, read followed
    /// windows and elements when due, redraw.
    public func tick() {
        let t = clock.now()
        settleMoves(at: t)
        let before = board.items.map(\.id)
        board.expire(at: t)
        var dropped = board.items.count != before.count
        if dropped {
            let live = Set(board.items.map(\.id))
            for id in before where !live.contains(id) { forget(id) }
        }
        if let p = pointer, p.gone(at: t) {
            pointer = nil
            dropped = true
        }
        // Tests call `track()` themselves; the frame timer reads on its own.
        if runsTimer, t - lastTrack >= Self.trackInterval, !windows.isEmpty || !elements.isEmpty {
            lastTrack = t
            Task { await self.track() }
        }
        // Still pictures are not drawn again.
        if dropped || animating { redraw() }
        schedule()
    }

    /// Reads every followed window and element (off the main thread) and
    /// moves, re-places or removes their drawings.
    public func track() async {
        guard !tracking else { return }
        tracking = true
        defer { tracking = false }
        let windowTargets = windows
        let elementTargets = elements
        let readings = await Task.detached {
            (windowTargets.map { ($0.key, $0.value.read()) }, elementTargets.map { ($0.key, $0.value.read()) })
        }.value
        apply(windowReads: readings.0, elementReads: readings.1)
    }

    func apply(windowReads: [(UInt32, FollowRead)], elementReads: [(String, FollowRead)]) {
        let now = clock.now()
        var gone: [DrawItem] = []
        for (key, read) in windowReads where windows[key] != nil {
            switch read {
            case .unknown:
                continue
            case .gone:
                gone += board.dismiss(window: key)
                windows[key] = nil
                windowOrigins[key] = nil
            case .frame(let f):
                guard let old = windowOrigins[key] else {
                    windowOrigins[key] = f.origin
                    continue
                }
                let dx = f.minX - old.x, dy = f.minY - old.y
                guard abs(dx) > 0.5 || abs(dy) > 0.5 else { continue }
                windowOrigins[key] = f.origin
                for id in board.move(window: key, dx: dx, dy: dy) { lastMoved[id] = now }
            }
        }
        for (id, read) in elementReads {
            guard let item = board.items.first(where: { $0.id == id }) else { continue }
            switch read {
            case .unknown:
                continue
            case .gone:
                if let it = board.dismiss(id: id) { gone.append(it) }
            case .frame(let f):
                if let old = elementFrames[id], abs(old.minX - f.minX) <= 1, abs(old.minY - f.minY) <= 1,
                    abs(old.width - f.width) <= 1, abs(old.height - f.height) <= 1
                {
                    continue
                }
                let first = elementFrames[id] == nil
                elementFrames[id] = f
                if first { continue }
                let bounds = OverlayGeometry.display(for: ScreenPoint(x: f.midX, y: f.midY), in: displays).map(OverlayGeometry.frame(of:))
                if let place = DrawGeometry.place(item.command, mapping: nil, element: ScreenRect(f), bounds: bounds) {
                    board.setPlace(id: id, place)
                    lastMoved[id] = now
                }
            }
        }
        removed(gone, cause: .overlay)
        // Windows no drawing sits on any more are not read again.
        let used = Set(board.items.compactMap(\.window))
        for key in Array(windows.keys) where !used.contains(key) {
            windows[key] = nil
            windowOrigins[key] = nil
        }
        changed()
    }

    /// Tells the model about drawings that moved and have now settled: one
    /// notice for the named ones and one for unnamed ones.
    private func settleMoves(at t: Double) {
        guard !lastMoved.isEmpty else { return }
        let live = Set(board.items.map(\.id))
        var settled: [String] = []
        for (id, when) in lastMoved where !live.contains(id) || t - when >= Self.settle {
            lastMoved[id] = nil
            if live.contains(id) { settled.append(id) }
        }
        guard !settled.isEmpty else { return }
        let moved = board.items.filter { settled.contains($0.id) }
        let names = moved.compactMap(\.name)
        if !names.isEmpty { onNotice?(DrawNotice(.moved, ids: names, cause: .overlay)) }
        if moved.contains(where: { $0.name == nil }) { onNotice?(DrawNotice(.moved, cause: .overlay)) }
    }

    private func removed(_ items: [DrawItem], cause: DrawEventCause) {
        guard !items.isEmpty else { return }
        for it in items { forget(it.id) }
        onNotice?(DrawNotice(.dismissed, ids: items.compactMap(\.name), cause: cause))
    }

    private func forget(_ id: String) {
        elements[id] = nil
        elementFrames[id] = nil
        lastMoved[id] = nil
    }

    private func changed() {
        redraw()
        schedule()
    }

    private func redraw() {
        for s in surfaces { s.redraw() }
    }

    // MARK: the frame timer

    /// Something is drawing on, fading or gliding: redraw every frame.
    public var animating: Bool {
        let t = clock.now()
        let rm = reduceMotion
        if let p = pointer, p.animating(at: t, reduceMotion: rm) { return true }
        return board.items.contains { it in
            t < it.start + max(it.drawTime, DrawItem.fadeIn) || (it.until != .infinity && t > it.until)
        }
    }

    /// 60 Hz while animating, 8 Hz while drawings wait to fade or follow
    /// windows, nothing when the screen is empty.
    private func schedule() {
        guard runsTimer else { return }
        let want: TimeInterval? =
            board.items.isEmpty && pointer == nil ? nil : (animating ? 1.0 / 60 : Self.trackInterval)
        guard want != timerInterval else { return }
        timer?.invalidate()
        timer = nil
        timerInterval = want
        guard let want else { return }
        let t = Timer(timeInterval: want, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()  // the overlay is gone
                return
            }
            MainActor.assumeIsolated { self.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        timerInterval = nil
    }
}
