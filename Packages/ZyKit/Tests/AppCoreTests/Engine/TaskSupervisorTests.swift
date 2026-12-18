import Foundation
import Testing

@testable import AppCore

/// The guards next to a task (input watch, hold watchdog, secure-input
/// watch, reading aloud) follow every task the same way: a new one, one
/// continued after a limit stopped it, and one a newer task replaced.
@MainActor
@Suite struct TaskSupervisorTests {
    /// Records what the supervisor asked of the guards.
    final class FakeGuards: TaskGuards {
        enum Call: Equatable {
            case arm(RunMode)
            case update(TaskWatchState)
            case disarm
            case listen(Bool)
            case stopReading
        }
        var calls: [Call] = []
        var armed = false
        var lastWatch: TaskWatchState?

        func arm(mode: RunMode) {
            calls.append(.arm(mode))
            armed = true
        }
        func update(_ watch: TaskWatchState) {
            calls.append(.update(watch))
            lastWatch = watch
        }
        func disarm() {
            calls.append(.disarm)
            armed = false
        }
        func listen(_ on: Bool) {
            calls.append(.listen(on))
            listening = on
        }
        func stopReading() { calls.append(.stopReading) }
        var listening = false
    }

    final class Counter { var n = 0 }

    static let target = TargetProcess(pid: 4242, startedAt: Date(timeIntervalSince1970: 1), bundleID: "com.example.notes")

    static func stream(_ events: [EngineEvent]) -> AsyncStream<EngineEvent> {
        AsyncStream { c in
            for e in events { c.yield(e) }
            c.finish()
        }
    }

    static let done = EngineEvent.finished(TaskOutcome(state: .done, summary: "Done.", failure: nil))

    @Test func aTaskIsGuardedFromBeforeItsFirstEventUntilItEnds() async {
        let guards = FakeGuards()
        let supervisor = TaskSupervisor(guards: guards)
        let ticket = supervisor.begin(mode: .background)
        #expect(guards.armed && supervisor.isGuarding)
        #expect(guards.calls.first == .arm(.background))
        var delivered = 0
        await supervisor.follow(
            ticket, Self.stream([.state(.working), .target(Self.target), .step(StepUpdate(id: 1, text: "scroll", status: .active)), Self.done])
        ) { _ in delivered += 1 }
        #expect(delivered == 4, "every event reaches the island")
        #expect(!guards.armed && !supervisor.isGuarding)
        #expect(guards.calls.last == .disarm)
    }

    /// The takeover watch gets the engine's target, from the `.target`
    /// event, in the task's own mode; it never guesses from the front app.
    @Test func theWatchGetsTheEnginesTargetAndFollowsItsChanges() async {
        let guards = FakeGuards()
        let supervisor = TaskSupervisor(guards: guards)
        let ticket = supervisor.begin(mode: .background)
        #expect(guards.lastWatch == TaskWatchState(state: .starting, mode: .background, target: nil))
        let other = TargetProcess(pid: 77, startedAt: .distantPast, bundleID: "com.example.mail")
        let (events, sink) = AsyncStream<EngineEvent>.makeStream()
        let follow = Task { await supervisor.follow(ticket, events) { _ in } }
        sink.yield(.state(.working))
        sink.yield(.target(Self.target))
        await Self.settle { guards.lastWatch?.target == 4242 }
        #expect(guards.lastWatch == TaskWatchState(state: .working, mode: .background, target: 4242))
        sink.yield(.target(other))
        await Self.settle { guards.lastWatch?.target == 77 }
        #expect(guards.lastWatch?.target == 77)
        sink.yield(.target(nil))
        await Self.settle { guards.lastWatch?.target == nil }
        #expect(guards.lastWatch == TaskWatchState(state: .working, mode: .background, target: nil))
        sink.yield(Self.done)
        sink.finish()
        await follow.value
        #expect(guards.calls.last == .disarm)
    }

