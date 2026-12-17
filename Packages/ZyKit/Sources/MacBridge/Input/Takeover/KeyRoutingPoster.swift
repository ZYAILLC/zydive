// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation
import Synchronization

/// Sends key events meant for the HID stream to the target process instead.
///
/// In takeover the pointer is the real one (HID events), but keys go only
/// to the target process, so a panel that takes keyboard focus while the
/// target stays in front (app search, an emoji picker) never gets them. The
/// takeover path posts everything to `.system`, so the input session keeps
/// one place for what is held, and the button and keys are let go where they
/// went down. This poster then routes the key events to the process the
/// takeover path named last. Pointer events and everything sent to a
/// process pass through unchanged.
public final class KeyRoutingPoster: EventPosting {
    private let base: any EventPosting
    private let keyPID = Mutex<pid_t?>(nil)

    public init(base: any EventPosting) {
        self.base = base
    }

    /// Where key events for `.system` go from now on.
    public func route(keysTo pid: pid_t) { keyPID.withLock { $0 = pid } }

    /// The process key events go to, if any.
    public var keyTarget: pid_t? { keyPID.withLock { $0 } }

    public func post(_ e: OSEvent, to target: PostTarget) throws(PostError) {
        guard target == .system, e.isKey else {
            try base.post(e, to: target)
            return
        }
        guard let pid = keyTarget else {
            // A key never goes to whatever app happens to be in front. A
            // release without a target has nothing to let go of.
            if e.isRelease { return }
            throw .createFailed("key event without a target app")
        }
        try base.post(e, to: .process(pid))
    }
}
