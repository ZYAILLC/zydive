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
    private let store: SettingsStore
    /// One agy run at a time; quitting ends it.
    private let agySlot = AgyRunSlot()
    private var agyRun: AgyRun?
    /// Set on this actor before the first suspension of a start, so a
    /// second request meanwhile goes to the run being started.
    private var agyStarting = false
    private var agySink: AsyncStream<EngineEvent>.Continuation?
    /// Tasks other AI tools hand over (`zydive_run_task`).
    let externalTasks: ExternalTasks
    private var agyStopToken: StopSwitch.Token?
    private var routing: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    /// agy is not installed or signed in: show Settings, Models.
    var onAgyProblem: () -> Void = {}

    /// Shared with the bridge's closures, which run off the main actor.
    final class BridgeState: Sendable {
        private let values = Mutex<(defaultMode: RunMode, agyMode: RunMode?, userTask: Bool)>((.background, nil, false))

        var mode: RunMode { values.withLock { $0.agyMode ?? $0.defaultMode } }
        /// The user's default mode, whatever runs.
        var userMode: RunMode { values.withLock { $0.defaultMode } }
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
        self.store = store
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
            // The path chosen in Settings first.
            await AgyPlanModel.probe(locator: AgyLocator(userPath: store.current.agyPath), environment: environment)
        }
        let tasks = ExternalTasks(
            starter: AppTaskStarter(model: model), mode: { state.userMode },
            isStopped: { StopSwitch.shared.isStopped })
        externalTasks = tasks
        let host = host
        Task {
            await host.attach(StopSwitch.shared)
            await host.setTasks(tasks)
        }
        // The stop switch also stops a run that is still being started.
        let slot = agySlot
        agyStopToken = StopSwitch.shared.register(.stopAgents) { await slot.stop() }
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

    /// Quitting: agy and everything it started end first (SIGINT, SIGTERM,
    /// SIGKILL, then SIGKILL from here for whatever is left), within
    /// `AgyRun.quitLimit` seconds; agy runs in a process group of its own,
    /// so nothing else would end it. Then the service stops.
    func shutdown() {
        agySlot.endForQuit()
        let host = host
        CrashRelease.blocking(timeout: 1) {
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

    /// An agy run is being started or runs.
    var agyRunning: Bool { agyRun != nil || agyStarting }

    /// More words for the agy task (once it runs). False when none is
    /// starting or running.
    func say(_ text: String) -> Bool {
        guard agyRunning else { return false }
        let slot = agySlot
        Task { await slot.add(text) }
        return true
    }

    /// Starts `text` on agy. The stream ends with the run. A request while
    /// a run is being started or runs goes to that run: never a second agy.
    func startAgy(_ text: String, mode: RunMode) -> AsyncStream<EngineEvent> {
        let (stream, sink) = AsyncStream<EngineEvent>.makeStream(bufferingPolicy: .unbounded)
        if agyRunning {
            _ = say(text)
            sink.finish()
            return stream
        }
        agyStarting = true
        sink.yield(.state(.starting))
        let agyHost = AgyHost(
            options: AgyHost.Options(
                helper: AgyHelper(command: helperPath), label: l10n("island.agy.name")),
            access: host)
        let locator = AgyLocator(userPath: store.current.agyPath)
        let l10n = l10n
        let slot = agySlot
        Task { @MainActor [weak self] in
            let fail = { (key: String, code: FailureCode?) in
                sink.yield(.say(l10n(key)))
                sink.yield(.finished(TaskOutcome(state: .failed, summary: nil, failure: code)))
                sink.finish()
            }
            let begun = await slot.begin(text) { task in
                let agy: String
                switch await agyHost.prepare(locator) {
                case .success(let path): agy = path
                case .failure(let f): return .failure(f)
                }
                // A new request from the user: a stop before it does not hold it.
                StopSwitch.shared.rearm()
                do throws(AgyFailure) {
                    return .success(try await agyHost.start(agy: agy, task: task))
                } catch {
                    return .failure(error)
                }
            }
            let run: AgyRun
            switch begun {
            case .joined, .closed:
                sink.finish()
                return
            case .failed(let f):
                self?.agyStarting = false
                switch f {
                case .notInstalled:
                    fail("island.agy.notInstalled", .permissionMissing)
                    self?.onAgyProblem()
                case .signedOut, .loginUnknown:
                    fail("island.agy.signedOut", .permissionMissing)
                    self?.onAgyProblem()
                default:
                    fail("island.agy.couldNotStart", nil)
                }
                return
            case .started(let r):
                run = r
            }
            guard let self else {
                _ = await slot.stop()
                sink.finish()
                return
            }
            self.agyStarting = false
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

/// Starts the tasks other AI tools hand over on the island, as the tool's
/// (never the user's) request.
@MainActor
final class AppTaskStarter: ExternalTaskStarter {
    private weak var model: AppModel?

    init(model: AppModel) {
        self.model = model
    }

    func startTask(_ text: String, mode: RunMode, origin: RequestOrigin) async -> ExternalTaskLaunch {
        model?.startExternal(text, mode: mode, origin: origin) ?? .unavailable
    }

    func stopTask() async {
        model?.stop()
    }
}
