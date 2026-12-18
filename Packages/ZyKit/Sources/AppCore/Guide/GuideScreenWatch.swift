import Foundation

/// Waits, on the session clock, until the screen shows that the user did
/// something since `base` (see `GuideChangeRule`), then for the screen to
/// keep still (`settle`, at most `maxSettle`) so the next step is planned on
/// the settled screen. A change that is gone by then (a tooltip, a value
/// typed and taken back) does not count, and the wait goes on. Reads frames
/// and element tables only; it never acts.
struct GuideScreenWatch: Sendable {
    let frames: FrameStore
    let elements: ElementFeed?
    let clock: any SessionClock
    let rule: GuideChangeRule

    /// The change, or nil when the waiting task was cancelled first.
    func wait(base: Frame, table: ElementTable?) async -> GuideChange? {
        let tracker = GuideChangeTracker(base: base, table: table, before: await frames.recent, rule: rule)
        var version = await frames.version
        var checked = base.seq
        var found: GuideChange?
        var foundAt = 0.0
        var lastChangeAt = 0.0
        while !Task.isCancelled {
            for f in await frames.frames(after: checked) {
                checked = f.seq
                if let c = f.changed, !c.isEmpty { lastChangeAt = clock.now() }
                if found == nil, let c = tracker.observe(f) {
                    found = c
                    foundAt = clock.now()
                    lastChangeAt = foundAt
                }
            }
            if found == nil, let c = tracker.observe(table: await elements?.store.latest) {
                found = c
                foundAt = clock.now()
                lastChangeAt = foundAt
            }
            var timeout = rule.poll
            if let change = found {
                let now = clock.now()
                let left = min(lastChangeAt + rule.settle, foundAt + rule.maxSettle) - now
                if left <= 0 {
                    let latest = await frames.latest
                    let table = await elements?.store.latest
                    if tracker.stillShows(change, frame: latest, table: table) { return change }
                    found = nil
                } else {
                    timeout = left
                }
            }
            version = await frames.waitForUpdate(after: version, timeout: timeout)
        }
        return nil
    }
}
