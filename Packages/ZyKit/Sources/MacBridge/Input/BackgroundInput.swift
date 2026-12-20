// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import ApplicationServices
import CoreGraphics
import Foundation

/// Background mode: acts on the target app without moving the user's
/// pointer or changing the frontmost app.
///
/// Accessibility first (press, focus, write the selected text, set the
/// value, confirm or cancel), else input events sent to the target process
/// only (`CGEventPostToPid`). Before any pointer event the point must be on
/// a visible part of the target's windows: what the model saw there is what
/// gets the event. Keys never leave the target process, so system shortcuts
/// that would act outside it are refused.
///
/// Runs on the input queue, called by `MacInputBackend` after the permit,
/// mode, stop flag and target were checked.
final class BackgroundInput {
    let session: InputSession
    let env: InputEnvironment
    /// Element focused by the last click or `focus #N`, per process; `type`
    /// falls back to it when the app does not report its focus.
    private var lastFocused: (pid: pid_t, node: any AXInputNode)?
    /// A checked `press cmd+a`; only the very next command may use it.
    private(set) var selectedAll: SelectedAll?
    /// Where the last command went; held keys belong to it.
    private(set) var lastPID: pid_t?

    init(session: InputSession, env: InputEnvironment) {
        self.session = session
        self.env = env
    }

    private var settle: TextSettle {
        let sleep = env.blockingSleep
        return TextSettle(timeout: env.textSettle, sleep: { sleep($0) })
    }

    private func ok(_ via: Via, _ detail: String? = nil, at t: Double? = nil) -> ActionResult {
        ActionResult(ok: true, detail: detail, via: via, postedAt: t ?? env.clock.now())
    }

    private func fail(_ code: FailureCode, _ detail: String? = nil, via: Via = .none) -> ActionResult {
        ActionResult(ok: false, code: code, detail: detail, via: via, postedAt: session.lastPostedAt)
    }

    /// Forgets the selection and the remembered focus (stop, new task).
    func reset() {
        selectedAll = nil
        lastFocused = nil
    }

    func run(_ command: Command, target: TargetProcess, frame: Frame?, table: ElementTable?, axOnly: Bool) -> ActionResult {
        let pid = target.pid
        let selection = selectedAll
        selectedAll = nil
        if !session.held.isEmpty, let last = lastPID, last != pid {
            session.releaseAll()
            return fail(.staleTarget, "the target changed while keys were held; they were released")
        }
        lastPID = pid
        if command.element != nil {
            return element(command, pid: pid, frame: frame, table: table, axOnly: axOnly, selection: selection)
        }
        switch command {
        case .type(let text):
            if let selection {
                return replace(selection, text: text, pid: pid, requested: nil)
            }
            return type(text, pid: pid, into: nil)
        case .press(let keys):
            return press(keys, target: target)
        case .click, .double, .move, .drag, .scroll, .hold, .release, .releaseAll, .holdMouse, .releaseMouse:
            return pointerOrKeys(command, pid: pid, mapping: frame?.mapping, axOnly: axOnly)
        default:
            return fail(.unsupported, "not an input command")
        }
    }

    // MARK: - Pointer and held keys