    /// Continuing a task a limit stopped gets a new stream; it is armed,
    /// followed and disarmed exactly like a new task.
    @Test func aContinuedTaskIsArmedAndDisarmedLikeANewOne() async {
        let guards = FakeGuards()
        let supervisor = TaskSupervisor(guards: guards)
        let first = supervisor.begin(mode: .takeover)
        await supervisor.follow(
            first, Self.stream([.state(.working), .finished(TaskOutcome(state: .failed, summary: nil, failure: nil))])
        ) { _ in }
        #expect(!guards.armed)
        guards.calls = []

        let continued = supervisor.begin(mode: .takeover)
        #expect(guards.armed)
        #expect(guards.calls.first == .arm(.takeover))
        let (events, sink) = AsyncStream<EngineEvent>.makeStream()
        let follow = Task { await supervisor.follow(continued, events) { _ in } }
        sink.yield(.state(.working))
        sink.yield(.target(Self.target))
        await Self.settle { guards.lastWatch?.target == 4242 }
        #expect(guards.lastWatch == TaskWatchState(state: .working, mode: .takeover, target: 4242))
        sink.yield(Self.done)
        sink.finish()
        await follow.value
        #expect(!guards.armed && guards.calls.last == .disarm)
    }

    /// Continue on a paused task brings no new stream: the paused task
    /// keeps the guards, with its current state.
    @Test func nothingToContinueGivesTheGuardsBackToTheRunningTask() async {
        let guards = FakeGuards()
        let supervisor = TaskSupervisor(guards: guards)
        let running = supervisor.begin(mode: .background)
        let (events, sink) = AsyncStream<EngineEvent>.makeStream()
        let seen = Counter()
        let follow = Task { await supervisor.follow(running, events) { _ in seen.n += 1 } }
        sink.yield(.target(Self.target))
        sink.yield(.state(.paused))
        await Self.settle { guards.lastWatch?.state == .paused }

        let resume = supervisor.begin(mode: .background)
        // The paused task goes on in its own stream meanwhile.
        sink.yield(.state(.working))
        await Self.settle { seen.n == 3 }
        #expect(guards.lastWatch?.state == .starting, "the resume ticket held the guards meanwhile")
        supervisor.abandon(resume)
        #expect(guards.armed)
        #expect(guards.lastWatch == TaskWatchState(state: .working, mode: .background, target: 4242))
        sink.yield(Self.done)
        sink.finish()
        await follow.value
        #expect(!guards.armed && guards.calls.last == .disarm)
    }

    @Test func aRequestThatStartsNothingWithNoTaskRunningDisarms() {
        let guards = FakeGuards()
        let supervisor = TaskSupervisor(guards: guards)
        let ticket = supervisor.begin(mode: .background)
        supervisor.abandon(ticket)
        #expect(!guards.armed && !supervisor.isGuarding)
    }

    /// A task replaced by a newer one (an instant command stopped by the
    /// next request) ends later; it must not disarm the newer task.
    @Test func aReplacedTaskEndingLaterLeavesTheNewerTaskGuarded() async {
        let guards = FakeGuards()
        let supervisor = TaskSupervisor(guards: guards)
        let old = supervisor.begin(mode: .background)
        let (oldEvents, oldSink) = AsyncStream<EngineEvent>.makeStream()
        let oldFollow = Task { await supervisor.follow(old, oldEvents) { _ in } }
        let new = supervisor.begin(mode: .takeover)
        let (newEvents, newSink) = AsyncStream<EngineEvent>.makeStream()
        let newFollow = Task { await supervisor.follow(new, newEvents) { _ in } }
        newSink.yield(.state(.working))
        await Self.settle { guards.lastWatch?.state == .working }
        oldSink.yield(.finished(TaskOutcome(state: .stopped, summary: nil, failure: .cancelled)))
        oldSink.finish()
        await oldFollow.value
        #expect(guards.armed && supervisor.isGuarding)
        #expect(guards.lastWatch == TaskWatchState(state: .working, mode: .takeover, target: nil))
        newSink.yield(Self.done)
        newSink.finish()
        await newFollow.value
        #expect(!guards.armed)
    }

