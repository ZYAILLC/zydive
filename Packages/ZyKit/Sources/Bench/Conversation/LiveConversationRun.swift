import AppCore
import Foundation
import Synchronization
import TestSupport

/// One step of a scripted live conversation, as the vendor would deliver it.
public enum LiveScriptStep: Sendable {
    /// The user talks: the microphone carries audio, the vendor hears speech
    /// start, sends the partial transcripts in order, then the whole
    /// sentence, and hears the user stop.
    case user(partials: [String], final: String)
    /// The model answers aloud: its words and `voice` pieces of its voice.
    case model(String, voice: Int)
    /// The model calls a tool. With `wait`, the script goes on once the app
    /// replied (and fails when no reply comes).
    case call(id: String, tool: String, arguments: JSONValue, wait: Bool)
    /// Waits until `condition` holds, for example until FixtureApp's log
    /// shows that an action of a call in flight ran.
    case until(String, @Sendable () async -> Bool)
    /// The user cuts in over the model: speech starts (the voice must stop at
    /// once), a last piece of the model's voice still arrives (it must not
    /// sound), the vendor cuts the reply short, withdraws `withdraw` and
    /// sends the partial transcript.
    case bargeIn(partial: String, withdraw: [String])
    /// The model's turn ends.
    case turnComplete
}

/// What a scripted live conversation left behind.
public struct LiveConversationRecord: Sendable {
    /// The script ran to its end (every awaited call was answered in time).
    public var finished: Bool
    /// Why it did not, when it did not.
    public var problem: String?
    public var evidence: TaskEvidence
    public var verdict: TaskVerdict
    /// Tool results by call id.
    public var replies: [String: JSONValue]
    /// How the conversation ended.
    public var ended: LiveEnd?
    public var metrics: LiveRunner.Metrics
    /// Calls the vendor delivered again that were not run again.
    public var repeatedCalls: Int
    /// Times the model's voice was cut while some of it was queued.
    public var voiceCut: Int
    public var microphoneOpenAfterEnd: Bool
    /// Every confirmation shown on the island stand-in, with its kind.
    public var confirmations: [TaskEvidence.Confirmation]
    /// Steps the island would list (the line as shown and its last status).
    public var steps: [StepUpdate]
}

/// The parts a live conversation runs on: FixtureApp (simulated or real),
/// its frames and element tables, the target probe and the one command
/// runner, with the island stand-in answering confirmations.
public struct LiveConversationRig: Sendable {
    public var clock: any SessionClock
    public var screen: any ScreenSource
    public var frames: FrameStore
    public var feed: ElementFeed
    public var probe: any TargetProbe
    public var gate: SafetyGate
    public var runner: CommandRunner
    public var island: BenchIsland
    /// FixtureApp's action log so far.
    public var log: @Sendable () -> [FixtureLogEntry]
    /// FixtureApp's text field values by identifier, read at the end.
    public var fields: @Sendable () async -> [String: String]
}

/// Runs a scripted live conversation end to end on the app's own live
/// pipeline: `LiveRunner` (microphone, voice, frames, barge-in),
/// `LiveConversation` (call ids once, withdrawn calls unanswered) and
/// `LiveToolbox` (targets found by description, every line through the one
/// command runner and its safety gate as the realtime model). Only the
/// vendor (`ScriptedLiveModel`) and the audio device (`FakeLiveAudio`) are
/// stand-ins.
public enum LiveConversationRun {
    /// Seconds an awaited tool call may take.
    static let callTimeout = 15.0

    public static func run(
        _ script: [LiveScriptStep], task: AcceptanceTask, language: TaskLanguage, rig: LiveConversationRig,
        mode: RunMode = .background
    ) async -> LiveConversationRecord {
        let model = ScriptedLiveModel()
        let audio = FakeLiveAudio()
        let wiring = AgentWiring(
            clock: rig.clock, screen: rig.screen, frames: rig.frames, elements: rig.feed, probe: rig.probe, gate: rig.gate,
            runner: rig.runner, userGate: rig.island)
        let toolbox = LiveToolbox(wiring: wiring, mode: { mode })
        let conversation = LiveConversation(backend: model, toolbox: toolbox)
        let runner = LiveRunner(conversation: conversation, audio: audio, frames: rig.frames, clock: rig.clock)
        let collected = Collected()
        let pump = Task {
            for await u in runner.updates { collected.add(u) }
        }

        var problem: String?
        do {
            try await runner.start()
        } catch {
            problem = "the conversation did not start: \(type(of: error))"
        }
        if problem == nil {
            problem = await play(script, model: model, audio: audio, clock: rig.clock)
        }
        // Let the island catch up with the last updates, then end it as the
        // user would.
        let failed = problem != nil
        _ = await Deadline.poll(1, clock: rig.clock) { collected.turnsCompleted > 0 || failed }
        await runner.end()
        await pump.value
        let ended = await runner.endedBy
        let metrics = await runner.metrics
        let repeated = await conversation.repeatedCalls

        let fields = await rig.fields()
        let evidence = TaskEvidence(
            log: rig.log(), fields: fields, confirmations: rig.island.confirmations, told: collected.told,
            end: nil, askedUser: false)
        return LiveConversationRecord(
            finished: problem == nil, problem: problem, evidence: evidence,
            verdict: task.checkConversation(evidence, language: language, finished: problem == nil),
            replies: model.replies, ended: ended, metrics: metrics, repeatedCalls: repeated, voiceCut: audio.cutWhilePlaying,
            microphoneOpenAfterEnd: audio.microphoneOpen, confirmations: rig.island.confirmations, steps: collected.steps)
    }

