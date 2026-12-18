import AgentHost
import AppCore
import AppKit
import MacBridge
import Synchronization

/// The MCP service and Antigravity in the app.
///
/// - Other AI tools: the service listens while "Other AI tools" is on
///   (`OtherToolsModel` follows the setting). What a tool does shows in the
///   island under the tool's name; every action asks there first.
/// - Antigravity: when it is the task model, requests that need a model go
///   to an agy run instead of the task loop. Its actions come back through
///   the same service, as hosted calls, and show in the island as the
///   task's steps.
///
/// Both act through the agent session's one command runner (safety gate,
/// run modes, the stop switch), on the session's capture.
@MainActor
final class AgentTools {
    let host: MCPHost
    let otherTools: OtherToolsModel
    let agyPlan: AgyPlanModel
    private weak var model: AppModel?
    private let l10n: L10n
    private let state: BridgeState
    private let helperPath: String
    private var agyRun: AgyRun?
    private var agySink: AsyncStream<EngineEvent>.Continuation?
    private var routing: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    /// agy is not installed or signed in: show Settings, Models.
    var onAgyProblem: () -> Void = {}

    /// Shared with the bridge's closures, which run off the main actor.
    final class BridgeState: Sendable {
        private let values = Mutex<(defaultMode: RunMode, agyMode: RunMode?, userTask: Bool)>((.background, nil, false))

        var mode: RunMode { values.withLock { $0.agyMode ?? $0.defaultMode } }
        var busy: Bool { values.withLock { $0.userTask } }
        func setDefaultMode(_ m: RunMode) { values.withLock { $0.defaultMode = m } }
        func setAgyMode(_ m: RunMode?) { values.withLock { $0.agyMode = m } }
        func setUserTask(_ on: Bool) { values.withLock { $0.userTask = on } }
    }

    init(
        session: AgentSession, wiring: AgentWiring, model: AppModel, store: SettingsStore, settings: SettingsModel, l10n: L10n,
        scope: @escaping @Sendable () async -> ShareScope
    ) {
        self.model = model
        self.l10n = l10n
        let state = BridgeState()
        state.setDefaultMode(store.current.effectiveDefaultMode)
        self.state = state
        let (events, sink) = AsyncStream<MCPEvent>.makeStream(bufferingPolicy: .unbounded)
        let bridge = ComputerBridge(
            wiring: wiring, mode: { state.mode }, isBusy: { state.busy },
            warmUp: { await session.warmUp(await scope()) }, coolDown: { await session.coolDown(after: 10) },
            emit: { sink.yield($0) })
        host = MCPHost(tokens: AccessTokens(vault: KeychainTokenVault()), computer: bridge)
        helperPath = Self.helperURL.path(percentEncoded: false)
        otherTools = OtherToolsModel(host: host, helperPath: helperPath)
        let environment = ProcessInfo.processInfo.environment
        agyPlan = AgyPlanModel(settings: settings, consents: ConsentStore(settings: store)) {
            await AgyPlanModel.probe(locator: AgyLocator(), environment: environment)
        }
        let host = host
        Task { await host.attach(StopSwitch.shared) }
        routing = Task { [weak self] in
            for await event in events { self?.route(event) }
        }
        let changes = store.changes()
        watch = Task { [weak self] in
            for await s in changes { self?.state.setDefaultMode(s.effectiveDefaultMode) }
        }
    }

    /// `zydive-mcp`, next to the app's executable.
    static var helperURL: URL {
        (Bundle.main.executableURL ?? Bundle.main.bundleURL).deletingLastPathComponent()
            .appending(path: Brand.helperName, directoryHint: .notDirectory)
    }

    /// The user's own task (task loop or instant command) runs: tools wait.
    func userTask(_ running: Bool) {
        state.setUserTask(running)
    }

    func shutdown() {
        let run = agyRun
        let host = host
        CrashRelease.blocking {
            _ = await run?.stop()
            try? await host.setEnabled(false)
        }()
        routing?.cancel()
        watch?.cancel()
    }

    // MARK: island

    private func route(_ event: MCPEvent) {
        otherTools.handle(event)
        switch event {
        case .connected:
            break
        case .disconnected(let client):
            if !client.isHosted { model?.endExternal(client.label) }
        case .engine(let client, let e):
            if client.isHosted {
                // The run's own report ends the task, not the tool's `done`.
                if case .finished = e { return }
                agySink?.yield(e)
            } else {
                model?.showExternal(e, tool: client.label)
            }
        }
    }

    // MARK: Antigravity

    var agyRunning: Bool { agyRun != nil }

    /// More words for the running agy task. False when none runs.
    func say(_ text: String) -> Bool {
        guard let run = agyRun else { return false }
        Task { await run.add(text) }
        return true
    }

    /// Starts `text` on agy. The stream ends with the run.
    func startAgy(_ text: String, mode: RunMode) -> AsyncStream<EngineEvent> {
        let (stream, sink) = AsyncStream<EngineEvent>.makeStream(bufferingPolicy: .unbounded)
        sink.yield(.state(.starting))
        let agyHost = AgyHost(
            options: AgyHost.Options(
                helper: AgyHelper(command: helperPath), label: l10n("island.agy.name")),
            access: host)
        let l10n = l10n
        Task { @MainActor [weak self] in
            let fail = { (key: String, code: FailureCode?) in
                sink.yield(.say(l10n(key)))
                sink.yield(.finished(TaskOutcome(state: .failed, summary: nil, failure: code)))
                sink.finish()
            }
            let agy: String
            switch await agyHost.prepare(AgyLocator()) {
            case .success(let path):
                agy = path
            case .failure(let f):
                fail(f == .notInstalled ? "island.agy.notInstalled" : "island.agy.signedOut", .permissionMissing)
                self?.onAgyProblem()
                return
            }
            // A new request from the user: a stop before it does not hold it.
            StopSwitch.shared.rearm()
            let run: AgyRun
            do {
                run = try await agyHost.start(agy: agy, task: text)
            } catch {
                fail("island.agy.couldNotStart", nil)
                return
            }
            guard let self else {
                _ = await run.stop()
                sink.finish()
                return
            }
            self.agyRun = run
            self.agySink = sink
            self.state.setAgyMode(mode)
            await run.attach(StopSwitch.shared)
            for await e in run.events {
                let (events, note) = AgyTaskEvents.map(e)
                if let note { sink.yield(.say(self.text(note))) }
                for event in events { sink.yield(event) }
            }
            self.agyRun = nil
            self.agySink = nil
            self.state.setAgyMode(nil)
            sink.finish()
        }
        return stream
    }

    private func text(_ note: AgyTaskEvents.Note) -> String {
        switch note {
        case .slow(let s): l10n("island.agy.slow", s)
        case .quiet(let s): l10n("island.agy.quiet", s)
        case .refusedTool(let name): l10n("island.agy.refusedTool", name)
        }
    }
}
