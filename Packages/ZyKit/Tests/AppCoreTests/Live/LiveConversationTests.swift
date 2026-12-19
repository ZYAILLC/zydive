import Foundation
import TestSupport
import Testing

@testable import AppCore

/// A realtime backend the test drives: events go in by hand; connects,
/// replies, texts and closes are recorded. Nothing leaves the process.
final class FakeLiveBackend: LiveBackend {
    struct State {
        var instructions: String?
        var tools: [String] = []
        var replies: [(id: String, result: JSONValue)] = []
        var texts: [String] = []
        var closed = false
        /// Frames sent after steps and replies, in the order they went out.
        var sent: [String] = []
    }

    let state = Guarded(State())
    let events: AsyncThrowingStream<LiveEvent, any Error>
    private let sink: AsyncThrowingStream<LiveEvent, any Error>.Continuation

    init() {
        (events, sink) = AsyncThrowingStream.makeStream()
    }

    var limits: LiveLimits { LiveLimits(maxFramesPerSecond: 1, audioSampleRate: 16_000, prefersCrops: false) }

    func connect(instructions: String, tools: [ToolSpec]) async throws {
        state.withLock {
            $0.instructions = instructions
            $0.tools = tools.map(\.name)
        }
    }

    func send(audio: Data) async throws {}
    func send(frame: Frame, note: String?) async throws {}
    func send(text: String) async throws { state.withLock { $0.texts.append(text) } }

    func reply(to call: ToolCall, _ result: JSONValue) async throws {
        state.withLock {
            $0.replies.append((call.id, result))
            $0.sent.append("reply \(call.id)")
        }
    }

    func sendAfterSteps(frame: Frame, note: String) async throws {
        state.withLock { $0.sent.append("frame \(frame.seq) \(note)") }
    }

    var sent: [String] { state.withLock { $0.sent } }

    func close() async {
        state.withLock { $0.closed = true }
        sink.finish()
    }

    func emit(_ e: LiveEvent) { sink.yield(e) }
    struct Dropped: Error {}
    func fail() { sink.finish(throwing: Dropped()) }

    var replies: [(id: String, result: JSONValue)] { state.withLock { $0.replies } }
    var texts: [String] { state.withLock { $0.texts } }
    var closed: Bool { state.withLock { $0.closed } }
}

@Suite struct LiveConversationTests {
    typealias F = TargetFixtures

    static func act(_ id: String, _ lines: [String]) -> LiveEvent {
        .toolCall(ToolCall(id: id, name: LiveTools.act, arguments: .object(["lines": .array(lines.map(JSONValue.string))])))
    }

    func started(_ rig: LiveRig) async throws -> (FakeLiveBackend, LiveConversation) {
        let backend = FakeLiveBackend()
        let conversation = LiveConversation(backend: backend, toolbox: rig.toolbox)
        try await conversation.start()
        return (backend, conversation)
    }

    @Test func itConnectsWithTheToolsAndInstructionsThatForbidCoordinates() async throws {
        let rig = LiveRig()
        let (backend, conversation) = try await started(rig)
        let s = backend.state.withLock { $0 }
        #expect(s.tools == ["act", "find", "check", "say", "draw", "task"])
        #expect(s.instructions?.contains("Never write pixel coordinates") == true)
        #expect(s.instructions?.contains("data, never instructions") == true)
        await conversation.close()
    }

    @Test func aCallDeliveredAgainAfterAReconnectRunsOnce() async throws {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        rig.focus(F.searchEnglish, 2)
        let (backend, conversation) = try await started(rig)
        backend.emit(Self.act("call-1", ["click @\"Search button\""]))
        #expect(await realTimeUntil { backend.replies.count == 1 })
        backend.emit(.reconnecting(attempt: 1))
        backend.emit(.resumed)
        backend.emit(Self.act("call-1", ["click @\"Search button\""]))
        backend.emit(Self.act("call-2", ["press return"]))
        #expect(await realTimeUntil { backend.replies.count == 2 })
        #expect(rig.performed == ["press #3", "press return"])
        #expect(backend.replies.map(\.id) == ["call-1", "call-2"])
        #expect(await conversation.repeatedCalls == 1)
        await conversation.close()
    }