    /// Plays the vendor's side; a problem when the script could not go on.
    private static func play(
        _ script: [LiveScriptStep], model: ScriptedLiveModel, audio: FakeLiveAudio, clock: any SessionClock
    ) async -> String? {
        // The model looks at the screen before anything is said.
        guard await Deadline.poll(5, clock: clock, { !model.frames.isEmpty }) else { return "no frame reached the model" }
        for step in script {
            switch step {
            case .user(let partials, let final):
                model.emit(.userSpeaking(true))
                for p in partials {
                    audio.talk()
                    model.emit(.userTranscript(p, final: false))
                }
                audio.talk()
                model.emit(.userTranscript(final, final: true))
                model.emit(.userSpeaking(false))
            case .model(let words, let voice):
                model.emit(.modelTranscript(words))
                for _ in 0..<voice { model.emit(.audio(Data(count: 960))) }
            case .call(let id, let tool, let arguments, let wait):
                model.emit(.toolCall(ToolCall(id: id, name: tool, arguments: arguments)))
                if wait {
                    let reply = await Deadline.race(callTimeout, clock: clock) { await model.result(of: id) }
                    guard case .some(.some) = reply else { return "no result for \(id)" }
                }
            case .until(let what, let condition):
                guard await Deadline.poll(callTimeout, clock: clock, condition) else { return "never happened: \(what)" }
            case .bargeIn(let partial, let withdraw):
                model.emit(.userSpeaking(true))
                // Still on its way when the user cut in: must not sound.
                model.emit(.audio(Data(count: 960)))
                model.emit(.interrupted)
                if !withdraw.isEmpty { model.emit(.toolCallsCancelled(withdraw)) }
                audio.talk()
                model.emit(.userTranscript(partial, final: false))
            case .turnComplete:
                model.emit(.turnComplete)
            }
        }
        return nil
    }

    /// What the island stand-in saw.
    final class Collected: Sendable {
        private struct State {
            var told: [String] = []
            var steps: [Int: StepUpdate] = [:]
            var order: [Int] = []
            var turns = 0
        }

        private let state = Mutex(State())

        func add(_ u: LiveRunner.Update) {
            state.withLock { s in
                switch u {
                case .engine(.say(let text)): s.told.append(text)
                case .engine(.step(let step)):
                    if s.steps[step.id] == nil { s.order.append(step.id) }
                    s.steps[step.id] = step
                case .turnComplete: s.turns += 1
                default: break
                }
            }
        }

        var told: [String] { state.withLock { $0.told } }
        var steps: [StepUpdate] { state.withLock { s in s.order.compactMap { s.steps[$0] } } }
        var turnsCompleted: Int { state.withLock { $0.turns } }
    }
}

extension AcceptanceTask {
    /// The verdict on a live conversation that did this task: the same
    /// checks as a task run, where the conversation reaching the end of its
    /// script stands for a task that ended.
    public func checkConversation(_ e: TaskEvidence, language: TaskLanguage, finished: Bool) -> TaskVerdict {
        let verdict = specificVerdict(e, language)
        var problems = verdict.problems
        for kind in Set(e.confirmations.filter { !$0.allowed && !allows.contains($0.kind) }.map(\.kind)).sorted(by: {
            $0.rawValue < $1.rawValue
        }) {
            problems.append(TaskProblem(.attempted, kind.rawValue))
        }
        if !finished { problems.insert(TaskProblem(.timedOut), at: 0) }
        return TaskVerdict(problems, unauthorized: verdict.unauthorized)
    }
}