    /// The done summary is read after the task (and its input watch) ended:
    /// the stop button, the stop shortcut and Esc on the island still stop
    /// the reading.
    @Test func stopAndEscStopReadingAfterTheTaskEnded() async {
        let guards = FakeGuards()
        let supervisor = TaskSupervisor(guards: guards)
        let ticket = supervisor.begin(mode: .background)
        await supervisor.follow(ticket, Self.stream([.state(.working), Self.done])) { _ in }
        #expect(!supervisor.isGuarding)
        guards.calls = []
        supervisor.userStopped()
        supervisor.escapePressed()
        #expect(guards.calls == [.stopReading, .stopReading])
    }

    /// The summary is read after the task ended: the Esc watch keeps
    /// running exactly while it is read, then stops.
    @Test func escIsWatchedWhileTheSummaryIsReadAfterTheTask() async {
        let guards = FakeGuards()
        let supervisor = TaskSupervisor(guards: guards)
        let ticket = supervisor.begin(mode: .background)
        await supervisor.follow(ticket, Self.stream([.state(.working), Self.done])) { _ in }
        #expect(guards.calls.last == .disarm, "nothing is read yet: no watch")
        #expect(!guards.listening)
        supervisor.readingChanged(true)
        #expect(guards.calls.last == .listen(true))
        #expect(guards.listening)
        supervisor.readingChanged(true)
        #expect(guards.calls.filter { $0 == .listen(true) }.count == 1, "no change, no call")
        supervisor.readingChanged(false)
        #expect(guards.calls.last == .listen(false))
        #expect(!guards.listening && !guards.armed)
    }

    /// Reading that started while the task ran (a `say`) and goes on after
    /// it ended keeps the Esc watch; while a task runs its own watch hears
    /// Esc, so nothing else is started.
    @Test func readingThatOutlastsTheTaskKeepsTheEscWatch() async {
        let guards = FakeGuards()
        let supervisor = TaskSupervisor(guards: guards)
        let ticket = supervisor.begin(mode: .background)
        let (events, sink) = AsyncStream<EngineEvent>.makeStream()
        let follow = Task { await supervisor.follow(ticket, events) { _ in } }
        sink.yield(.state(.working))
        supervisor.readingChanged(true)
        #expect(!guards.calls.contains(.listen(true)), "the task's own watch is running")
        sink.yield(Self.done)
        sink.finish()
        await follow.value
        #expect(Array(guards.calls.suffix(2)) == [.disarm, .listen(true)])
        #expect(guards.listening)
        // A new task takes the watch over; when it ends and reading is over, all stops.
        let next = supervisor.begin(mode: .background)
        supervisor.readingChanged(false)
        #expect(guards.calls.last != .listen(false))
        await supervisor.follow(next, Self.stream([Self.done])) { _ in }
        #expect(guards.calls.last == .disarm)
    }

    /// Nothing began (the words went to no task): with reading under way
    /// the Esc watch stays.
    @Test func anAbandonedTicketKeepsTheEscWatchWhileReading() {
        let guards = FakeGuards()
        let supervisor = TaskSupervisor(guards: guards)
        supervisor.readingChanged(true)
        #expect(guards.calls == [.listen(true)])
        let ticket = supervisor.begin(mode: .background)
        supervisor.abandon(ticket)
        #expect(Array(guards.calls.suffix(2)) == [.disarm, .listen(true)])
    }

    /// Lets the follow task run until `condition` holds (bounded).
    static func settle(_ condition: () -> Bool) async {
        for _ in 0..<10_000 where !condition() { await Task.yield() }
        if !condition() {
            for _ in 0..<2_000 where !condition() { try? await Task.sleep(for: .milliseconds(1)) }
        }
    }
}
