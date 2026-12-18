import AppCore
import CoreGraphics
import Foundation

/// Decides whether an answer to a confirmation on the island came from the
/// user. Input this app posts itself never answers: it carries
/// `InputEventTag`, and while the input path is acting (plus a short grace
/// for events still in flight) nothing that looks like a click or ⌘Return
/// counts either, tagged or not.
public struct ConfirmAnswerFilter: Sendable {
    let injected: InjectedInput

    public init(injected: InjectedInput = .shared) {
        self.injected = injected
    }

    /// A click on an island button, with the event that delivered it.
    public func acceptsClick(_ event: CGEvent?) -> Bool {
        !InjectedInput.isOurs(event) && !injected.posting
    }

    /// ⌘Return, delivered as a system hot key (there is no event to read).
    public func acceptsShortcut() -> Bool {
        !injected.posting
    }
}
