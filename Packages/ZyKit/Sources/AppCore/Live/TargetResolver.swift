// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// A point in frame pixels.
public struct FramePoint: Hashable, Sendable {
    public var x: Int
    public var y: Int

    public init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }
}

/// Finds a place on the newest frame for a description, when the element
/// table has nothing that fits: the task model looks at the (masked) frame.
/// Only asked after the element table failed.
public protocol LiveGrounder: Sendable {
    /// The centre of what `description` names, in pixels of `frame`; nil
    /// when it is not visible.
    func locate(_ description: String, in frame: Frame) async throws -> FramePoint?
}

/// Where a description led.
public struct ResolvedTarget: Sendable {
    public enum Place: Sendable {
        /// An element of `table`, acted on by its `#N`.
        case element(UIElementInfo)
        /// A point the grounder found; acted on at that point only.
        case point(FramePoint)
    }

    public enum Via: String, Sendable {
        case elements
        case grounder
    }

    public let place: Place
    /// The frame it was found on.
    public let frame: Frame
    /// The element table it was found in (`.element` only).
    public let table: ElementTable?
    public let via: Via
    public let score: Double

    /// The point at its centre, in frame pixels.
    public var center: FramePoint {
        switch place {
        case .element(let e):
            let c = e.rect.center
            return FramePoint(x: c.x, y: c.y)
        case .point(let p):
            return p
        }
    }

    public var element: UIElementInfo? {
        if case .element(let e) = place { return e }
        return nil
    }

    /// What the model is told it found.
    public var label: String {
        switch place {
        case .element(let e): TargetMatcher.describe(e)
        case .point: "a place on screen"
        }
    }
}

/// Why a description led nowhere.
public enum ResolveFailure: Error, Hashable, Sendable {
    /// Nothing on the screen fits.
    case notFound
    /// Screen capture is paused (a password field, a never-look app ...):
    /// there is no current screen to look at.
    case captureHeld
    /// No frame yet.
    case noFrame
}

/// Turns descriptions into elements: the element table first (free, a few
/// milliseconds), waiting briefly for one that fits (the element may be
/// about to appear); then the grounder on the newest frame.
public struct TargetResolver: Sendable {
    public struct Options: Sendable {
        /// Seconds to keep looking in new element tables before the grounder.
        public var wait: Double
        /// Seconds to wait for the element table of a frame.
        public var tableWait: Double
        /// Seconds the grounder may take.
        public var grounderTimeout: Double

        public init(wait: Double = 1.5, tableWait: Double = 0.2, grounderTimeout: Double = 15) {
            self.wait = wait
            self.tableWait = tableWait
            self.grounderTimeout = grounderTimeout
        }
    }

    let frames: FrameStore
    let elements: ElementFeed?
    let grounder: (any LiveGrounder)?
    let clock: any SessionClock
    let options: Options

    public init(
        frames: FrameStore, elements: ElementFeed?, grounder: (any LiveGrounder)?, clock: any SessionClock,
        options: Options = Options()
    ) {
        self.frames = frames
        self.elements = elements
        self.grounder = grounder
        self.clock = clock
        self.options = options
    }

    /// The newest frame and the element table that goes with it; nil table
    /// when none is read for it.
    public func current() async -> Result<(Frame, ElementTable?), ResolveFailure> {
        if await frames.isHeld { return .failure(.captureHeld) }
        guard let frame = await frames.latest else { return .failure(.noFrame) }
        let table = await elements?.waitFor(
            seq: frame.seq, width: frame.width, height: frame.height, timeout: options.tableWait)
        return .success((frame, table.map(Self.withoutSecureFields)))
    }

    /// Names of the controls on screen now (buttons, fields, links, rows,
    /// menu items ...), in reading order, each once: what a model that
    /// named a target wrongly can pick from. App text, cut to 40 characters.
    public func visibleNames(limit: Int = 30) async -> [String] {
        guard case .success(let (_, table?)) = await current() else { return [] }
        var seen: Set<String> = []
        var out: [String] = []
        for e in table.ordered {
            guard Self.namedRoles.contains(e.role) else { continue }
            let name = PlainText.line(RuleElement(e).name, limit: 40)
            guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { continue }
            out.append(name)
            if out.count >= limit { break }
        }
        return out
    }

    static let namedRoles: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXSearchField", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXMenuItem", "AXRow", "AXCell", "AXTab", "AXStaticText", "AXComboBox", "AXDisclosureTriangle",
    ]

    /// Finds `description` on screen. `wait` overrides `options.wait`;
    /// `hint` chooses between equally good matches.
    public func resolve(_ description: String, wait: Double? = nil, hint: TargetMatcher.Hint = .none) async
        -> Result<ResolvedTarget, ResolveFailure>
    {
        let query = TargetQuery(description)
        let end = clock.now() + (wait ?? options.wait)
        var version = await frames.version
        var lastFrame: Frame?
        while !Task.isCancelled {
            switch await current() {
            case .failure(let f): return .failure(f)
            case .success(let (frame, table)):
                lastFrame = frame
                if let table, let m = TargetMatcher.match(query, among: table.ordered, hint: hint) {
                    return .success(
                        ResolvedTarget(
                            place: .element(m.element), frame: frame, table: table, via: .elements, score: m.score))
                }
            }
            let left = end - clock.now()
            if left <= 0 { break }
            version = await frames.waitForUpdate(after: version, timeout: left)
        }
        guard let grounder, let frame = lastFrame, !Task.isCancelled else { return .failure(.notFound) }
        // The frame must still be the screen now: never ground a held capture.
        if await frames.isHeld { return .failure(.captureHeld) }
        let outcome = await TimedCall.run(timeout: options.grounderTimeout, clock: clock) {
            try? await grounder.locate(description, in: frame)
        }
        guard case .value(let found?) = outcome, found.x >= 0, found.y >= 0, found.x < frame.width,
            found.y < frame.height
        else { return .failure(.notFound) }
        return .success(ResolvedTarget(place: .point(found), frame: frame, table: nil, via: .grounder, score: 0.7))
    }

    /// Secure fields are never listed by the reader; this keeps it so for
    /// any table, whatever reader made it.
    static func withoutSecureFields(_ t: ElementTable) -> ElementTable {
        let items = t.items.filter { !ElementContext.isSecure(role: $0.value.role, subrole: $0.value.subrole ?? "") }
        if items.count == t.items.count { return t }
        return ElementTable(
            id: t.id, frameSeq: t.frameSeq, items: items, truncated: t.truncated, width: t.width, height: t.height,
            order: t.order)
    }
}
