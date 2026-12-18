import Foundation
import Synchronization
import Testing

@testable import AppCore

/// Answers handed out in order: a call waits until the test gives its
/// answer, or takes one given in advance.
final class Script<Answer: Sendable>: Sendable {
    private struct State {
        var calls = 0
        var answers: [Answer] = []
        var waiting: [CheckedContinuation<Answer, Never>] = []
    }

    private let state = Mutex(State())

    var calls: Int { state.withLock { $0.calls } }

    func next() async -> Answer {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { s -> Answer? in
                s.calls += 1
                guard !s.answers.isEmpty else {
                    s.waiting.append(continuation)
                    return nil
                }
                return s.answers.removeFirst()
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }

    func answer(_ answer: Answer) {
        let waiting = state.withLock { s -> CheckedContinuation<Answer, Never>? in
            guard !s.waiting.isEmpty else {
                s.answers.append(answer)
                return nil
            }
            return s.waiting.removeFirst()
        }
        waiting?.resume(returning: answer)
    }
}

/// The update machinery under the test's control.
final class FakeUpdateService: UpdateService {
    let checks = Script<UpdateCheckResult>()
    let prepares = Script<Result<StagedUpdate, UpdateFailure>>()
    let installs = Script<UpdateFailure?>()

    func check() async -> UpdateCheckResult { await checks.next() }

    func prepare(_ offer: UpdateOffer, progress: @escaping @Sendable (Double) -> Void) async
        -> Result<StagedUpdate, UpdateFailure>
    {
        await prepares.next()
    }

    func install(_ staged: StagedUpdate) async -> UpdateFailure? { await installs.next() }

    func discard() async {}
}

/// What the controller did to reopen and quit the app.
@MainActor
final class AppExits {
    var relaunchWorks = true
    var relaunches: [URL] = []
    var quits = 0
}

@MainActor
struct UpdateControllerHarness {
    let settings = SettingsHarness()
    let service = FakeUpdateService()
    let exits = AppExits()
    let sink = MemoryLogSink()
    let suite = "zk-update-controller-\(UUID().uuidString)"
    let running = RunningApp(
        url: URL(fileURLWithPath: "/Applications/Sample.app", isDirectory: true), bundleID: UpdateSamples.bundleID,
        version: UpdateVersion("1.0.0")!, system: SystemVersion(major: 26))
    let controller: UpdateController

    init(automatic: Bool = false) {
        let exits = exits
        controller = UpdateController(
            service: service, running: running, settings: settings.model, defaults: UserDefaults(suiteName: suite)!,
            log: AppLog(sink: sink),
            relaunch: { app in
                exits.relaunches.append(app)
                return exits.relaunchWorks
            },
            quit: { exits.quits += 1 })
        if automatic { settings.model.update { $0.checkUpdatesAutomatically = true } }
    }

    var offer: UpdateOffer { UpdateOffer(manifest: UpdateSamples.manifest(), current: running.version) }

    var staged: StagedUpdate {
        StagedUpdate(offer: offer, app: Updater.stagedURL(nextTo: running.url))
    }

    /// Checks, downloads and stages, leaving "Restart to Install" on show.
    func makeReady() async {
        controller.checkNow()
        service.checks.answer(.available(offer))
        await controller.settled()
        controller.download()
        service.prepares.answer(.success(staged))
        await controller.settled()
    }

    func cleanUp() { UserDefaults().removePersistentDomain(forName: suite) }
}

/// The About page's update flow with a scripted updater: one check at a
/// time, answers never undo a later step, and the app quits only when its
/// reopening is arranged.
@MainActor @Suite struct UpdateControllerTests {
    @Test func aClickDuringTheAutomaticCheckJoinsIt() async {
        let h = UpdateControllerHarness(automatic: true)
        defer { h.cleanUp() }
        h.controller.tick()
        #expect(h.controller.phase == .idle)
        h.controller.checkNow()
        #expect(h.controller.phase == .checking)
        h.controller.checkNow()
        h.controller.tick()
        h.service.checks.answer(.upToDate)
        await h.controller.settled()
        // Shown as the click's answer (the automatic check alone keeps quiet).
        guard case .upToDate = h.controller.phase else {
            Issue.record("expected up to date, got \(h.controller.phase)")
            return
        }
        #expect(h.service.checks.calls == 1)
    }

