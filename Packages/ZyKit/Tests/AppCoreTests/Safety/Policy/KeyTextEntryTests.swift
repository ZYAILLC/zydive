import Foundation
import Testing

@testable import AppCore

/// Key presses and holds that put characters into a password field ask like
/// typing does, whatever the "Ask me first" setting; keys that type nothing
/// and Command / Control shortcuts behave as before.
@Suite struct KeyTextEntryTests {
    static let password = Kit.focus("AXTextField", title: "Password", subrole: "AXSecureTextField")
    static let username = Kit.focus("AXTextField", title: "Username")

    /// Lines that type characters key by key, with Shift or Option, or by
    /// holding a character key.
    static let characterKeys = ["press h+u+n+t+e+r", "press shift+a+b", "hold a", "press option+p"]

    static func verdict(_ text: String, askMeFirst: Bool, focus: FocusInfo?, secureInput: Bool = false) async
        -> GateVerdict
    {
        await Kit.gate(ScriptedJudge(.score(0, .other)), askMeFirst: askMeFirst).assess(
            Kit.line(text), context: Kit.context(focus: focus, secureInput: secureInput))
    }

    // MARK: character keys into a password field

    @Test(arguments: KeyTextEntryTests.characterKeys)
    func characterKeysIntoAPasswordFieldAskWithAskMeFirstOff(_ text: String) async {
        let v = await Self.verdict(text, askMeFirst: false, focus: Self.password)
        #expect(v.askReason == .secureField, "\(text)")
        #expect(v.secure && v.kind == .credential, "\(text)")
        let request = ConfirmBuilder.request(for: v, appName: "Mail", now: 0, timeout: 30)
        #expect(request != nil && request?.preview == nil, "\(text)")
    }

    @Test(arguments: KeyTextEntryTests.characterKeys)
    func characterKeysWhileSecureInputIsOnAskWithAskMeFirstOff(_ text: String) async {
        let v = await Self.verdict(text, askMeFirst: false, focus: Self.username, secureInput: true)
        #expect(v.askReason == .secureField && v.secure, "\(text)")
    }

    @Test(arguments: KeyTextEntryTests.characterKeys)
    func characterKeysIntoAPasswordFieldAskWithAskMeFirstOn(_ text: String) async {
        let v = await Self.verdict(text, askMeFirst: true, focus: Self.password)
        #expect(v.askReason == .secureField && v.secure, "\(text)")
    }

    @Test func spaceDigitsAndPunctuationIntoAPasswordFieldAsk() async {
        for text in ["press space", "press 1+2+3", "press shift+1", "press fn+a", "press option+shift+k", "press ;"] {
            let v = await Self.verdict(text, askMeFirst: false, focus: Self.password)
            #expect(v.askReason == .secureField, "\(text)")
        }
    }

    @Test(arguments: KeyTextEntryTests.characterKeys)
    func characterKeysIntoAnOrdinaryFieldAreNotAPasswordAsk(_ text: String) async {
        let v = await Self.verdict(text, askMeFirst: false, focus: Self.username)
        #expect(v.askReason != .secureField && !v.secure, "\(text)")
    }

    // MARK: which keys count