    private func pointerOrKeys(_ command: Command, pid: pid_t, mapping: Mapping?, axOnly: Bool) -> ActionResult {
        var planHeld = session.held
        let planned: [OSEvent]
        do {
            planned = try EventPlanner.plan(command, mapping: mapping, held: &planHeld)
        } catch {
            return fail(.notFound, error == .noMapping ? "no frame to map the point" : "unknown key")
        }
        let target = PostTarget.process(pid)
        if planned.contains(where: { $0.kind == .mouseDown || $0.kind == .scroll || ($0.kind == .mouseUp && $0.x != nil) }) {
            let stack = WindowStack.clickStack(env.windows(), target: pid, own: env.ownPID, ownBlocks: false)
            // A press without a point goes down where the last move left it.
            let last = session.lastPoint[target].map { (x: Double($0.x), y: Double($0.y)) } ?? (x: -1e9, y: -1e9)
            if let off = CaptureSource.offTarget(planned, stack: stack, pointer: last) {
                return fail(
                    .occluded,
                    off.blocker == nil
                        ? "that point is not on a visible part of the target app's windows"
                        : "blocked by another app's window")
            }
        }
        if case .click(let x, let y, .left, 1) = command, env.useAccessibility, let m = mapping {
            let g = m.toGlobal(Double(x), Double(y))
            if let done = axClick(at: CGPoint(x: g.x, y: g.y), pid: pid) { return done }
        }
        if axOnly {
            switch command {
            case .click, .double, .drag, .holdMouse:
                return fail(.accessibilityFailed, "accessibility could not do it; nothing was clicked")
            default:
                break
            }
        }
        var scrollBefore: (point: CGPoint, position: (v: Double?, h: Double?))?
        if case .scroll = command, env.useAccessibility, let e = planned.first(where: { $0.kind == .scroll }), let x = e.x,
            let y = e.y
        {
            let p = CGPoint(x: x, y: y)
            if let pos = env.accessibility(pid).element(at: p)?.scrollPosition { scrollBefore = (p, pos) }
        }
        let t = env.clock.now()
        do {
            try session.postAll(planned, to: target, appOnly: true)
        } catch {
            return fail(error.code, error.detail, via: session.postedCount > 0 ? .events : .none)
        }
        if let before = scrollBefore, let e = planned.first(where: { $0.kind == .scroll }),
            scrollIgnored(before: before.position, at: before.point, pid: pid, dy: e.dy, dx: e.dx)
        {
            return fail(.needsTakeover, "the app did not scroll for events sent to it", via: .events)
        }
        return ok(planned.isEmpty ? .none : .events, at: t)
    }

    /// True when a scroll bar that could move did not move.
    private func scrollIgnored(before: (v: Double?, h: Double?), at p: CGPoint, pid: pid_t, dy: Int, dx: Int) -> Bool {
        // Negative lines scroll down or right (towards scroll bar value 1).
        let vertical = dy != 0
        let lines = vertical ? dy : dx
        func value(_ pos: (v: Double?, h: Double?)) -> Double? { vertical ? pos.v : pos.h }
        guard lines != 0, let start = value(before) else { return false }
        let atLimit = lines < 0 ? start >= 0.999 : start <= 0.001
        if atLimit { return false }
        let node = env.accessibility(pid).element(at: p)
        let polls = max(0, Int((env.textSettle * 100).rounded()))
        for attempt in 0...polls {
            if let pos = node?.scrollPosition, let now = value(pos), abs(now - start) > 1e-6 { return false }
            if attempt < polls { env.blockingSleep(0.01) }
        }
        return true
    }

    /// Presses a button-like element, focuses a text element or selects a
    /// table row under the point, through accessibility. nil when it has
    /// none of these (events next).
    ///
    /// Rows are selected this way because AppKit tables ignore a mouse
    /// press sent to an app that is not active: the event arrives, but no
    /// row is selected.
    private func axClick(at p: CGPoint, pid: pid_t) -> ActionResult? {
        let app = env.accessibility(pid)
        var node = app.elementOrDeepest(at: p)
        for _ in 0..<4 {
            guard let n = node, n.pid == pid else { break }
            if n.isText {
                let t = env.clock.now()
                guard n.setFocused() == .done else { return nil }
                lastFocused = (pid, n)
                return ok(.accessibility, "focused", at: t)
            }
            if AXRoles.press.contains(n.role), n.actions.contains(kAXPressAction) {
                let t = env.clock.now()
                switch n.perform(kAXPressAction) {
                case .done: return ok(.accessibility, "pressed", at: t)
                // Pressed or not, it is never pressed again another way.
                case .ambiguous: return ok(.accessibility, "pressed; the app did not answer in time", at: t)
                case .refused: return nil
                }
            }
            if AXRoles.rows.contains(n.role), n.isSettable(kAXSelectedAttribute) {
                let t = env.clock.now()
                switch n.select() {
                case .done: return ok(.accessibility, "selected", at: t)
                case .ambiguous: return ok(.accessibility, "selected; the app did not answer in time", at: t)
                case .refused: return nil
                }
            }
            node = n.parent
        }
        return nil
    }

    // MARK: - Keys

    static func isSelectAll(_ keys: [String], held: HeldState) -> Bool {
        held.isEmpty && keys.count == 2 && keys.contains("a") && (keys.contains("cmd") || keys.contains("rightcmd"))
    }

