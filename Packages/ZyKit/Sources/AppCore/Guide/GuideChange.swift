import Foundation

/// What changed on screen while guide mode waited for the user to do a step.
public enum GuideChange: String, Hashable, Sendable {
    /// Another app came to the front.
    case frontApp = "front_app"
    /// A window opened or closed (a sheet, a menu, a pane in its own window).
    case windows
    /// The front app's accessibility elements changed: a field got a value,
    /// a control appeared or went, a checkbox flipped.
    case elements
    /// A large part of the picture changed, outside areas that keep moving.
    case pixels
}

/// When a change on screen counts as the user having done something.
///
/// The accessibility facts come first: another app in front, a window
/// opened or closed, the front app's controls or values changed. The
/// picture alone is a weak sign (frames include the pointer, so moving the
/// mouse changes pixels), so a picture change counts only when no element
/// table can be read, and only when it covers a large part of the frame
/// outside areas that kept moving before the wait.
public struct GuideChangeRule: Hashable, Sendable {
    /// Without an element table: the share of the frame a picture change
    /// must cover to count.
    public var pixelShare: Double
    /// After a change the screen must keep still this long before the next
    /// step is planned, so the model sees the settled screen...
    public var settle: Double
    /// ...but the next step never waits longer than this for it.
    public var maxSettle: Double
    /// How often the element table is looked at when no frame arrives.
    public var poll: Double
    /// Frames before the wait whose changed areas count as areas that keep
    /// moving (a video, a ticker) when they changed at least twice.
    public var noiseFrames: Int

    public init(
        pixelShare: Double = 0.2, settle: Double = 0.6, maxSettle: Double = 3, poll: Double = 0.5, noiseFrames: Int = 8
    ) {
        self.pixelShare = pixelShare
        self.settle = settle
        self.maxSettle = maxSettle
        self.poll = poll
        self.noiseFrames = noiseFrames
    }
}

/// The accessibility facts of an element table that a step can change:
/// roles, names, values, enabled state and layer, without positions (a
/// window that moves or scrolls is not a step done).
struct ElementSignature: Hashable, Sendable {
    let rows: [String]

    init(_ table: ElementTable) {
        rows = table.items.values.map { e in
            [
                e.role, e.subrole ?? "", e.title ?? "", e.label ?? "", e.value ?? "", e.identifier ?? "",
                e.enabled ? "1" : "0", e.layer.map { "\($0)" } ?? "", e.dialog ?? "",
            ].joined(separator: "\u{1F}")
        }.sorted()
    }
}

/// Decides whether the screen changed since `base` in a way that means the
/// user did something. Pure: the watch feeds it frames and tables, tests
/// feed it fakes.
struct GuideChangeTracker: Sendable {
    let base: Frame
    let rule: GuideChangeRule
    private let baseTableID: String?
    private let baseSignature: ElementSignature?
    /// Areas that kept changing before the wait.
    private var noise: [PixelRect]

    /// `before`: frames up to `base`, oldest first.
    init(base: Frame, table: ElementTable?, before: [Frame] = [], rule: GuideChangeRule = GuideChangeRule()) {
        self.base = base
        self.rule = rule
        baseTableID = table?.id
        baseSignature = table.map(ElementSignature.init)
        let changes = before.filter { $0.seq <= base.seq }.suffix(rule.noiseFrames).compactMap { f -> PixelRect? in
            guard let c = f.changed, !c.isEmpty, c.area < f.width * f.height else { return nil }
            return c
        }
        // An area counts as moving when another change before the wait lay
        // mostly in it too.
        noise = changes.enumerated().filter { i, c in
            changes.enumerated().contains { j, d in j != i && Self.mostlyInside(d, [c]) }
        }.map(\.element)
    }

    /// A frame newer than the base. Nil when it shows nothing that counts.
    func observe(_ f: Frame) -> GuideChange? {
        guard f.seq > base.seq else { return nil }
        if let a = base.frontApp, let b = f.frontApp, a.pid != b.pid { return .frontApp }
        if let a = base.windowCount, let b = f.windowCount, a != b { return .windows }
        // With an element table, the picture alone never counts.
        guard baseSignature == nil else { return nil }
        // An unknown change (nil) is not counted: only what the frame shows.
        guard let c = f.changed, !c.isEmpty else { return nil }
        guard Double(c.area) >= rule.pixelShare * Double(max(1, f.width * f.height)) else { return nil }
        return Self.mostlyInside(c, noise) ? nil : .pixels
    }

    /// The newest element table. Nil when it shows nothing that counts: no
    /// table to compare, the same table, or the same facts.
    func observe(table: ElementTable?) -> GuideChange? {
        guard let t = table, let baseSignature, t.frameSeq > base.seq, t.id != baseTableID else { return nil }
        return ElementSignature(t) == baseSignature ? nil : .elements
    }

    /// Once the screen kept still: whether `change` still shows on the
    /// newest frame and table. A tooltip that came and went, or a value
    /// typed and taken back, is not a step done.
    func stillShows(_ change: GuideChange, frame: Frame?, table: ElementTable?) -> Bool {
        switch change {
        case .frontApp:
            guard let f = frame else { return true }
            return observe(f) == .frontApp
        case .windows:
            guard let f = frame else { return true }
            if let a = base.frontApp, let b = f.frontApp, a.pid != b.pid { return true }
            return observe(f) == .windows
        case .elements:
            guard let t = table, let baseSignature else { return true }
            if t.id == baseTableID { return false }
            return ElementSignature(t) != baseSignature
        case .pixels:
            return true
        }
    }

    /// At least half of `c` lies in one of `areas`.
    static func mostlyInside(_ c: PixelRect, _ areas: [PixelRect]) -> Bool {
        areas.contains { a in
            guard let i = c.intersection(a) else { return false }
            return 2 * i.area >= c.area
        }
    }
}
