import AppCore
import Foundation
import TestSupport
import Testing

@testable import MacBridge

/// The task loop on the real input backend: every way of stopping stops the
/// input without queueing behind the line in flight, and continuing after a
/// takeover lets input out again. A paced recording poster stands in for the
/// window server (each event takes `pace`), so nothing reaches the system.
@Suite(.serialized) struct EngineStopTests {
    static let budgetMs = 50.0
    static let app = AppRef(name: "Notes", bundleID: "com.example.notes", pid: InputTesting.fakeTarget.pid)
    /// 2000 characters: 100 unicode events, half a second of typing at 5 ms each.
    static let longText = String(repeating: "abcdefghij", count: 200)

    struct Rig {
        let clock = SystemSessionClock()
        let stop = InputStopSignal()
        let poster: PacedPoster
        let backend: MacInputBackend
        let screen: FakeScreen
        let frames: FrameStore
        let runner: CommandRunner
        let engine: TaskEngine
        let stopSwitch = StopSwitch()

        init(_ replies: [FakeReply]) async throws {
            poster = PacedPoster(stop: stop, paceMicroseconds: 5_000)
            let env = InputEnvironment(
                clock: clock, stop: stop, poster: poster, layout: KeyboardLayout(table: [:]), injected: InjectedInput(),
                windows: { [] }, isAlive: { _ in true }, canPost: { true }, opener: NoOpener(),
                neverLook: InputTesting.noNeverLook(), useAccessibility: false, textSettle: 0,
                blockingSleep: { usleep(useconds_t(max(0, $0) * 1_000_000)) })
            backend = MacInputBackend(environment: env)
            screen = FakeScreen(clock: clock)
            frames = FrameStore(clock: clock)
            let users = AllowingUsers()
            runner = CommandRunner(
                gate: SafetyGate(judge: nil, clock: clock), input: backend, userGate: users, clock: clock, frames: frames,
                stopSwitch: stopSwitch)
            var limits = EngineLimits()
            limits.settleTimeout = 0.05
            limits.freshFrameWait = 0.05
            limits.noProgressRounds = 10
            engine = TaskEngine(
                EngineDependencies(
                    planner: FakePlanner(replies, clock: clock), judge: nil, runner: runner, userGate: users,
                    frames: frames, clock: clock, stopSwitch: stopSwitch),
                limits: limits)
            await engine.attachStopSwitch()
            try await screen.start(.display(id: nil))
            await frames.attach(screen)
            await show()
        }

        /// A new frame of the target app, once the store has it.
        func show() async {
            guard let frame = screen.sendFrame(changed: PixelRect(x: 0, y: 0, width: 40, height: 30), frontApp: EngineStopTests.app)
            else { return }
            for _ in 0..<2_000 where await frames.latest?.seq != frame.seq { try? await Task.sleep(for: .milliseconds(1)) }
        }

        /// Waits (really) until `condition` holds, polling every 2 ms, at
        /// most `seconds` worth of polls: the limit counts polls, not wall
        /// time, so time the test runner spends starving every task does
        /// not use it up.
        func until(_ seconds: Double = 30, _ condition: () async -> Bool) async -> Bool {
            for _ in 0..<Int(seconds / 0.002) {
                if await condition() { return true }
                try? await Task.sleep(for: .milliseconds(2))
            }
            return await condition()
        }

        /// Typed text the poster saw, in order.
        var typed: String { poster.log.compactMap { $0.event.kind == .unicode ? $0.event.text : nil }.joined() }

        /// Milliseconds from `t` to the last event that is not a release; 0 if none came after.
        func lastEventMs(after t: UInt64) -> Double {
            let last = poster.log.filter { !$0.event.isRelease }.map(\.at).max() ?? t
            return last > t ? Double(last - t) / 1e6 : 0
        }
    }

    /// Starts typing the long text and waits until it is under way.
    func typing() async throws -> Rig {
        let rig = try await Rig([.lines("type \"\(Self.longText)\""), .lines("done \"typed\"")])
        #expect(await rig.engine.start(TaskRequest("type the alphabet", mode: .background)))
        #expect(await rig.until { rig.poster.count >= 10 }, "typing got going")
        return rig
    }