    @Test func characterKeysCountAloneOrWithShiftOptionOrFn() {
        let typing: [Command] = [
            .press(keys: ["a"]), .press(keys: ["shift", "a"]), .press(keys: ["h", "u", "n", "t", "e", "r"]),
            .press(keys: ["shift", "a", "b"]), .press(keys: ["option", "p"]), .press(keys: ["rightoption", "e"]),
            .press(keys: ["space"]), .press(keys: ["7"]), .press(keys: ["/"]), .press(keys: ["return", "a"]),
            .press(keys: ["fn", "a"]), .hold(key: "a"), .hold(key: "space"), .hold(key: "."),
        ]
        for c in typing { #expect(SafetyGate.pressEntersText(c), "\(c)") }
    }

    @Test func pasteStillCounts() {
        let paste: [Command] = [
            .press(keys: ["cmd", "v"]), .press(keys: ["control", "v"]), .press(keys: ["cmd", "shift", "v"]),
            .press(keys: ["cmd", "option", "shift", "v"]), .press(keys: ["rightcmd", "v"]),
        ]
        for c in paste { #expect(SafetyGate.pressEntersText(c), "\(c)") }
    }

    @Test func keysThatTypeNothingAndShortcutsDoNotCount() {
        let none: [Command] = [
            .press(keys: ["return"]), .press(keys: ["shift", "return"]), .press(keys: ["tab"]),
            .press(keys: ["shift", "tab"]), .press(keys: ["left"]), .press(keys: ["right"]), .press(keys: ["up"]),
            .press(keys: ["down"]), .press(keys: ["option", "left"]), .press(keys: ["escape"]),
            .press(keys: ["delete"]), .press(keys: ["forwarddelete"]), .press(keys: ["f5"]), .press(keys: ["shift"]),
            .press(keys: ["cmd", "a"]), .press(keys: ["cmd", "c"]), .press(keys: ["cmd", "shift", "z"]),
            .press(keys: ["control", "a"]), .press(keys: ["rightcontrol", "e"]), .press(keys: ["cmd", "left"]),
            .hold(key: "shift"), .hold(key: "cmd"), .hold(key: "return"), .hold(key: "left"),
            .release(key: "a"), .type("a"),
        ]
        for c in none { #expect(!SafetyGate.pressEntersText(c), "\(c)") }
    }

    // MARK: nothing else changes

    /// Keys that type nothing and Command / Control shortcuts: the verdicts
    /// recorded before key-by-key typing counted as text entry, for an
    /// ordinary field and a password field, with "Ask me first" on and off.
    /// (Return in the password field asks because of the field's name.)
    static let unchanged: [(text: String, field: String, askMeFirst: Bool, expected: String)] = [
        ("press return", "plain", true, "ask(returnMaySend) step=name secure=false kind=send"),
        ("press shift+return", "plain", true, "ask(returnMaySend) step=name secure=false kind=send"),
        ("press tab", "plain", true, "allow step=commandTable secure=false kind=nil"),
        ("press shift+tab", "plain", true, "allow step=commandTable secure=false kind=nil"),
        ("press left", "plain", true, "allow step=commandTable secure=false kind=nil"),
        ("press right", "plain", true, "allow step=commandTable secure=false kind=nil"),
        ("press up", "plain", true, "allow step=commandTable secure=false kind=nil"),
        ("press down", "plain", true, "allow step=commandTable secure=false kind=nil"),
        ("press escape", "plain", true, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+a", "plain", true, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+c", "plain", true, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+z", "plain", true, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+shift+z", "plain", true, "allow step=judge secure=false kind=nil"),
        ("press cmd+left", "plain", true, "allow step=judge secure=false kind=nil"),
        ("press cmd+v", "plain", true, "allow step=judge secure=false kind=nil"),
        ("press control+a", "plain", true, "allow step=judge secure=false kind=nil"),
        ("press return", "plain", false, "allow step=askMeFirstOff secure=false kind=send"),
        ("press shift+return", "plain", false, "allow step=askMeFirstOff secure=false kind=send"),
        ("press tab", "plain", false, "allow step=commandTable secure=false kind=nil"),
        ("press shift+tab", "plain", false, "allow step=commandTable secure=false kind=nil"),
        ("press left", "plain", false, "allow step=commandTable secure=false kind=nil"),
        ("press right", "plain", false, "allow step=commandTable secure=false kind=nil"),
        ("press up", "plain", false, "allow step=commandTable secure=false kind=nil"),
        ("press down", "plain", false, "allow step=commandTable secure=false kind=nil"),
        ("press escape", "plain", false, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+a", "plain", false, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+c", "plain", false, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+z", "plain", false, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+shift+z", "plain", false, "allow step=judge secure=false kind=nil"),
        ("press cmd+left", "plain", false, "allow step=judge secure=false kind=nil"),
        ("press cmd+v", "plain", false, "allow step=judge secure=false kind=nil"),
        ("press control+a", "plain", false, "allow step=judge secure=false kind=nil"),
        ("press return", "password", true, "ask(riskyName(credential)) step=name secure=false kind=credential"),
        ("press shift+return", "password", true, "ask(riskyName(credential)) step=name secure=false kind=credential"),
        ("press tab", "password", true, "allow step=commandTable secure=false kind=nil"),
        ("press shift+tab", "password", true, "allow step=commandTable secure=false kind=nil"),
        ("press left", "password", true, "allow step=commandTable secure=false kind=nil"),
        ("press right", "password", true, "allow step=commandTable secure=false kind=nil"),
        ("press up", "password", true, "allow step=commandTable secure=false kind=nil"),
        ("press down", "password", true, "allow step=commandTable secure=false kind=nil"),
        ("press escape", "password", true, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+a", "password", true, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+c", "password", true, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+z", "password", true, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+shift+z", "password", true, "allow step=judge secure=false kind=nil"),
        ("press cmd+left", "password", true, "allow step=judge secure=false kind=nil"),
        ("press cmd+v", "password", true, "ask(secureField) step=name secure=true kind=credential"),
        ("press control+a", "password", true, "allow step=judge secure=false kind=nil"),
        ("press return", "password", false, "ask(riskyName(credential)) step=name secure=false kind=credential"),
        ("press shift+return", "password", false, "ask(riskyName(credential)) step=name secure=false kind=credential"),
        ("press tab", "password", false, "allow step=commandTable secure=false kind=nil"),
        ("press shift+tab", "password", false, "allow step=commandTable secure=false kind=nil"),
        ("press left", "password", false, "allow step=commandTable secure=false kind=nil"),
        ("press right", "password", false, "allow step=commandTable secure=false kind=nil"),
        ("press up", "password", false, "allow step=commandTable secure=false kind=nil"),
        ("press down", "password", false, "allow step=commandTable secure=false kind=nil"),
        ("press escape", "password", false, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+a", "password", false, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+c", "password", false, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+z", "password", false, "allow step=commandTable secure=false kind=nil"),
        ("press cmd+shift+z", "password", false, "allow step=judge secure=false kind=nil"),
        ("press cmd+left", "password", false, "allow step=judge secure=false kind=nil"),
        ("press cmd+v", "password", false, "ask(secureField) step=name secure=true kind=credential"),
        ("press control+a", "password", false, "allow step=judge secure=false kind=nil"),
    ]

    static func describe(_ v: GateVerdict) -> String {
        let decision = "\(v.decision)".replacingOccurrences(of: "AppCore.AskReason.", with: "")
            .replacingOccurrences(of: "AppCore.RiskKind.", with: "")
        return "\(decision) step=\(v.step) secure=\(v.secure) kind=\(v.kind.map { "\($0)" } ?? "nil")"
    }

    @Test func keysThatTypeNothingAndShortcutsDecideAsBefore() async {
        for row in Self.unchanged {
            let focus = row.field == "password" ? Self.password : Self.username
            let v = await Self.verdict(row.text, askMeFirst: row.askMeFirst, focus: focus)
            #expect(Self.describe(v) == row.expected, "\(row.text) in the \(row.field) field, ask me first \(row.askMeFirst)")
        }
    }
}
