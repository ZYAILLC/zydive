import Foundation
import Synchronization
import Testing

@testable import MacBridge

/// A model inventory the test drives: statuses by language, and downloads
/// that report progress and finish when told.
final class ScriptedAssets: SpeechAssetBackend {
    private struct State {
        var statuses: [String: SpeechAssetStatus]
        var installs: [String] = []
        var progress: [String: @Sendable (Double) -> Void] = [:]
        var finish: [String: CheckedContinuation<Void, any Error>] = [:]
    }

    struct DownloadFailed: Error {}

    private let state: Mutex<State>

    init(_ statuses: [String: SpeechAssetStatus]) {
        state = Mutex(State(statuses: statuses))
    }

    func status(for locale: Locale) async -> SpeechAssetStatus {
        state.withLock { $0.statuses[locale.identifier] ?? .unsupported }
    }

    func install(_ locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        let id = locale.identifier
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            state.withLock { s in
                s.installs.append(id)
                s.progress[id] = progress
                s.finish[id] = c
            }
        }
    }

    func report(_ id: String, _ fraction: Double) {
        state.withLock { $0.progress[id] }?(fraction)
    }

    func complete(_ id: String, ok: Bool = true) {
        let c = state.withLock { s -> CheckedContinuation<Void, any Error>? in
            if ok { s.statuses[id] = .installed }
            return s.finish.removeValue(forKey: id)
        }
        if ok { c?.resume() } else { c?.resume(throwing: DownloadFailed()) }
    }

    var installs: [String] { state.withLock { $0.installs } }

    func waitForInstall(_ id: String) async -> Bool {
        for _ in 0..<100_000 {
            if state.withLock({ $0.finish[id] != nil }) { return true }
            await Task.yield()
        }
        return false
    }
}

/// Collects model states from `updates()`.
final class StateRecorder: Sendable {
    private final class Box: Sendable {
        let states = Mutex<[SpeechModelState]>([])
    }

    private let box = Box()
    private let task: Task<Void, Never>

    init(_ stream: AsyncStream<SpeechModelState>) {
        let box = self.box
        task = Task { for await s in stream { box.states.withLock { $0.append(s) } } }
    }

    var all: [SpeechModelState] { box.states.withLock { $0 } }

    func wait(for state: SpeechModelState) async -> Bool {
        for _ in 0..<100_000 {
            if all.last == state { return true }
            await Task.yield()
        }
        return false
    }

    func stop() { task.cancel() }
}

@Suite struct SpeechModelStoreTests {
    let en = Locale(identifier: "en-US")
    let zh = Locale(identifier: "zh-CN")

    @Test func anInstalledModelIsReady() async {
        let store = SpeechModelStore(backend: ScriptedAssets(["en-US": .installed]))
        #expect(await store.state == .checking)
        #expect(await store.refresh(en) == .installed)
        #expect(await store.state.isReady)
    }

    @Test func anUnsupportedLanguageIsSaidSoAndNothingIsDownloaded() async {
        let assets = ScriptedAssets([:])
        let store = SpeechModelStore(backend: assets)
        #expect(await store.refresh(Locale(identifier: "xx-YY")) == .unsupported)
        #expect(await store.install(Locale(identifier: "xx-YY")) == .unsupported)
        #expect(assets.installs.isEmpty)
    }

    @Test func aDownloadReportsProgressThenInstalled() async throws {
        let assets = ScriptedAssets(["zh-CN": .notInstalled])
        let store = SpeechModelStore(backend: assets)
        let states = StateRecorder(await store.updates())
        #expect(await store.refresh(zh) == .notInstalled)
        #expect(!(await store.state.isReady))
        let install = Task { await store.install(zh) }
        #expect(await assets.waitForInstall("zh-CN"))
        assets.report("zh-CN", 0.25)
        #expect(await states.wait(for: .downloading(fraction: 0.25)))
        assets.report("zh-CN", 0.75)
        #expect(await states.wait(for: .downloading(fraction: 0.75)))
        // A late, older report never moves the bar backwards.
        assets.report("zh-CN", 0.5)
        for _ in 0..<1_000 { await Task.yield() }
        #expect(await store.state == .downloading(fraction: 0.75))
        assets.complete("zh-CN")
        #expect(await install.value == .installed)
        #expect(await states.wait(for: .installed))
        #expect(
            states.all == [
                .checking, .notInstalled, .downloading(fraction: 0), .downloading(fraction: 0.25),
                .downloading(fraction: 0.75), .installed,
            ])
        states.stop()
    }

    @Test func aFailedDownloadCanBeRetried() async {
        let assets = ScriptedAssets(["en-US": .notInstalled])
        let store = SpeechModelStore(backend: assets)
        let first = Task { await store.install(en) }
        #expect(await assets.waitForInstall("en-US"))
        assets.complete("en-US", ok: false)
        #expect(await first.value == .failed)
        let second = Task { await store.install(en) }
        #expect(await assets.waitForInstall("en-US"))
        assets.complete("en-US")
        #expect(await second.value == .installed)
        #expect(assets.installs == ["en-US", "en-US"])
    }

    @Test func twoInstallRequestsShareOneDownload() async {
        let assets = ScriptedAssets(["en-US": .notInstalled])
        let store = SpeechModelStore(backend: assets)
        let a = Task { await store.install(en) }
        #expect(await assets.waitForInstall("en-US"))
        let b = Task { await store.install(en) }
        for _ in 0..<1_000 { await Task.yield() }
        assets.complete("en-US")
        #expect(await a.value == .installed)
        #expect(await b.value == .installed)
        #expect(assets.installs == ["en-US"])
    }

    @Test func switchingLanguageIgnoresTheOldDownload() async {
        let assets = ScriptedAssets(["en-US": .notInstalled, "zh-CN": .installed])
        let store = SpeechModelStore(backend: assets)
        let old = Task { await store.install(en) }
        #expect(await assets.waitForInstall("en-US"))
        #expect(await store.refresh(zh) == .installed)
        assets.report("en-US", 0.9)
        assets.complete("en-US", ok: false)
        _ = await old.value
        for _ in 0..<1_000 { await Task.yield() }
        #expect(await store.state == .installed)
        #expect(await store.locale?.identifier == "zh-CN")
    }

    @Test func aNewWatcherGetsTheCurrentStateFirst() async {
        let store = SpeechModelStore(backend: ScriptedAssets(["en-US": .installed]))
        await store.refresh(en)
        let states = StateRecorder(await store.updates())
        #expect(await states.wait(for: .installed))
        #expect(states.all == [.installed])
        states.stop()
    }
}
