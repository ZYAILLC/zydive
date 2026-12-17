// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// The overlay's limits and timing.
public enum DrawLimits {
    /// Drawings on screen at once (the oldest one not kept goes first) and kept ones.
    public static let maxOnScreen = 24
    public static let maxKept = 8
    /// Seconds a drawing stays before it fades (unless kept).
    public static let life = 6.0
    /// Seconds a shape takes to draw on.
    public static let drawOn = 0.45
}

/// One drawing on the overlay.
public struct DrawItem: Identifiable, Equatable, Sendable {
    public var id: String
    public var command: DrawCommand
    public var place: DrawPlacement
    /// Session clock seconds when it appeared.
    public var start: Double
    /// When it starts fading; infinity when kept.
    public var until: Double
    /// Draw-on time (ink: its pace; shapes: a short stroke-in).
    public var drawTime: Double
    /// The window it follows (CGWindowID), if any.
    public var window: UInt32?
    /// Follows an accessibility element (its frame is read again as it moves).
    public var onElement: Bool

    public var name: String? { command.id }
    public var keep: Bool { until == .infinity }

    public init(
        id: String = UUID().uuidString, command: DrawCommand, place: DrawPlacement, start: Double,
        life: Double = DrawLimits.life, drawTime: Double = DrawLimits.drawOn, window: UInt32? = nil,
        onElement: Bool = false
    ) {
        self.id = id
        self.command = command
        self.place = place
        self.start = start
        self.until = command.keep || command.shape == .answer ? .infinity : start + drawTime + life
        self.drawTime = drawTime
        self.window = window
        self.onElement = onElement
    }

    public static let fadeIn = 0.15
    public static let fadeOut = 0.8

    /// 0...1: fades in, holds, fades out over its last 0.8 s.
    public func opacity(at t: Double) -> Double {
        let inK = min(1, max(0, (t - start) / Self.fadeIn))
        let outK = until == .infinity ? 1 : min(1, max(0, (until + Self.fadeOut - t) / Self.fadeOut))
        return inK * outK
    }

    /// 0...1 of the stroke drawn so far (ease-out for shapes, even pace for
    /// ink); 1 at once with Reduce Motion.
    public func progress(at t: Double, reduceMotion: Bool = false) -> Double {
        if reduceMotion || drawTime <= 0 { return 1 }
        let u = min(1, max(0, (t - start) / drawTime))
        let paced = command.shape == .pen || command.shape == .marker || command.shape == .stroke
        return paced ? u : 1 - pow(1 - u, 3)
    }

    public func gone(at t: Double) -> Bool { t > until + Self.fadeOut }
}

public enum DrawError: Error, Equatable, Sendable {
    /// Too many drawings; the reason is fixed English for the model.
    case limit(String)
}

/// Every drawing on screen, with the overlay's own limits.
public struct DrawBoard: Equatable, Sendable {
    public private(set) var items: [DrawItem] = []
    public var maxOnScreen = DrawLimits.maxOnScreen
    public var maxKept = DrawLimits.maxKept

    public init() {}

    public var kept: Int { items.filter(\.keep).count }

    /// Adds `item`, or replaces the drawing with the same `@id`. Returns the
    /// ids of drawings it pushed out (the oldest ones not kept).
    @discardableResult
    public mutating func add(_ item: DrawItem) throws(DrawError) -> [String] {
        if let name = item.name, let i = items.firstIndex(where: { $0.name == name }) {
            if item.keep && !items[i].keep && kept >= maxKept {
                throw .limit("draw_limit: at most \(maxKept) kept drawings")
            }
            items[i] = item
            return []
        }
        if item.keep && kept >= maxKept { throw .limit("draw_limit: at most \(maxKept) kept drawings; erase some first") }
        var evicted: [String] = []
        while items.count >= maxOnScreen {
            guard let i = items.firstIndex(where: { !$0.keep }) else {
                throw .limit("draw_limit: \(maxOnScreen) drawings on screen; clear first")
            }
            evicted.append(items.remove(at: i).id)
        }
        items.append(item)
        return evicted
    }

    @discardableResult
    public mutating func erase(name: String) -> DrawItem? {
        guard let i = items.firstIndex(where: { $0.name == name }) else { return nil }
        return items.remove(at: i)
    }

    /// The eraser: every drawing whose bounds touch `rect` goes.
    @discardableResult
    public mutating func erase(touching rect: ScreenRect) -> [DrawItem] {
        let hit = items.filter { $0.place.rect.insetBy(dx: -2, dy: -2).intersects(rect) || rect.contains($0.place.anchor) }
        let ids = Set(hit.map(\.id))
        items.removeAll { ids.contains($0.id) }
        return hit
    }

    @discardableResult
    public mutating func dismiss(id: String) -> DrawItem? {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: i)
    }

    /// Every drawing on `window` (the window closed or was minimized, or the
    /// user erased the drawings in it).
    @discardableResult
    public mutating func dismiss(window: UInt32) -> [DrawItem] {
        let hit = items.filter { $0.window == window }
        items.removeAll { $0.window == window }
        return hit
    }

    @discardableResult
    public mutating func clear() -> Int {
        let n = items.count
        items.removeAll()
        return n
    }

    /// Drops the drawings that have faded out by `t`.
    public mutating func expire(at t: Double) {
        items.removeAll { $0.gone(at: t) }
    }

    /// A window moved by (dx, dy): its drawings move with it (those on an
    /// element follow the element instead). Returns their ids.
    @discardableResult
    public mutating func move(window: UInt32, dx: Double, dy: Double) -> [String] {
        var moved: [String] = []
        for i in items.indices where items[i].window == window && !items[i].onElement {
            items[i].place = items[i].place.offsetBy(dx: dx, dy: dy)
            moved.append(items[i].id)
        }
        return moved
    }

    public mutating func setPlace(id: String, _ place: DrawPlacement) {
        if let i = items.firstIndex(where: { $0.id == id }) { items[i].place = place }
    }
}
