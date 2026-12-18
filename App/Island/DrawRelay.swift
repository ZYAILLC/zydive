import AppCore
import AppKit
import MacBridge

/// Puts the drawings a task or another AI tool sends (`EngineEvent.draw`)
/// on the drawing overlay: guide mode's marks, `point` lines, answer cards.
/// Shows only; nothing here clicks or types. A new task starts with a clean
/// overlay, and stopping, failing or the island closing clears it.
@MainActor
final class DrawRelay {
    let overlay: DrawOverlay
    private let locator: any DrawWindowLocator

    init(overlay: DrawOverlay = DrawOverlay(), locator: any DrawWindowLocator = LiveWindowLocator()) {
        self.overlay = overlay
        self.locator = locator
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
            // A drawing on an element follows the element's window (found off
            // the main thread: the window list is read synchronously).
            let window: (any DrawFollowTarget)? = await Task.detached {
                rect.flatMap { locator.window(at: CGPoint(x: $0.midX, y: $0.midY), pid: pid) }
            }.value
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
