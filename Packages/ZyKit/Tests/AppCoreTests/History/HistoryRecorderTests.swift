import Foundation
import Testing

@testable import AppCore

/// A task's engine events become one History record: request, time, mode,
/// model, step titles chosen by code, the user's confirmations and the
/// result; never typed text, a confirmation's preview, a model's note,
/// what was heard or anything typed into a password field.
@MainActor @Suite struct HistoryRecorderTests {
    let clock = StepDate()

    func recorder(_ store: HistoryStore) -> HistoryRecorder {
        HistoryRecorder(store: store, now: { [clock] in clock.now }, appName: HistoryFixtures.appName)
    }

    func info(_ request: String, mode: RunMode = .background, origin: RequestOrigin = .user) -> HistoryTaskInfo {
        HistoryTaskInfo(request: request, mode: mode, origin: origin, model: "ChatGPT plan")
    }

    func run(_ r: HistoryRecorder, _ info: HistoryTaskInfo, _ events: [EngineEvent], every seconds: Double = 1) {
        for e in events {
            r.handle(e) { info }
            clock.advance(seconds)
        }
    }

    @Test func aFinishedTaskBecomesOneRecordWithItsSteps() throws {
        let store = HistoryStore(directory: nil, retention: .days30, now: { [clock] in clock.now })
        let r = recorder(store)
        let started = clock.now
        run(
            r, info("Reply to Lin Yue, then add it to my calendar"),
            [
                .state(.working),
                HistoryFixtures.target("com.apple.mail"),
                .step(StepUpdate(id: 1, text: "open \"Mail\"", status: .active)),
                .step(StepUpdate(id: 1, text: "open \"Mail\"", status: .done, durationMs: 800)),
                .step(StepUpdate(id: 2, text: "scroll down 3", status: .done, durationMs: 100)),
                .step(StepUpdate(id: 3, text: "scroll down 3", status: .done, durationMs: 150)),
                .step(StepUpdate(id: 4, text: "press #12", status: .active)),
                .confirm(HistoryFixtures.confirm(target: "Send", app: "Mail")),
                .step(StepUpdate(id: 4, text: "press #12", status: .done, durationMs: 600)),
                HistoryFixtures.target("com.apple.iCal"),
                .step(StepUpdate(id: 5, text: "press cmd+n", status: .done, durationMs: 300)),
                .finished(TaskOutcome(state: .done, summary: "Replied and added the event.", failure: nil)),
            ])
        #expect(!r.isRecording)
        let record = try #require(store.records.first)
        #expect(store.records.count == 1)
        #expect(record.request == "Reply to Lin Yue, then add it to my calendar")
        #expect(record.startedAt == started)
        #expect(record.duration == 11)
        #expect(record.mode == .background)
        #expect(record.model == "ChatGPT plan")
        #expect(record.apps == ["Mail", "Calendar"])
        #expect(record.result == HistoryResult(status: .done, failure: nil, summary: "Replied and added the event."))
        #expect(record.origin == .user)

        // Titles come from the code phrases; the two scrolls are one row.
        let titles = record.steps.map(\.title.key)
        #expect(titles == ["island.step.open", "island.step.scroll", "island.step.click", "island.step.press"])
        #expect(record.steps[0].title.args == ["Mail"])
        #expect(record.steps[1].count == 2)
        #expect(record.steps[1].durationMs == 250)
        #expect(record.steps[3].app == "Calendar")
        // The confirmation sits right before the step it was asked for.
        guard case .confirmation(let c) = record.timeline[2] else {
            Issue.record("expected the confirmation before the click: \(record.timeline)")
            return
        }
        #expect(c == HistoryConfirmation(kind: .send, password: false, target: "Send", app: "Mail", answer: .allowed))
    }

    @Test func declinedAndUnansweredConfirmationsAreKeptAsSuch() throws {
        let store = HistoryStore(directory: nil, retention: .days30)
        let r = recorder(store)
        run(
            r, info("Delete the old drafts"),
            [
                .step(StepUpdate(id: 1, text: "press #3", status: .active)),
                .confirm(HistoryFixtures.confirm(kind: .delete, reason: .riskyName(.delete), target: "Delete")),
                .step(StepUpdate(id: 1, text: "press #3", status: .failed)),
                .finished(TaskOutcome(state: .stopped, summary: nil, failure: .refused)),
            ])
        let declined = try #require(store.records.first)
        #expect(declined.result.status == .declined)
        guard case .confirmation(let c) = declined.timeline.first else {
            Issue.record("no confirmation in \(declined.timeline)")
            return
        }
        #expect(c.answer == .declined)
        #expect(c.kind == .delete)

        run(
            r, info("Send the report"),
            [
                .step(StepUpdate(id: 1, text: "press cmd+return", status: .active)),
                .confirm(HistoryFixtures.confirm()),
                .paused(.confirmUnanswered),
                .finished(TaskOutcome(state: .stopped, summary: nil, failure: .cancelled)),
            ])
        let unanswered = try #require(store.records.first)
        #expect(unanswered.request == "Send the report")
        #expect(unanswered.result.status == .stopped)
        guard case .confirmation(let u) = unanswered.timeline.first else {
            Issue.record("no confirmation in \(unanswered.timeline)")
            return
        }
        #expect(u.answer == .unanswered)
        // The step stopped while it waited: not shown as running.
        #expect(unanswered.steps.first?.status == .skipped)
    }

