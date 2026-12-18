// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import ApplicationServices
import CoreGraphics
import Foundation

/// Takeover mode: the real mouse (HID events) and keys sent to the target
/// process, for apps that ignore input sent to them in the background.
///
/// Before any event goes out:
/// - refusals that need no event come first (system chords given what is
///   held, text while cmd or control is held), so nothing moves or comes
///   forward for a line that would be refused anyway;
/// - the target must be the frontmost app: if it is not, it is asked once
///   to come forward and given at most `frontWait` (0.5 s);
/// - every point where the line presses, releases or scrolls must be on a
///   visible part of the target's windows. HID events land on whatever is on
///   top there, this app's own windows included, so anything else on top
///   refuses the line (`occluded`).
///
/// While the events go out, each key, typed chunk, press and scroll first
/// checks the target is still in front; if it left, nothing more is sent and
/// everything held is let go. A press without a point goes down where the
/// real pointer is, and that place is recorded, so a stop lets the button go
/// where it went down, not over whatever it was dragged onto.
///
/// `#N` lines and typing use accessibility first, as in background mode;
/// coordinate lines go straight to events.
///
/// Runs on the input queue, called by `MacInputBackend` after the permit,
/// mode, stop flag and target were checked.
final class TakeoverInput: TakeoverPath {
    let session: InputSession
    let env: InputEnvironment
    let takeover: TakeoverEnvironment
    let router: KeyRoutingPoster
    /// Session clock time something was first held; nil while nothing is.
    private(set) var heldSince: Double?
    /// The process the held keys and button belong to.
    private(set) var heldPID: pid_t?

    init(session: InputSession, env: InputEnvironment, takeover: TakeoverEnvironment, router: KeyRoutingPoster) {
        self.session = session
        self.env = env
        self.takeover = takeover
        self.router = router
    }

    private func ok(_ via: Via, _ detail: String? = nil, at t: Double? = nil) -> ActionResult {
        ActionResult(ok: true, detail: detail, via: via, postedAt: t ?? env.clock.now())
    }

    private func fail(_ code: FailureCode, _ detail: String? = nil, via: Via = .none) -> ActionResult {
        ActionResult(ok: false, code: code, detail: detail, via: via, postedAt: session.lastPostedAt)
    }

    func run(_ command: Command, target: TargetProcess, frame: Frame?, table: ElementTable?, axOnly: Bool) -> ActionResult {
        let pid = target.pid
        // A hold past its limit is let go before anything else is sent.
        _ = sweepHolds(lateBy: 0)
        if !session.held.isEmpty, session.heldTarget != .system || heldPID != pid {
            session.releaseAll()
            noteHolds(pid: nil, lateBy: 0)
            return fail(.staleTarget, "the target changed while keys were held; they were released")
        }
        defer { noteHolds(pid: pid, lateBy: 0) }
        if command.element != nil {
            return element(command, target: target, frame: frame, table: table, axOnly: axOnly)
        }
        switch command {
        case .type(let text):
            return type(text, target: target, into: nil)
        case .press, .click, .double, .move, .drag, .scroll, .hold, .release, .releaseAll, .holdMouse, .releaseMouse:
            return events(command, target: target, mapping: frame?.mapping)
        default:
            return fail(.unsupported, "not an input command")
        }
    }

    // MARK: - Holds

    /// Records when something became held (`lateBy`: how long ago it may
    /// have happened unseen), or forgets it once nothing is.
    private func noteHolds(pid: pid_t?, lateBy: Double) {
        if session.held.isEmpty {
            heldSince = nil
            heldPID = nil
            return
        }
        if heldSince == nil { heldSince = env.clock.now() - max(0, lateBy) }
        if let pid, heldPID == nil { heldPID = pid }
    }

    /// Lets go of everything held once it has been held `holdLimit` seconds,
    /// where it went down. Returns what was let go and the session clock
    /// time of the next deadline (nil while nothing is held).
    func sweepHolds(lateBy: Double) -> HoldSweep {
        noteHolds(pid: nil, lateBy: lateBy)
        guard let since = heldSince else { return HoldSweep(released: [], deadline: nil) }
        let deadline = since + takeover.holdLimit
        // A microsecond of slack for clock arithmetic.
        guard env.clock.now() + 1e-6 >= deadline else { return HoldSweep(released: [], deadline: deadline) }
        env.injected.begin()
        defer { env.injected.end() }
        let names = session.releaseAll()
        noteHolds(pid: nil, lateBy: 0)
        return HoldSweep(released: names, deadline: nil)
    }

    // MARK: - Events

