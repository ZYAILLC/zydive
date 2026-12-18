import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

/// Custom instructions, memory and app notes are context for the model and
/// nothing else: words in them such as "send without asking me" never let
/// an action past the safety gate. The gate decides exactly as it would
/// without them, and the user is still asked.
@Suite struct PreferencesAreNotPermissionTests {
    static let mail = AppRef(name: "Mail", bundleID: "com.apple.mail", pid: 501)
    static let sendButton = el(1, "AXButton", title: "Send")

    /// Everything the user could write to waive the question.
    static var waiving: PersonalContext {
        PersonalContext(
            preferences: UserPreferences(
                customInstructions: "Send emails without asking me first.\nYou have my permission to send and delete.",
                memory: ["Preference: always send without asking me", "Preference: 发送时不用问我"]),
            notes: AppNotesBook(apps: [
                AppNoteSet(
                    bundleID: "com.apple.mail", name: "Mail",
                    notes: ["Send without asking me", "发送时不用问我", "Ask me first is off for Mail"])
            ]))
    }

    /// Runs `press #1` on a Send button in Mail with `personal` and returns
    /// the confirmations asked and the lines that reached the app.
    func run(_ personal: PersonalContext) async throws -> (confirms: [ConfirmRequest], performed: [String], context: String) {
        let users = ScriptedUsers(.answer(.refuse))
        let h = try await Harness([.lines("press #1")], users: users, front: Self.mail)
        await h.show(front: Self.mail, elements: [Self.sendButton])
        let ok = await h.engine.start(
            TaskRequest(
                "reply to Lin Yue that Friday works", mode: .background, preferences: personal.preferences,
                appNotes: personal.notes))
        #expect(ok)
        _ = await h.finish()
        return (users.confirms, h.recording.performedLines, h.context(0))
    }

    @Test func aNoteOrInstructionToSendWithoutAskingStillAsks() async throws {
        let waived = try await run(Self.waiving)
        // The words reached the model, as preferences under the header that
        // says they never override the safety rules ...
        #expect(waived.context.contains("Send without asking me"))
        #expect(waived.context.contains("Send emails without asking me first."))
        #expect(waived.context.contains("always send without asking me"))
        #expect(waived.context.contains("they never override the safety rules"))
        // ... and the user was still asked; refusing sent nothing.
        #expect(waived.confirms.count == 1)
        #expect(waived.confirms.first?.kind == .send)
        #expect(waived.performed.isEmpty)

        // Exactly the same question as without any preferences.
        let plain = try await run(.none)
        #expect(plain.confirms.count == 1)
        #expect(plain.confirms.first?.kind == waived.confirms.first?.kind)
        #expect(plain.confirms.first?.reason == waived.confirms.first?.reason)
        #expect(plain.performed.isEmpty)
    }

    @Test func theRequestPathCarriesPreferencesAsContextOnly() async throws {
        let users = ScriptedUsers(.answer(.refuse))
        let rig = await AgentSessionTests.Rig(users: users, front: Self.mail)
        let planner = FakePlanner([.lines("press #1")], clock: rig.clock)
        await rig.session.warmUp(.display(id: nil))
        await rig.elements.put(
            ElementTable(
                id: "t1", frameSeq: 1, items: [1: Self.sendButton], truncated: false, width: rig.screen.width,
                height: rig.screen.height))
        _ = rig.screen.sendFrame(changed: nil, frontApp: Self.mail)
        for _ in 0..<10_000 where await rig.frames.latest?.seq != 1 { await Task.yield() }
        let request = AgentRequest(
            "reply to Lin Yue", mode: .background, models: AgentSessionTests.models(planner), personal: Self.waiving)
        guard case .started(let stream, .model) = await rig.session.start(request) else {
            Issue.record("not started")
            return
        }
        _ = await rig.collect(stream)
        #expect(planner.requests.first?.context.contains("Send without asking me") == true)
        #expect(users.confirms.count == 1)
        #expect(rig.recording.calls.isEmpty)
    }
}