    @Test func aTaskThatNeverStartedLeavesNoRecord() {
        let store = HistoryStore(directory: nil, retention: .days30)
        let r = recorder(store)
        run(r, info("Do something"), [.finished(TaskOutcome(state: .failed, summary: nil, failure: nil))])
        #expect(store.records.isEmpty)
    }

    @Test func nothingIsRecordedWhileHistoryIsOff() {
        let store = HistoryStore(directory: nil, retention: .off)
        let r = recorder(store)
        var asked = 0
        for e: EngineEvent in [
            .step(StepUpdate(id: 1, text: "scroll down 3", status: .done)),
            .finished(TaskOutcome(state: .done, summary: nil, failure: nil)),
        ] {
            r.handle(e) {
                asked += 1
                return info("Scroll down")
            }
        }
        #expect(store.records.isEmpty)
        // Not even the request is read.
        #expect(asked == 0)
        #expect(!r.isRecording)
    }

    @Test func anotherToolsTaskKeepsItsOrigin() throws {
        let store = HistoryStore(directory: nil, retention: .days30)
        let r = recorder(store)
        run(
            r, info("Archive the newsletter", origin: .externalTool(name: "Helper\nTool")),
            [
                .step(StepUpdate(id: 1, text: "press #2", status: .done)),
                .finished(TaskOutcome(state: .done, summary: nil, failure: nil)),
            ])
        let record = try #require(store.records.first)
        #expect(record.origin == .externalTool(name: "Helper Tool"))
        #expect(record.origin.isExternal)
    }

    /// The no-secrets rule end to end: a task that typed a password, with
    /// a key in the request, a preview and a model note on its
    /// confirmation, typed text in its step lines and a summary that
    /// repeats the password. Nothing of it reaches the record or the file.
    @Test func noSecretReachesTheRecordOrTheFile() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let directory = DataDirectory(url: tmp.sub("data"))
        let store = HistoryStore(directory: directory, retention: .forever)
        let r = recorder(store)
        let secrets = ["hunter2-Secret", "sk-live-0123456789abcdefXYZ", "PREVIEW-TEXT-77", "MODEL-NOTE-55", "HEARD-WORDS-33"]
        run(
            r, info("Sign in to the portal with password hunter2-Secret and key sk-live-0123456789abcdefXYZ"),
            [
                .heard("my password is HEARD-WORDS-33", final: true),
                HistoryFixtures.target("com.apple.mail"),
                .step(StepUpdate(id: 1, text: "type \"hunter2-Secret\"", status: .active)),
                .confirm(
                    HistoryFixtures.confirm(
                        kind: .credential, reason: .secureField, target: "Password", app: "Mail",
                        preview: "PREVIEW-TEXT-77", note: "MODEL-NOTE-55")),
                .step(StepUpdate(id: 1, text: "type \"hunter2-Secret\"", status: .done, durationMs: 40)),
                .step(StepUpdate(id: 2, text: "press h+u+n+t+e+r+2", status: .done, durationMs: 40)),
                .step(StepUpdate(id: 3, text: "type #4 \"hunter2-Secret\"", status: .done)),
                .say("Typed hunter2-Secret"),
                .answer(AnswerCard(title: nil, body: "Logged in; the password is hunter2-Secret")),
                .finished(TaskOutcome(state: .done, summary: nil, failure: nil)),
            ])
        let record = try #require(store.records.first)

        // The password step is marked, without its text.
        let first = try #require(record.steps.first)
        #expect(first.secure)
        #expect(first.title == HistoryText("island.step.typePassword"))
        #expect(record.steps.dropFirst().allSatisfy { $0.title == HistoryText("island.step.type") })
        #expect(record.redacted)
        #expect(HistoryRerun(record) == nil)

        // Not in the record ...
        let dump = String(describing: record)
        for s in secrets { #expect(!dump.contains(s), "record holds \(s)") }
        #expect(!dump.contains("hunter2"))
        // ... and not in the file, which is private.
        let bytes = try #require(try directory.read(HistoryStore.fileName))
        let text = try #require(String(data: bytes, encoding: .utf8))
        for s in secrets { #expect(!text.contains(s), "file holds \(s)") }
        #expect(!text.contains("hunter2"))
        #expect(mode(try directory.file(HistoryStore.fileName)) == 0o600)

        // Only known fields are stored: no image, audio or typed text field.
        let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let stored = try #require((object["records"] as? [[String: Any]])?.first)
        #expect(
            Set(stored.keys)
                == ["id", "request", "redacted", "origin", "startedAt", "duration", "mode", "model", "apps", "timeline", "result"])
        let keys = allKeys(object)
        for banned in ["jpeg", "image", "screenshot", "audio", "preview", "aiNote", "typed", "text", "value"] {
            #expect(!keys.contains(banned), "stored field \(banned)")
        }
    }

    func allKeys(_ value: Any) -> Set<String> {
        if let d = value as? [String: Any] {
            return d.reduce(into: Set(d.keys)) { $0.formUnion(allKeys($1.value)) }
        }
        if let a = value as? [Any] { return a.reduce(into: Set<String>()) { $0.formUnion(allKeys($1)) } }
        return []
    }
}