    @Test func aSecondClickDoesNotStartAnotherCheck() async {
        let h = UpdateControllerHarness()
        defer { h.cleanUp() }
        h.controller.checkNow()
        h.controller.checkNow()
        h.service.checks.answer(.available(h.offer))
        await h.controller.settled()
        #expect(h.controller.phase == .available(h.offer))
        #expect(h.service.checks.calls == 1)
    }

    @Test func theAutomaticCheckKeepsQuietAboutFailures() async {
        let h = UpdateControllerHarness(automatic: true)
        defer { h.cleanUp() }
        h.controller.tick()
        h.service.checks.answer(.failed(.network))
        await h.controller.settled()
        #expect(h.controller.phase == .idle)
        #expect(h.controller.note == nil)
        #expect(h.service.checks.calls == 1)
    }

    /// The case the review found: a click during the automatic check used
    /// to start a second check, whose late answer could undo a download
    /// and allow a second one into the same folder.
    @Test func anAnswerNeverUndoesADownloadNorStartsASecondOne() async {
        let h = UpdateControllerHarness(automatic: true)
        defer { h.cleanUp() }
        h.controller.tick()
        h.controller.checkNow()
        h.service.checks.answer(.available(h.offer))
        await h.controller.settled()
        #expect(h.controller.phase == .available(h.offer))
        h.controller.download()
        #expect(h.controller.phase == .downloading(h.offer, fraction: 0))
        h.controller.checkNow()
        h.controller.tick()
        h.controller.download()
        #expect(h.controller.phase == .downloading(h.offer, fraction: 0))
        h.service.prepares.answer(.success(h.staged))
        await h.controller.settled()
        #expect(h.controller.phase == .ready(h.staged))
        #expect(h.service.checks.calls == 1)
        #expect(h.service.prepares.calls == 1)
    }

    @Test func aSuccessfulInstallReopensThenQuits() async {
        let h = UpdateControllerHarness()
        defer { h.cleanUp() }
        await h.makeReady()
        h.service.installs.answer(nil)
        h.controller.installAndRestart()
        #expect(h.controller.phase == .installing)
        await h.controller.settled()
        #expect(h.exits.relaunches == [h.running.url])
        #expect(h.exits.quits == 1)
        #expect(h.sink.entries.isEmpty)
    }

    @Test func whenTheAppCannotReopenItStaysOpenAndSaysSo() async {
        let h = UpdateControllerHarness()
        defer { h.cleanUp() }
        await h.makeReady()
        h.exits.relaunchWorks = false
        h.service.installs.answer(nil)
        h.controller.installAndRestart()
        await h.controller.settled()
        #expect(h.exits.relaunches.count == 1)
        #expect(h.exits.quits == 0)
        #expect(h.controller.phase == .installed(UpdateVersion("1.1.0")!))
        let entries = h.sink.entries
        #expect(entries.map(\.kind) == ["update_relaunch"])
        #expect(entries.first?.fields["failure"] == .code("relaunchFailed"))
        let text = entries.map { "\($0.fields)" }.joined()
        #expect(!text.contains("/"))
        #expect(!text.contains("Sample"))
        // No further checks against the old version still running.
        h.controller.checkNow()
        h.controller.tick()
        #expect(h.service.checks.calls == 1)
        // "Quit" is the way on; it only works in this state.
        h.controller.quitToReopen()
        #expect(h.exits.quits == 1)
    }

    @Test func aFailedInstallNeitherReopensNorQuits() async {
        let h = UpdateControllerHarness()
        defer { h.cleanUp() }
        await h.makeReady()
        h.service.installs.answer(.installFailed)
        h.controller.installAndRestart()
        await h.controller.settled()
        #expect(h.controller.phase == .failed(.installFailed))
        #expect(h.exits.relaunches.isEmpty)
        #expect(h.exits.quits == 0)
        h.controller.quitToReopen()
        #expect(h.exits.quits == 0)
    }

    @Test func installingWaitsForTheRunningTask() async {
        let h = UpdateControllerHarness()
        defer { h.cleanUp() }
        await h.makeReady()
        h.controller.isBusy = { true }
        h.controller.installAndRestart()
        await h.controller.settled()
        #expect(h.controller.note == .taskRunning)
        #expect(h.controller.phase == .ready(h.staged))
        #expect(h.service.installs.calls == 0)
        #expect(h.exits.quits == 0)
    }
}