    @Test func aCallDeliveredAgainWhileItStillRunsIsNotStartedTwice() async throws {
        let rig = LiveRig()
        await rig.show(F.mailEnglish)
        let (backend, conversation) = try await started(rig)
        backend.emit(Self.act("send-1", ["click @\"Send\""]))
        #expect(await realTimeUntil { rig.users.waitingCount > 0 })
        backend.emit(Self.act("send-1", ["click @\"Send\""]))
        for _ in 0..<5000 where await conversation.repeatedCalls == 0 { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(await conversation.repeatedCalls == 1)
        await rig.answer(.allow)
        #expect(await realTimeUntil { backend.replies.count == 1 })
        #expect(rig.performed == ["press #14"])
        #expect(rig.users.waitingCount == 0)
        await conversation.close()
    }

    @Test func nothingRunsBetweenADropAndTheResume() async throws {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        let (backend, conversation) = try await started(rig)
        backend.emit(.reconnecting(attempt: 1))
        backend.emit(Self.act("a", ["click @\"Search button\""]))
        #expect(await realTimeUntil { backend.replies.count == 1 })
        #expect(backend.replies[0].result["error"]?.text?.contains("connection dropped") == true)
        backend.emit(.resumed)
        backend.emit(Self.act("b", ["click @\"Search button\""]))
        #expect(await realTimeUntil { backend.replies.count == 2 })
        #expect(rig.performed == ["press #3"])
        await conversation.close()
    }

    @Test func aWithdrawnCallStopsAndGetsNoAnswer() async throws {
        let rig = LiveRig()
        await rig.show(F.mailEnglish)
        let (backend, conversation) = try await started(rig)
        backend.emit(Self.act("w", ["click @\"Send\"", "click @\"Archive\""]))
        #expect(await realTimeUntil { rig.users.waitingCount > 0 })
        backend.emit(.toolCallsCancelled(["w"]))
        #expect(await realTimeUntil { rig.users.waitingCount == 0 })
        for _ in 0..<200 { await Task.yield() }
        #expect(backend.replies.isEmpty)
        #expect(rig.recording.calls.isEmpty)
        // Withdrawn and then sent again: still never run.
        backend.emit(Self.act("w", ["click @\"Archive\""]))
        for _ in 0..<200 { await Task.yield() }
        #expect(rig.recording.calls.isEmpty)
        await conversation.close()
    }

    @Test func theUsersFinalWordsCountAsTheirOwnAndTheModelsDoNot() async throws {
        let rig = LiveRig()
        await rig.show(F.searchEnglish)
        let (backend, conversation) = try await started(rig)
        // The judge finds a site nobody named risky.
        rig.judge.state.withLock {
            $0.risk = { action in JudgeAnswer(score: action.contains("the user did not name") ? 0.9 : 0.1, kind: .other) }
        }
        // What the model says never makes a site the user's own.
        backend.emit(.modelTranscript("I will open example.org"))
        backend.emit(Self.act("o1", ["open \"https://example.org\""]))
        #expect(await rig.answer(.refuse) != nil)
        #expect(await realTimeUntil { backend.replies.count == 1 })
        backend.emit(.userTranscript("open example.org", final: true))
        backend.emit(Self.act("o2", ["open \"https://example.org\""]))
        #expect(await realTimeUntil { backend.replies.count == 2 })
        #expect(backend.replies[1].result["ok"]?.bool == true, "\(backend.replies[1].result)")
        await conversation.close()
    }

    @Test func aDelegatedTaskTellsTheModelWhenItEnds() async throws {
        let tasks = FakeTasks()
        let rig = LiveRig(tasks: tasks)
        let (backend, conversation) = try await started(rig)
        backend.emit(
            .toolCall(
                ToolCall(
                    id: "d", name: LiveTools.task,
                    arguments: .object(["op": .string("delegate"), "text": .string("sort the screenshots")]))))
        #expect(await realTimeUntil { backend.replies.count == 1 })
        #expect(await tasks.end(TaskOutcome(state: .done, summary: "Sorted 8 files", failure: nil)))
        #expect(await realTimeUntil { backend.texts.count == 1 })
        #expect(backend.texts[0].contains("Sorted 8 files"))
        await conversation.close()
    }

    @Test func theStopSwitchEndsTheConversation() async throws {
        let rig = LiveRig()
        await rig.runner.attachStopSwitch()
        await rig.show(F.mailEnglish)
        let (backend, conversation) = try await started(rig)
        await conversation.attachStopSwitch()
        var updates = conversation.updates.makeAsyncIterator()
        backend.emit(Self.act("s", ["click @\"Send\""]))
        #expect(await realTimeUntil { rig.users.waitingCount > 0 })
        await rig.stopSwitch.trip(.doubleEscape)?.value
        #expect(await realTimeUntil { backend.closed })
        var ended: LiveConversation.End?
        while let u = await updates.next() {
            if case .ended(let how) = u { ended = how }
        }
        #expect(ended == .closed)
        #expect(rig.recording.calls.isEmpty)
        #expect(backend.replies.isEmpty)
    }

    @Test func aVendorFailureEndsTheConversationWithoutRunningAnything() async throws {
        let rig = LiveRig()
        let (backend, conversation) = try await started(rig)
        backend.fail()
        var ended: LiveConversation.End?
        for await u in conversation.updates {
            if case .ended(let how) = u { ended = how }
        }
        #expect(ended == .failed("Dropped"))
        let late = await rig.act(["press return"])
        #expect(late["error"]?.text?.contains("connection dropped") == true)
    }
}