    private func events(_ command: Command, target: TargetProcess, mapping: Mapping?) -> ActionResult {
        var planHeld = session.held
        var planned: [OSEvent]
        do {
            planned = try EventPlanner.plan(command, mapping: mapping, held: &planHeld)
        } catch {
            return fail(.notFound, error == .noMapping ? "no frame to map the point" : "unknown key")
        }
        if planned.isEmpty { return ok(.none) }
        // A press without a point goes down where the real pointer is; with
        // the point written in, a stop lets go exactly there.
        if planned.contains(where: { $0.kind == .mouseDown && $0.x == nil }) {
            guard let here = settledPointer() else {
                return fail(.staleTarget, "the pointer is not where the last move put it; nothing was pressed")
            }
            planned = planned.map { e in
                guard e.kind == .mouseDown, e.x == nil else { return e }
                var pinned = e
                pinned.x = Double(here.x)
                pinned.y = Double(here.y)
                return pinned
            }
        }
        return post(planned, target: target)
    }

    /// Where the real pointer is, for a press without a point.
    ///
    /// A move sent to the event stream reaches the real pointer a little
    /// later (often 100 ms or more), so right after this path moved it the
    /// pointer can still read where it was before, and a press there would
    /// land on whatever is at the old place. So after a move of ours this
    /// waits up to `pointerWait` for the pointer to arrive at that point. If
    /// it never does (something else moved it), nil: nothing is pressed.
    private func settledPointer() -> CGPoint? {
        guard let sent = session.lastPoint[.system] else { return takeover.pointer() }
        let deadline = env.clock.now() + takeover.pointerWait
        while true {
            let p = takeover.pointer()
            if abs(p.x - sent.x) <= 1, abs(p.y - sent.y) <= 1 { return p }
            if env.stop.isStopped || env.clock.now() >= deadline { return nil }
            env.blockingSleep(takeover.frontPoll)
        }
    }

    /// Why `planned` would be refused on its way out given what is held, or nil.
    static func refusal(_ planned: [OSEvent], held: HeldState, appOnly: Bool) -> InputSession.Failure? {
        var keys = held.keys
        for e in planned {
            switch e.kind {
            case .keyDown:
                guard let key = e.key else { continue }
                if let why = SystemChords.refusal(keys + [key], appOnly: appOnly) { return .refusedChord(why) }
                if !keys.contains(key) { keys.append(key) }
            case .keyUp:
                keys.removeAll { $0 == e.key }
            case .unicode:
                if SystemChords.holdsShortcutModifier(keys) || e.flags & SystemChords.shortcutFlags != 0 { return .modifiedType }
            default:
                break
            }
        }
        return nil
    }

    /// Events that act where they land: each first checks the target is in front.
    private static func needsFront(_ e: OSEvent) -> Bool {
        switch e.kind {
        case .keyDown, .unicode, .mouseDown, .scroll: true
        default: false
        }
    }

    private static func pressesOrScrolls(_ planned: [OSEvent]) -> Bool {
        planned.contains { $0.kind == .mouseDown || $0.kind == .scroll || ($0.kind == .mouseUp && $0.x != nil) }
    }

    private func isFront(_ pid: pid_t) -> Bool { takeover.frontmostPID() == pid }

    enum Forward: Equatable {
        case front, notFront, stopped
    }

    /// Asks the target once to come forward and waits up to `frontWait`.
    func bringForward(_ pid: pid_t) -> Forward {
        if isFront(pid) { return .front }
        takeover.activate(pid)
        let deadline = env.clock.now() + takeover.frontWait
        while true {
            if env.stop.isStopped { return .stopped }
            if isFront(pid) { return .front }
            if env.clock.now() >= deadline { return .notFront }
            env.blockingSleep(takeover.frontPoll)
        }
    }

    /// Checks, brings the target forward, and posts `planned`.
    private func post(_ planned: [OSEvent], target: TargetProcess) -> ActionResult {
        if planned.isEmpty { return ok(.none) }
        let pid = target.pid
        let appOnly = takeover.keysStayInApp()
        if let why = Self.refusal(planned, held: session.held, appOnly: appOnly) {
            return fail(why.code, why.detail)
        }
        // Letting go never waits for anything: no front check, no window check.
        let onlyReleases = planned.allSatisfy { $0.isRelease || $0.kind == .sleep }
        if !onlyReleases {
            switch bringForward(pid) {
            case .front: break
            case .stopped: return fail(.cancelled, "stopped")
            case .notFront: return fail(.targetNotFrontmost, "the target app did not come to the front")
            }
            if Self.pressesOrScrolls(planned) {
                let stack = WindowStack.clickStack(env.windows(), target: pid, own: env.ownPID, ownBlocks: true)
                let p = takeover.pointer()
                if let off = CaptureSource.offTarget(planned, stack: stack, pointer: (Double(p.x), Double(p.y))) {
                    return fail(
                        .occluded,
                        off.blocker == nil
                            ? "that point is not on a visible part of the target app's windows"
                            : "blocked by another app's window")
                }
            }
        }
        router.route(keysTo: pid)
        let t = env.clock.now()
        let before = session.postedCount
        for e in planned {
            if !onlyReleases, Self.needsFront(e), !isFront(pid) {
                session.releaseAll()
                return fail(
                    .targetNotFrontmost, "the target app left the front; nothing more was sent and held input was released",
                    via: session.postedCount > before ? .takeover : .none)
            }
            do {
                try session.postAll([e], to: .system, appOnly: appOnly)
            } catch {
                return fail(error.code, error.detail, via: session.postedCount > before ? .takeover : .none)
            }
        }
        return ok(.takeover, at: t)
    }

