// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import CoreGraphics
import Foundation

/// Decides what one piece of the user's input means for the running task.
/// Pure: the event monitor (`UserInputTap`) feeds it, tests feed it directly.
///
/// In order:
/// 1. Events this app posted carry `InputEventTag` and never count.
/// 2. Mouse events on the island (its frame, in Quartz global points) never
///    count, in any state. Moving toward the island from outside does.
/// 3. This app's own shortcuts never count (`OwnShortcutFilter`).
/// 4. Keys typed into this app's own panel (the command box) never count.
/// 5. Esc twice within 1 s stops everything, in any state.
/// 6. Otherwise `InputArbiter` decides, with the chosen sensitivity, and
///    only while the task is starting or working:
///    - takeover mode (and dry runs): any key, click, scroll, drag or real
///      modifier change; pointer motion past the sensitivity's threshold;
///    - background mode: only input aimed at the target app (a key while it
///      is frontmost, a click or scroll on one of its windows). Pointer
///      motion never counts there.
public struct TakeoverWatch: Sendable {
    public enum Outcome: Equatable, Sendable {
        case none
        /// The user took over: pause the task.
        case takeover
        /// Esc twice: stop everything.
        case stopAll
    }

    /// What the task is doing, set by the engine.
    public struct TaskContext: Equatable, Sendable {
        public var state: TaskState
        public var mode: RunMode
        public var target: pid_t?

        public init(state: TaskState = .idle, mode: RunMode = .background, target: pid_t? = nil) {
            self.state = state
            self.mode = mode
            self.target = target
        }
    }

    /// Answers about the desktop that only some events need.
    public struct Desktop: Sendable {
        /// The frontmost app's process.
        public var frontmost: @Sendable () -> pid_t?
        /// The process owning the topmost window at a global point.
        public var ownerAt: @Sendable (CGPoint) -> pid_t?
        /// This app's own panel (the command box) has keyboard focus.
        public var ownPanelHasKeyboard: @Sendable () -> Bool

        public init(
            frontmost: @escaping @Sendable () -> pid_t?, ownerAt: @escaping @Sendable (CGPoint) -> pid_t?,
            ownPanelHasKeyboard: @escaping @Sendable () -> Bool
        ) {
            self.frontmost = frontmost
            self.ownerAt = ownerAt
            self.ownPanelHasKeyboard = ownPanelHasKeyboard
        }

        /// No app in front, no windows, no own panel (tests of takeover mode).
        public static let none = Desktop(frontmost: { nil }, ownerAt: { _ in nil }, ownPanelHasKeyboard: { false })
    }

    public private(set) var arbiter: InputArbiter
    public var filter: OwnShortcutFilter
    /// The island's frames (one per screen it shows on), Quartz global points.
    public var islandAreas: [CGRect] = []
    public var task = TaskContext()
    public private(set) var tolerance: PointerTolerance

    public init(tolerance: PointerTolerance = .standard, shortcuts: Set<Shortcut> = []) {
        self.tolerance = tolerance
        arbiter = InputArbiter(tolerance: tolerance.effective(for: TaskContext().mode))
        filter = OwnShortcutFilter(shortcuts: shortcuts)
    }

    /// The sensitivity setting (sensitive, standard, assistive devices).
    public mutating func setTolerance(_ t: PointerTolerance) {
        tolerance = t
        arbiter.apply(t.effective(for: task.mode))
    }

    public mutating func setTask(_ t: TaskContext) {
        let modeChanged = t.mode != task.mode
        task = t
        if modeChanged { arbiter.apply(tolerance.effective(for: t.mode)) }
    }

    /// A new task: Esc twice may stop it again.
    public mutating func resetStop() { arbiter.killSwitch.reset() }

    public func onIsland(_ e: ObservedInput) -> Bool {
        guard e.kind.isPointer, let x = e.x, let y = e.y else { return false }
        let p = CGPoint(x: x, y: y)
        return islandAreas.contains { $0.contains(p) }
    }

    public mutating func observe(_ e: ObservedInput, desktop: Desktop) -> Outcome {
        if e.isOurs { return .none }
        if onIsland(e) { return .none }
        return decide(filter.filter(e), desktop: desktop)
    }

    /// Modifier presses held back too long for a shortcut, decided now.
    public mutating func expire(now: Double, desktop: Desktop) -> Outcome {
        decide(filter.takeExpired(now: now), desktop: desktop)
    }

    private mutating func decide(_ events: [ObservedInput], desktop: Desktop) -> Outcome {
        var outcome = Outcome.none
        for e in events {
            let busy = task.state.userInputMeansTakeover && aimedAtTask(e, desktop: desktop)
            switch arbiter.observe(e, agentBusy: busy) {
            case .killAll: return .stopAll
            case .interrupt: outcome = .takeover
            case .ignore: break
            }
        }
        return outcome
    }

    /// Whether `e` can mean the user took over the task's input.
    private func aimedAtTask(_ e: ObservedInput, desktop: Desktop) -> Bool {
        let keyboard = e.kind == .keyDown || e.kind == .keyUp || e.kind == .flagsChanged
        if keyboard, desktop.ownPanelHasKeyboard() { return false }
        guard task.mode == .background else { return true }
        // Background: the user works next to the task; only their input
        // into the target app pauses it.
        guard let target = task.target else { return false }
        switch e.kind {
        case .keyDown, .keyUp, .flagsChanged:
            return desktop.frontmost() == target
        case .mouseDown, .mouseDrag, .scroll:
            guard let x = e.x, let y = e.y else { return false }
            return desktop.ownerAt(CGPoint(x: x, y: y)) == target
        case .mouseMove, .mouseUp:
            return false
        }
    }
}

extension ObservedInput.Kind {
    var isPointer: Bool {
        switch self {
        case .mouseDown, .mouseUp, .mouseMove, .mouseDrag, .scroll: true
        case .keyDown, .keyUp, .flagsChanged: false
        }
    }
}
