import AppCore
import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import MacBridge

/// Only the user's own click or ⌘Return answers a confirmation: never an
/// event this app posted, and nothing while the input path is acting.
/// The events here are built in memory and never posted.
@Suite struct ConfirmAnswerFilterTests {
    final class Clock: Sendable {
        let t = Mutex(100.0)
        func now() -> Double { t.withLock { $0 } }
        func advance(_ s: Double) { t.withLock { $0 += s } }
    }

    static func click(tagged: Bool) -> CGEvent? {
        let e = CGEvent(
            mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: 10, y: 10),
            mouseButton: .left)
        if tagged { e?.setIntegerValueField(.eventSourceUserData, value: InputEventTag.userData) }
        return e
    }

    @Test func aTaggedClickNeverAnswers() {
        let clock = Clock()
        let filter = ConfirmAnswerFilter(injected: InjectedInput(clock: { clock.now() }))
        #expect(filter.acceptsClick(Self.click(tagged: false)))
        #expect(!filter.acceptsClick(Self.click(tagged: true)))
    }

    @Test func nothingAnswersWhileTheInputPathActsAndShortlyAfter() {
        let clock = Clock()
        let injected = InjectedInput(clock: { clock.now() })
        let filter = ConfirmAnswerFilter(injected: injected)
        injected.begin()
        #expect(!filter.acceptsClick(Self.click(tagged: false)), "an untagged click while posting")
        #expect(!filter.acceptsShortcut(), "⌘Return while posting")
        injected.end()
        clock.advance(InjectedInput.grace / 2)
        #expect(!filter.acceptsShortcut(), "events of the input path may still be in flight")
        clock.advance(InjectedInput.grace)
        #expect(filter.acceptsShortcut())
        #expect(filter.acceptsClick(Self.click(tagged: false)))
    }

    @Test func aClickWithoutAnEventCountsAsTheUsersOnlyWhenNothingIsPosted() {
        let clock = Clock()
        let injected = InjectedInput(clock: { clock.now() })
        let filter = ConfirmAnswerFilter(injected: injected)
        #expect(filter.acceptsClick(nil))
        injected.begin()
        #expect(!filter.acceptsClick(nil))
    }
}