    private func press(_ keys: [String], target: TargetProcess) -> ActionResult {
        let pid = target.pid
        if let why = SystemChords.refusal(session.held.keys + keys, appOnly: true) {
            return fail(.denied, why.detail)
        }
        if env.useAccessibility {
            let app = env.accessibility(pid)
            if Self.isSelectAll(keys, held: session.held), let node = focusedText(app: app, pid: pid), !node.isSecure {
                let t = env.clock.now()
                let made = SelectedAll.make(field: AXTextField(node), pid: pid) { requested in
                    guard self.env.isAlive(target), let now = app.focused ?? self.lastFocused?.node,
                        now.same(node), now.isText, !now.isSecure, now.enabled
                    else { return false }
                    return requested.map { $0.same(now) } ?? true
                }
                switch made {
                case .success(let selection):
                    selectedAll = selection
                    return ok(.accessibility, "selected all", at: t)
                case .failure(.stale):
                    return fail(.staleTarget, "the field changed before everything could be selected")
                case .failure(.unverified):
                    return fail(.accessibilityFailed, "the selection could not be checked")
                }
            }
            if keys.count == 1, let action = ["return": kAXConfirmAction, "escape": kAXCancelAction][keys[0]],
                let focused = app.focused, focused.pid == pid, focused.actions.contains(action)
            {
                let t = env.clock.now()
                switch focused.perform(action) {
                case .done: return ok(.accessibility, "confirmed", at: t)
                case .ambiguous: return ok(.accessibility, "confirmed; the app did not answer in time", at: t)
                case .refused: break
                }
            }
        }
        return pointerOrKeys(.press(keys: keys), pid: pid, mapping: nil, axOnly: false)
    }

    private func focusedText(app: any AXInputNode, pid: pid_t) -> (any AXInputNode)? {
        let remembered = lastFocused.flatMap { $0.pid == pid ? $0.node : nil }
        return [app.focused, remembered].compactMap { $0 }.first { $0.isText && $0.pid == pid }
    }

    // MARK: - Typing

    /// Types `text` into `explicit` (a `type #N` field) or the focused text
    /// element: accessibility first, then Unicode key events to the process.
    private func type(_ text: String, pid: pid_t, into explicit: (any AXInputNode)?) -> ActionResult {
        if SystemChords.holdsShortcutModifier(session.held.keys) {
            return fail(.denied, InputSession.Failure.modifiedType.detail)
        }
        var field: (any AXInputNode)?
        var keysFirst = false
        if env.useAccessibility {
            field = explicit ?? focusedText(app: env.accessibility(pid), pid: pid)
            keysFirst = field.map { Self.inToolbar($0) && !$0.isSecure } ?? false
            if let field, !keysFirst, let done = write(text, into: field) { return done }
        }
        // Key events. Characters go as Unicode strings, so an input method
        // (Pinyin, Wubi) has nothing to compose and the text arrives as is.
        let readable = field.flatMap { $0.isSecure ? nil : $0 }
        let before = readable?.value
        var held = session.held
        let planned = (try? EventPlanner.plan(Command.type(text), mapping: nil, held: &held)) ?? []
        let t = env.clock.now()
        do {
            try session.postAll(planned, to: .process(pid), appOnly: true)
        } catch {
            return fail(error.code, error.detail, via: session.postedCount > 0 ? .events : .none)
        }
        if let readable, let before {
            let f = AXTextField(readable)
            if settle.wait(f, until: { TextEntry.didInsert(text, before: before, after: $0, requireCountIncrease: true) }) != nil {
                return ok(.events, "typed", at: t)
            }
            if f.readValue() == before {
                // Nothing arrived, so writing the text cannot double it.
                if keysFirst, let done = write(text, into: readable) { return done }
                return fail(.needsTakeover, "the app ignored the keys sent to it", via: .events)
            }
            return fail(.replacementUnverified, "keys were sent but the field shows something else; not typed again", via: .events)
        }
        return ok(.events, "typed; the field could not be read back", at: t)
    }

    /// Writes `text` through accessibility. nil when the element takes no
    /// such writes (keys are next).
    private func write(_ text: String, into field: any AXInputNode) -> ActionResult? {
        let t = env.clock.now()
        switch TextEntry.insert(text, into: AXTextField(field), settle: settle) {
        case .verified(let selected):
            return ok(.accessibility, selected ? "inserted" : "value set", at: t)
        case .unverified:
            return fail(
                .replacementUnverified, "the app took the text but it could not be read back; not typed again",
                via: .accessibility)
        case .notPossible:
            return nil
        }
    }

