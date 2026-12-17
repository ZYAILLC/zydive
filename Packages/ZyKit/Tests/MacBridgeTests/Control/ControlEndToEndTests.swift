import AppCore
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import MacBridge

/// The real event tap, hot keys and secure input. Off unless
/// `ZY_LIVE_TESTS=1`: they create a session event tap (it sees the user's
/// input while it runs; nothing is stored), register a global shortcut and
/// post a few tagged events (a pointer "move" to where the pointer already
/// is, and ⌃⌥⇧⌘F19, which nothing uses). Run them with
/// `ZY_LIVE_TESTS=1 scripts/e2e.sh` (or `--filter ControlEndToEndTests`) when the Mac is free.
@Suite(.serialized, .liveExclusive) struct ControlEndToEndTests {
    static let available: Bool = {
        guard LiveTests.ready("ControlEndToEndTests") else { return false }
        let access = ListenAccess.current()
        print("MEASURED listen access: inputMonitoring=\(access.inputMonitoring) accessibility=\(access.accessibility)")
        guard access.canWatchKeys, CGPreflightPostEventAccess() else {
            printSkipped("ControlEndToEndTests", reason: "neither Input Monitoring nor Accessibility is granted to the test process")
            return false
        }
        return true
    }()

    /// What a real tap saw: event type and source user data.
    final class Seen: Sendable {
        private let list = Mutex<[(CGEventType, Int64, UInt16)]>([])
        func add(_ t: CGEventType, _ e: CGEvent) {
            let code = UInt16(e.getIntegerValueField(.keyboardEventKeycode))
            list.withLock { $0.append((t, e.getIntegerValueField(.eventSourceUserData), code)) }
        }
        func contains(_ type: CGEventType, tag: Int64, code: UInt16? = nil) -> Bool {
            list.withLock { $0.contains { $0.0 == type && $0.1 == tag && (code == nil || $0.2 == code) } }
        }
        var disabled: Bool {
            list.withLock { $0.contains { $0.0 == .tapDisabledByTimeout || $0.0 == .tapDisabledByUserInput } }
        }
    }

    func waitUntil(_ seconds: Double = 1.5, _ done: () -> Bool) async throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return done()
    }

    /// The listen-only tap is created and sees the events this app posts,
    /// still carrying the tag, so they are never taken for the user's.
    @Test(.enabled(if: Self.available)) func aRealTapSeesOurEventsWithTheirTag() async throws {
        let seen = Seen()
        let tap = try #require(QuartzEventTaps().makeListenOnlyTap(mask: UserInputTap.mask) { seen.add($0, $1) })
        defer { tap.invalidate() }
        let here = CGEvent(source: nil)?.location ?? .zero
        let poster = CGEventPoster(stop: InputStopSignal(), layout: KeyboardLayout(table: [:]), windows: { [] })
        try poster.post(OSEvent(.mouseMove, x: here.x, y: here.y), to: .system)
        #expect(try await waitUntil { seen.contains(.mouseMoved, tag: InputEventTag.userData) })
        let o = UserInputTap.observe(.mouseMoved, try #require(CGEvent(source: nil)), time: 0)
        #expect(o?.isOurs == false)  // an untagged event is the user's
    }

    /// Secure input: does the tap still see keys, and do hot keys still fire?
    /// Prints MEASURED lines; physical Esc presses must still be checked by
    /// hand (synthetic events may be treated differently).
    @MainActor @Test(.enabled(if: Self.available)) func secureInputAgainstTheTapAndHotKeys() async throws {
        let seen = Seen()
        let tap = try #require(QuartzEventTaps().makeListenOnlyTap(mask: UserInputTap.mask) { seen.add($0, $1) })
        defer { tap.invalidate() }
        let keys = CarbonHotKeys()
        var fired = 0
        keys.onEvent = { _, pressed in if pressed { fired += 1 } }
        let unused = Shortcut(keyCode: 80, modifiers: [.control, .option, .shift, .cmd])  // ⌃⌥⇧⌘F19
        #expect(keys.register(unused, id: 99) == .registered)
        defer { keys.unregisterAll() }

        func press(_ s: Shortcut, tag: Bool) {
            for down in [true, false] {
                let e = SyntheticEvents.key(s.keyCode, down: down, flags: s.flags, tagged: tag)
                e.post(tap: .cghidEventTap)
            }
        }

        EnableSecureEventInput()
        defer { DisableSecureEventInput() }
        let secure = IsSecureEventInputEnabled()
        press(unused, tag: true)
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline, fired == 0 {
            _ = RunCurrentEventLoop(0.02)
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let tapSawKey = seen.contains(.keyDown, tag: InputEventTag.userData, code: unused.keyCode)
        print(
            "MEASURED secure input on=\(secure): tap saw key=\(tapSawKey), tap disabled=\(seen.disabled), "
                + "tap enabled now=\(tap.isEnabled), hot key fired=\(fired > 0)")
        #expect(secure)
    }
}