    // MARK: - Typing

    /// Types `text` into `explicit` (a `type #N` field) or the focused text
    /// element: accessibility first, then Unicode key events to the target.
    private func type(_ text: String, target: TargetProcess, into explicit: (any AXInputNode)?) -> ActionResult {
        let pid = target.pid
        if SystemChords.holdsShortcutModifier(session.held.keys) {
            return fail(.denied, InputSession.Failure.modifiedType.detail)
        }
        var field: (any AXInputNode)?
        if env.useAccessibility {
            let focused = env.accessibility(pid).focused.flatMap { $0.isText && $0.pid == pid ? $0 : nil }
            field = explicit ?? focused
            if let field {
                let sleep = env.blockingSleep
                let settle = TextSettle(timeout: env.textSettle, sleep: { sleep($0) })
                let t = env.clock.now()
                switch TextEntry.insert(text, into: AXTextField(field), settle: settle) {
                case .verified(let selected):
                    return ok(.accessibility, selected ? "inserted" : "value set", at: t)
                case .unverified:
                    return fail(
                        .replacementUnverified, "the app took the text but it could not be read back; not typed again",
                        via: .accessibility)
                case .notPossible:
                    break
                }
            }
        }
        let readable = field.flatMap { $0.isSecure ? nil : $0 }
        let before = readable?.value
        var held = session.held
        let planned = (try? EventPlanner.plan(Command.type(text), mapping: nil, held: &held)) ?? []
        let sent = post(planned, target: target)
        guard sent.ok else { return sent }
        if let readable, let before {
            let f = AXTextField(readable)
            let sleep = env.blockingSleep
            let settle = TextSettle(timeout: env.textSettle, sleep: { sleep($0) })
            if settle.wait(f, until: { TextEntry.didInsert(text, before: before, after: $0, requireCountIncrease: true) }) != nil {
                return ok(.takeover, "typed", at: sent.postedAt)
            }
            if f.readValue() == before {
                return fail(.noVisibleChange, "the keys were sent but the field did not change", via: .takeover)
            }
            return fail(.replacementUnverified, "keys were sent but the field shows something else; not typed again", via: .takeover)
        }
        return ok(.takeover, "typed; the field could not be read back", at: sent.postedAt)
    }

    // MARK: - Element commands (press #N, focus #N, type #N "...")

    private func element(_ command: Command, target: TargetProcess, frame: Frame?, table: ElementTable?, axOnly: Bool) -> ActionResult {
        let pid = target.pid
        guard let ref = command.element, let table, let frame else {
            return fail(.notFound, "element commands need the element table and frame they were planned on")
        }
        guard ref.table == table.id else { return fail(.staleTarget, "planned on another element table") }
        guard let info = table[ref.number] else { return fail(.notFound, "no #\(ref.number) in the element table") }
        if case .pointElement = command { return ok(.none) }
        guard env.useAccessibility else { return fail(.accessibilityFailed, "accessibility is off") }
        let node: any AXInputNode
        switch env.locator.locate(info, mapping: frame.mapping, app: env.accessibility(pid), pid: pid) {
        case .success(let found): node = found
        case .failure(.stale(let why)): return fail(.staleTarget, why)
        case .failure(.missing(let why)): return fail(.notFound, why)
        }
        if case .focusElement = command {
        } else if !node.enabled {
            return fail(.unsupported, "the element is disabled")
        }
        // The real pointer at the element's centre, for elements without the action.
        func atCenter() -> ActionResult {
            if axOnly { return fail(.accessibilityFailed, "accessibility could not do it; nothing was clicked") }
            let c = info.rect.center
            return events(.click(x: c.x, y: c.y, button: .left, count: 1), target: target, mapping: frame.mapping)
        }
        let t = env.clock.now()
        switch command {
        case .pressElement:
            if node.isText {
                if node.setFocused() == .done { return ok(.accessibility, "focused", at: t) }
            } else if node.actions.contains(kAXPressAction) {
                switch node.perform(kAXPressAction) {
                case .done: return ok(.accessibility, "pressed", at: t)
                // Pressed or not, it is never pressed again another way.
                case .ambiguous: return ok(.accessibility, "pressed; the app did not answer in time", at: t)
                case .refused: break
                }
            }
            return atCenter()
        case .focusElement:
            if node.setFocused() == .done { return ok(.accessibility, "focused", at: t) }
            return atCenter()
        case .typeElement(_, let text):
            if node.setFocused() != .done {
                let clicked = atCenter()
                guard clicked.ok else { return clicked }
            }
            return type(text, target: target, into: node.isText ? node : nil)
        default:
            return fail(.unsupported, "not an element command")
        }
    }
}

/// What one look at the held keys and button found.
struct HoldSweep: Sendable, Equatable {
    /// Names let go because they were held too long (empty if none).
    var released: [String]
    /// Session clock time the current hold reaches its limit; nil while nothing is held.
    var deadline: Double?
}