    /// A text field in a window's toolbar, outside any web page: a
    /// browser's address bar, a search field. Chrome shows text written
    /// there through accessibility but does not take it as typed, so Return
    /// then loads nothing; such fields get keys first.
    static func inToolbar(_ node: any AXInputNode) -> Bool {
        var up = node.parent
        for _ in 0..<8 {
            guard let n = up else { return false }
            if n.role == "AXWebArea" || n.role == kAXWindowRole { return false }
            if n.role == kAXToolbarRole { return true }
            up = n.parent
        }
        return false
    }

    private func replace(_ selection: SelectedAll, text: String, pid: pid_t, requested: (any AXInputNode)?) -> ActionResult {
        guard env.useAccessibility, session.held.isEmpty else {
            return fail(.staleTarget, "the selection is gone")
        }
        if let node = requested ?? focusedText(app: env.accessibility(pid), pid: pid), Self.inToolbar(node), !node.isSecure,
            let done = replaceWithKeys(selection, text: text, pid: pid, requested: requested)
        {
            return done
        }
        let t = env.clock.now()
        switch selection.replace(with: text, pid: pid, requested: requested, settle: settle) {
        case .success(let selected):
            return ok(.accessibility, selected ? "replaced" : "value set", at: t)
        case .failure(.stale):
            return fail(.staleTarget, "the field or its selection changed")
        case .failure(.unverified):
            return fail(
                .replacementUnverified, "the replacement could not be read back; not typed again", via: .accessibility)
        }
    }

    /// Types over a checked selection with keys sent to the process. nil
    /// when the keys changed nothing (the accessibility write is next).
    private func replaceWithKeys(
        _ selection: SelectedAll, text: String, pid: pid_t, requested: (any AXInputNode)?
    ) -> ActionResult? {
        guard selection.holds(pid: pid, requested: requested) else {
            return fail(.staleTarget, "the field or its selection changed")
        }
        var held = session.held
        let planned = (try? EventPlanner.plan(Command.type(text), mapping: nil, held: &held)) ?? []
        let t = env.clock.now()
        do {
            try session.postAll(planned, to: .process(pid), appOnly: true)
        } catch {
            return fail(error.code, error.detail, via: session.postedCount > 0 ? .events : .none)
        }
        // An address bar may complete what was typed, so the start counts.
        let expected = TextEntry.normalize(text)
        if settle.wait(selection.field, until: { TextEntry.normalize($0).hasPrefix(expected) }) != nil {
            return ok(.events, "replaced", at: t)
        }
        if selection.unchanged { return nil }
        return fail(.replacementUnverified, "keys were sent but the field shows something else; not typed again", via: .events)
    }

    // MARK: - Element commands (press #N, focus #N, type #N "...")

    private func element(
        _ command: Command, pid: pid_t, frame: Frame?, table: ElementTable?, axOnly: Bool, selection: SelectedAll?
    ) -> ActionResult {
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
        func focus() -> Bool {
            guard node.setFocused() == .done else { return false }
            lastFocused = (pid, node)
            return true
        }
        // The pixel path at the element's centre, for elements without the action.
        func atCenter() -> ActionResult {
            if axOnly { return fail(.accessibilityFailed, "accessibility could not do it; nothing was clicked") }
            let c = info.rect.center
            return pointerOrKeys(.click(x: c.x, y: c.y, button: .left, count: 1), pid: pid, mapping: frame.mapping, axOnly: false)
        }
        let t = env.clock.now()
        switch command {
        case .pressElement:
            if node.isText {
                if focus() { return ok(.accessibility, "focused", at: t) }
            } else if node.actions.contains(kAXPressAction) {
                switch node.perform(kAXPressAction) {
                case .done: return ok(.accessibility, "pressed", at: t)
                case .ambiguous: return ok(.accessibility, "pressed; the app did not answer in time", at: t)
                case .refused: break
                }
            }
            return atCenter()
        case .focusElement:
            if focus() { return ok(.accessibility, "focused", at: t) }
            return atCenter()
        case .typeElement(_, let text):
            if let selection {
                return replace(selection, text: text, pid: pid, requested: node)
            }
            if !focus() {
                let clicked = atCenter()
                guard clicked.ok else { return clicked }
            }
            return type(text, pid: pid, into: node.isText ? node : nil)
        default:
            return fail(.unsupported, "not an element command")
        }
    }
}
