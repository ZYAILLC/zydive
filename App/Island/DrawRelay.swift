import AppCore
import AppKit
import MacBridge
import Synchronization

/// Puts the drawings a task, a live conversation or another AI tool sends
/// (`EngineEvent.draw`) on the drawing overlay: guide mode's marks, `point`
/// lines, answer cards, and the indicator pointer where a background action
/// lands. Shows only; nothing here clicks or types. A new task starts with a
/// clean overlay; stopping, failing, the island closing, Esc and the stop
/// switch clear it.
@MainActor
final class DrawRelay {
    let overlay: DrawOverlay
    private let locator: any DrawWindowLocator
    private var stopToken: StopSwitch.Token?

    init(
        overlay: DrawOverlay = DrawOverlay(), locator: any DrawWindowLocator = LiveWindowLocator(),
        stopSwitch: StopSwitch? = .shared
    ) {
        self.overlay = overlay
        self.locator = locator
        // Esc twice, Stop and quitting: the stop sequence's drawing stage.
        stopToken = stopSwitch?.register(.clearDrawings) { [weak self] in
            await MainActor.run { self?.clearByUser() }
        }
    }

    /// Marks are shown strictly in order: a drawing still being placed is
    /// never overtaken by a later `clear`.
    private var last: Task<Void, Never>?

    func handle(_ event: EngineEvent) {
        switch event {
        case .draw(let op):
            enqueue(OverlayMark(op))
        case .state(.starting):
            enqueue(.clear)
        case .finished(let outcome) where outcome.state != .done:
            enqueue(.clear)
        default:
            break
        }
    }

    /// The island closed: nothing stays drawn.
    func clear() {
        enqueue(.clear)
    }

    /// Esc or the stop switch: everything goes, and a model that drew it
    /// hears that the user cleared it.
    func clearByUser() {
        let previous = last
        let overlay = overlay
        last = Task { @MainActor in
            await previous?.value
            overlay.clear(byUser: true)
        }
    }

    /// A background action lands at `p` (global points): the indicator
    /// pointer shows it; the user's own pointer does not move.
    func showClick(at p: ScreenPoint) {
        overlay.showClick(at: CGPoint(x: p.x, y: p.y))
    }

    private func enqueue(_ mark: OverlayMark) {
        if case .none = mark { return }
        let previous = last
        let overlay = overlay
        let locator = locator
        last = Task { @MainActor in
            await previous?.value
            await Self.show(mark, on: overlay, locator: locator)
        }
    }

    private static func show(_ mark: OverlayMark, on overlay: DrawOverlay, locator: any DrawWindowLocator) async {
        switch mark {
        case .draw(let command, let mapping, let element, let pid):
            let rect = element.map { CGRect(x: $0.minX, y: $0.minY, width: $0.maxX - $0.minX, height: $0.maxY - $0.minY) }
            // The password fields of the app drawn on (or the one in front):
            // nothing is drawn over one.
            let fieldsOf = pid ?? DrawSecureFields.frontPID
            // A drawing on an element follows the element's window. Both are
            // read off the main thread (accessibility and the window list
            // answer synchronously).
            let (window, fields): ((any DrawFollowTarget)?, [CGRect]) = await Task.detached {
                let window = rect.flatMap { locator.window(at: CGPoint(x: $0.midX, y: $0.midY), pid: pid) }
                return (window, fieldsOf.map { DrawSecureFields.frames(pid: $0) } ?? [])
            }.value
            overlay.secureFields = { fields }
            let target = DrawTarget(mapping: mapping, element: rect, window: window, pid: pid)
            _ = try? await overlay.draw(command, on: target)
        case .point(let p, let label):
            try? overlay.point(at: CGPoint(x: p.x, y: p.y), label: label)
        case .clear:
            overlay.clear(byUser: false)
        case .none:
            break
        }
    }
}

/// The input backend with the indicator pointer: before a background
/// action is handed on, `show` hears where it lands (`ClickMark`). Every
/// call goes to `inner` unchanged; the permit is redeemed there.
final class ClickShownInput: InputBackend {
    let inner: any InputBackend
    private let show = Mutex<(@Sendable (ScreenPoint) -> Void)?>(nil)

    init(_ inner: any InputBackend) { self.inner = inner }

    /// Where shown actions go (the drawing overlay); nil shows nothing.
    func setShow(_ show: (@Sendable (ScreenPoint) -> Void)?) {
        self.show.withLock { $0 = show }
    }

    func perform(
        _ line: ParsedLine, permit: ExecutionPermit, target: TargetProcess, frame: Frame?, table: ElementTable?,
        mode: RunMode, axOnly: Bool
    ) async -> ActionResult {
        // Takeover moves the real pointer; dry runs and guide never act.
        if mode == .background, let p = ClickMark.point(of: line.command, frame: frame, table: table),
            let show = show.withLock({ $0 })
        {
            show(p)
        }
        return await inner.perform(line, permit: permit, target: target, frame: frame, table: table, mode: mode, axOnly: axOnly)
    }

    func releaseAll() async { await inner.releaseAll() }
    func stop() { inner.stop() }
    func resetStop() { inner.resetStop() }
}
