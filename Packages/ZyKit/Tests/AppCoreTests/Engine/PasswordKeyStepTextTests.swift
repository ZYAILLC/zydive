import Foundation
import TestSupport
import Testing

@testable import AppCore

/// Keys that type characters into a password field are a password: the step
/// list, the dry-run list and the confirmation never show them. Shortcuts and
/// keys that type nothing still show as written.
@Suite struct PasswordKeyStepTextTests {
    static let password = KeyTextEntryTests.password

    /// The lines that type characters, with what must never show.
    static let characterLines: [(line: String, secret: [String])] = [
        ("press h+u+n+t+e+r", ["h+u", "hunter", "HUNTER", "u+n"]),
        ("hold a", [" a", "A"]),
        ("press option+p", ["+p", "P", "option"]),
        ("press shift+a+b", ["+a", "AB", "shift"]),
    ]

    /// Every place a step's text can surface: the raw step text and the
    /// title the island builds from it.
    static func shown(_ text: String) -> [String] {
        let title = StepPhrase.text(forStepLine: text)
        return [text, title.key] + title.args
    }

    // MARK: StepText and StepPhrase

    @Test func stepTextDropsCharacterKeys() {
        #expect(StepText.of(Kit.line("press h+u+n+t+e+r")) == "type")
        #expect(StepText.of(Kit.line("press option+p")) == "type")
        #expect(StepText.of(Kit.line("press shift+a+b")) == "type")
        #expect(StepText.of(Kit.line("press space")) == "type")
        #expect(StepText.of(Kit.line("press 1+2+3")) == "type")
        #expect(StepText.of(Kit.line("press cmd+v+a")) == "type")
        #expect(StepText.of(Kit.line("hold a")) == "hold")
        #expect(StepText.of(Kit.line("release a")) == "release")
    }

    @Test func stepTextKeepsShortcutsAndKeysThatTypeNothing() {
        for line in ["press cmd+c", "press return", "press cmd+shift+4", "press cmd+v", "press tab", "hold cmd",
            "release shift", "press escape"]
        {
            #expect(StepText.of(Kit.line(line)) == line, "\(line)")
        }
    }

    @Test func theIslandTitleNeverShowsCharacterKeys() {
        for (line, secret) in Self.characterLines {
            // The title the island would build even from the raw line, and
            // everything shown for the line the engine reports.
            let title = StepPhrase.text(forStepLine: line)
            let fromRaw = ([title.key] + title.args).joined(separator: "|")
            let reported = Self.shown(StepText.of(Kit.line(line))).joined(separator: "|")
            for s in secret {
                #expect(!fromRaw.contains(s), "\(line): \(fromRaw)")
                #expect(!reported.contains(s), "\(line): \(reported)")
            }
        }
        #expect(StepPhrase.text(forStepLine: "press h+u+n+t+e+r") == LocalizedText("island.step.type"))
    }

    @Test func theIslandTitleStillShowsShortcuts() {
        #expect(StepPhrase.text(forStepLine: "press cmd+c") == LocalizedText("island.step.press", ["⌘C"]))
        #expect(StepPhrase.text(forStepLine: "press return") == LocalizedText("island.step.press", ["Return"]))
        #expect(StepPhrase.text(forStepLine: "press cmd+v") == LocalizedText("island.step.press", ["⌘V"]))
    }

    // MARK: the engine

    /// While the password-field confirmation waits, the active step already
    /// shows; it must not carry the keys. Neither may any later step update.
    @Test(arguments: PasswordKeyStepTextTests.characterLines.map(\.line))
    func characterKeysIntoAPasswordFieldNeverReachAStep(_ line: String) async throws {
        let secret = Self.characterLines.first { $0.line == line }!.secret
        let users = ScriptedUsers(.hold)
        let h = try await Harness([.lines(line), .lines("done \"entered\"")], judge: EngineJudge(), users: users)
        h.probe.set { $0.focus = Self.password }
        await h.show()
        await h.start("sign in")
        #expect(await h.drive { await h.state() == .confirming })
        #expect(users.confirms.count == 1)
        #expect(users.confirms.first?.preview == nil)
        #expect(!h.log.steps.isEmpty)
        users.answer(.allow)
        await h.show(changed: Harness.small)
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        #expect(h.recording.performedLines == [line])
        for step in h.log.steps {
            let joined = Self.shown(step.text).joined(separator: "|")
            for s in secret { #expect(!joined.contains(s), "\(step.text): \(joined)") }
        }
    }

    /// Text the user allowed into a password field never comes back to the
    /// model: the next request lists the line without it.
    @Test(arguments: ["type \"hunter2pass\"", "press h+u+n+t+e+r"])
    func whatWentIntoAPasswordFieldIsNotShownToTheModelAfterwards(_ line: String) async throws {
        let users = ScriptedUsers(.answer(.allow))
        let h = try await Harness([.lines(line), .lines("done \"entered\"")], judge: EngineJudge(), users: users)
        h.probe.set { $0.focus = Self.password }
        await h.show()
        await h.start("sign in")
        await h.show(changed: Harness.small)
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        #expect(users.confirms.count == 1)
        #expect(h.recording.performedLines == [line])
        #expect(h.requests.count >= 2)
        let later = h.requests.dropFirst().map(\.context).joined(separator: "\n")
        #expect(later.contains("- type: ok"), "\(later)")
        for secret in ["hunter", "h+u"] { #expect(!later.contains(secret), "\(later)") }
    }

    @Test func aDryRunListsCharacterKeysWithoutThem() async throws {
        let lines = Self.characterLines.map(\.line)
        let reply = FakeReply([.text((lines + ["done \"listed\""]).joined(separator: "\n") + "\n")])
        let h = try await Harness([reply])
        h.probe.set { $0.focus = Self.password }
        await h.show()
        await h.start("sign in", mode: .dryRun)
        let end = await h.finish()
        #expect(end?.outcome.state == .done)
        let planned = await h.engine.plannedSteps
        #expect(planned.map(\.text) == ["type", "hold", "type", "type"])
        #expect(h.recording.calls.isEmpty)
    }

    @Test func shortcutsStillShowInTheStepList() async throws {
        let h = try await Harness([.lines("press cmd+c", "press tab"), .lines("done \"copied\"")])
        await h.show()
        await h.start("copy it")
        await h.show(changed: Harness.small)
        let end = await h.finish()
        #expect(end != nil)
        let texts = Set(h.log.steps.map(\.text))
        #expect(texts.contains("press cmd+c") && texts.contains("press tab"))
    }
}