    @Test func stoppingTheTaskStopsTheTypingWithin50Milliseconds() async throws {
        let rig = try await typing()
        let pressed = DispatchTime.now().uptimeNanoseconds
        await rig.engine.stop()
        let latency = rig.lastEventMs(after: pressed)
        print("MEASURED engine.stop() to last event: \(String(format: "%.2f", latency)) ms (budget \(Self.budgetMs) ms)")
        #expect(latency <= Self.budgetMs)
        #expect(rig.typed.count < Self.longText.count, "the typing was cut short")
        #expect(await rig.engine.lastEnd?.reason == .stopped)
    }

    @Test func theStopSwitchStopsTheTypingWithin50Milliseconds() async throws {
        let rig = try await typing()
        let pressed = DispatchTime.now().uptimeNanoseconds
        let sequence = rig.stopSwitch.trip(.doubleEscape)
        #expect(rig.backend.isStopped, "stopped before trip returned")
        await sequence?.value
        let latency = rig.lastEventMs(after: pressed)
        print("MEASURED stop switch trip to last event: \(String(format: "%.2f", latency)) ms (budget \(Self.budgetMs) ms)")
        #expect(latency <= Self.budgetMs)
        #expect(rig.typed.count < Self.longText.count)
        #expect(await rig.until { await rig.engine.lastEnd?.reason == .stopped })
    }

    @Test func aTakeoverStopsTheTypingWithin50Milliseconds() async throws {
        let rig = try await typing()
        let pressed = DispatchTime.now().uptimeNanoseconds
        await rig.engine.userTookOver()
        let latency = rig.lastEventMs(after: pressed)
        print("MEASURED userTookOver() to last event: \(String(format: "%.2f", latency)) ms (budget \(Self.budgetMs) ms)")
        #expect(latency <= Self.budgetMs)
        #expect(await rig.until { await rig.engine.state == .paused })
        await rig.engine.stop()
    }

    /// The user takes over (the tap sets the stop flag, the task pauses),
    /// then presses Continue: the next line types again.
    @Test func continuingAfterATakeoverLetsInputOutAgain() async throws {
        let rig = try await Rig([
            .lines("type \"\(Self.longText)\""), .lines("type \"after the pause\""), .lines("done \"typed\""),
        ])
        #expect(await rig.engine.start(TaskRequest("type it", mode: .background)))
        #expect(await rig.until { rig.poster.count >= 10 })
        // As `UserInputTap` does: the flag first, then the task is told.
        rig.stop.stop()
        await rig.engine.userTookOver()
        #expect(await rig.until { await rig.engine.state == .paused })
        #expect(rig.backend.isStopped)
        let before = rig.typed.count
        await rig.engine.resume()
        await rig.show()
        #expect(await rig.until { await rig.engine.lastEnd != nil })
        #expect(!rig.backend.isStopped)
        #expect(rig.typed.dropFirst(before) == "after the pause")
        let end = await rig.engine.lastEnd
        #expect(end?.reason != .stopped && end?.outcome.state != .failed, "\(String(describing: end))")
    }

    /// After Esc twice, the next task the user starts types again.
    @Test func aNewTaskAfterTheStopSwitchLetsInputOutAgain() async throws {
        let rig = try await Rig([.lines("type \"\(Self.longText)\""), .lines("type \"second task\""), .lines("done \"typed\"")])
        #expect(await rig.engine.start(TaskRequest("type the alphabet", mode: .background)))
        #expect(await rig.until { rig.poster.count >= 10 })
        await rig.stopSwitch.stop(.doubleEscape)
        #expect(await rig.until { await rig.engine.lastEnd?.reason == .stopped })
        #expect(rig.backend.isStopped)
        let before = rig.typed.count
        await rig.show()
        #expect(await rig.engine.start(TaskRequest("type the second task", mode: .background)))
        #expect(await rig.until { await rig.engine.lastEnd != nil })
        #expect(await rig.engine.lastEnd?.reason != .stopped)
        #expect(!rig.backend.isStopped)
        #expect(rig.typed.dropFirst(before) == "second task")
    }
}
