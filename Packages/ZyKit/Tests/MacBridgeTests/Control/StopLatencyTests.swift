import AppCore
import CoreGraphics
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import MacBridge

/// Records when each event would have gone out, taking `pace` per event
/// like the window server does. Applies the stop flag like the real poster.
final class PacedPoster: EventPosting {
    struct Entry: Sendable {
        let at: UInt64
        let event: OSEvent
    }

    private let entries = Mutex<[Entry]>([])
    private let stop: InputStopSignal
    private let pace: UInt32

    init(stop: InputStopSignal, paceMicroseconds: UInt32 = 300) {
        self.stop = stop
        pace = paceMicroseconds
    }

    var log: [Entry] { entries.withLock { $0 } }
    var count: Int { entries.withLock { $0.count } }

    func post(_ e: OSEvent, to target: PostTarget) throws(PostError) {
        if stop.isStopped, !e.isRelease { throw .stopped }
        usleep(pace)
        let now = DispatchTime.now().uptimeNanoseconds
        entries.withLock { $0.append(Entry(at: now, event: e)) }
    }
}

/// Esc twice must stop the input within 50 ms: from the moment the second
/// Esc reaches the event monitor to the last event that still goes out.
/// Measured on the real input path (`MacInputBackend` typing a long text on
/// its own queue, real waits between pieces) with a recording poster, and
/// the real monitor logic fed a synthetic Esc. Nothing reaches the system.
@Suite(.serialized) struct StopLatencyTests {
    static let budgetMs = 50.0

    func oneRun() async throws -> (latencyMs: Double, sentBefore: Int, result: ActionResult) {
        let stop = InputStopSignal()
        let poster = PacedPoster(stop: stop)
        let env = InputEnvironment(
            clock: SystemSessionClock(), stop: stop, poster: poster, layout: KeyboardLayout(table: [:]),
            injected: InjectedInput(), windows: { [] }, isAlive: { _ in true }, canPost: { true }, opener: NoOpener(),
            useAccessibility: false, textSettle: 0,
            blockingSleep: { usleep(useconds_t(max(0, $0) * 1_000_000)) })
        let backend = MacInputBackend(environment: env)
        let relay = StopRelay(input: stop, release: { Task { await backend.releaseAll() } })
        let tap = UserInputTap(
            clock: SystemSessionClock(), input: stop, relay: relay, taps: FakeEventTaps(), desktop: .none)
        tap.setTask(.init(state: .working, mode: .background, target: InputTesting.fakeTarget.pid))

        let text = String(repeating: "stop latency check ", count: 2000)  // 38 000 characters: seconds of typing
        let typing = Task { await InputTesting.run(backend, .type(text)) }
        // Let the typing get going.
        for _ in 0..<500 where poster.count < 40 { try await Task.sleep(nanoseconds: 2_000_000) }
        let sentBefore = poster.count

        let esc = SyntheticEvents.key(53, down: true)
        tap.process(.keyDown, esc)
        try await Task.sleep(nanoseconds: 120_000_000)
        let pressed = DispatchTime.now().uptimeNanoseconds
        tap.process(.keyDown, esc)
        let result = await typing.value

        let lastSent = poster.log.filter { !$0.event.isRelease }.map(\.at).max() ?? pressed
        let latency = lastSent > pressed ? Double(lastSent - pressed) / 1e6 : 0
        #expect(relay.isTriggered)
        return (latency, sentBefore, result)
    }

    @Test func escTwiceStopsTheInputWithin50Milliseconds() async throws {
        var worst = 0.0
        for _ in 0..<5 {
            let run = try await oneRun()
            #expect(run.sentBefore >= 40, "typing was under way when Esc came")
            #expect(run.result.code == .cancelled)
            worst = max(worst, run.latencyMs)
        }
        print("MEASURED second Esc to last event: worst of 5 runs \(String(format: "%.2f", worst)) ms (budget \(Self.budgetMs) ms)")
        #expect(worst <= Self.budgetMs)
    }
}
