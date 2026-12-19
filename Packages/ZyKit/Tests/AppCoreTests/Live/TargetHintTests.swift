import Foundation
import Testing

@testable import AppCore

/// Several elements fit a description equally well (a sidebar button, a
/// field and its button all say "搜索"): the lines around the target choose.
@Suite struct TargetHintTests {
    typealias M = TargetMatcher

    static func query(_ text: String, _ table: ElementTable, _ hint: M.Hint = .none) -> Int? {
        M.match(TargetQuery(text), among: table.ordered, hint: hint)?.element.id
    }

    @Test func typingNextPicksTheField() {
        for chinese in [false, true] {
            let screen = TargetButtonListTests.screen(caption: nil, chinese: chinese)
            let word = chinese ? "搜索" : "Search"
            // Without a hint the higher one (the sidebar button) wins, as before.
            #expect(Self.query(word, screen) == 1)
            #expect(Self.query(word, screen, M.Hint(typedInto: true)) == 10)
        }
    }

    @Test func afterTypingTheButtonBesideTheFieldWins() {
        let screen = TargetButtonListTests.screen(caption: nil, chinese: true)
        let field = screen.ordered.first { $0.id == 10 }!.rect
        #expect(Self.query("搜索", screen, M.Hint(near: field)) == 11)
    }

    @Test func aHintNeverBeatsABetterMatch() {
        let screen = TargetButtonListTests.screen(caption: nil)
        // "Search button" fits the buttons better than the field.
        let id = Self.query("Search button", screen, M.Hint(typedInto: true))
        #expect(id != 10)
    }

    @Test func whichClicksAreFollowedByTyping() {
        let t = LiveToolbox.typesNext
        #expect(t(["click @\"Search\"", "press cmd+a", "type \"Jev\""], 0))
        #expect(t(["click @\"Search\"", "wait 300", "type \"Jev\""], 0))
        #expect(!t(["click @\"Search\"", "click @\"first result\""], 0))
        #expect(!t(["click @\"Search\"", "type @\"Name\" \"Jev\""], 0))
        #expect(!t(["click @\"Search\""], 0))
        #expect(t(["type @\"Search\" \"Jev\""], 0))
        #expect(!t(["type \"Jev\""], 0))
    }
}
