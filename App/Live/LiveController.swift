import AppCore
import Foundation
import MacBridge

/// Starts and ends live conversations: the island's offer (what is sent
/// and to whom, every time), the consent the first time, the microphone
/// permission, then one `LiveRunner` on the app's own engine. Its updates
/// drive the island; its end releases the microphone and the guards.
///
/// Every action of the realtime model goes through the one command runner
/// (`LiveToolbox`): the same safety checks, password mask and Esc stop as
/// any task. Push-to-talk stays off while a conversation runs (the app
/// delegate does not open the speech recognizer then).
@MainActor
final class LiveController: LiveControl {
    private weak var model: AppModel?
    private weak var launcher: AgentLauncher?
    private let store: SettingsStore
    private let vendors: LiveVendors
    private let l10n: L10n
    /// No realtime vendor is set up: Settings, Models.
    var onSetupProblem: () -> Void = {}
    /// Push-to-talk has the microphone now: no conversation starts beside it.
    var voiceBusy: () -> Bool = { false }

    private var offered: (prepared: LiveVendors.Prepared, needsConsent: Bool)?
    private var runner: LiveRunner?
    private var audio: LiveAudioEngine?
    private var ticket: TaskSupervisor.Ticket?
    private var pump: Task<Void, Never>?
    private var keepCapturing: Task<Void, Never>?

    init(model: AppModel, launcher: AgentLauncher, store: SettingsStore, l10n: L10n) {
        self.model = model
        self.launcher = launcher
        self.store = store
        self.l10n = l10n
        vendors = LiveVendors(settings: store)
    }

    /// A conversation runs or connects.
    var isRunning: Bool { runner != nil }

    // MARK: LiveControl

    func offer() {
        guard let model, runner == nil, offered == nil, !model.taskRunning, !voiceBusy() else { return }
        let settings = store.current
        guard let plan = vendors.plan(settings),
            let prepared = vendors.prepare(plan, language: l10n.language, speaks: settings.voice.readAnswersAloud)
        else {
            model.showLiveUnavailable(recipient: "", .unavailable)
            onSetupProblem()
            return
        }
        let needsConsent = !vendors.consents.check(prepared.scope).isGranted
        guard model.showLiveOffer(recipient: prepared.recipient, needsConsent: needsConsent) else { return }
        offered = (prepared, needsConsent)
    }

    func cancel() {
        if let backend = offered?.prepared.backend { Task { await backend.close() } }
        offered = nil
        model?.showLiveEnd(.byUser)
    }

    func start() {
        guard let (prepared, needsConsent) = offered, let model else { return }
        offered = nil
        // Pressing "Agree and Start" is the agreement, recorded with the
        // notice version and the time.
        if needsConsent { _ = vendors.consents.grant(prepared.scope) }
        let microphone = MicrophoneCapture()
        switch microphone.authorization {
        case .authorized:
            launch(prepared)
        case .denied:
            model.showLiveUnavailable(recipient: prepared.recipient, .microphone)
        case .notDetermined:
            Task { @MainActor [weak self] in
                if await microphone.requestAccess() {
                    self?.launch(prepared)
                } else {
                    self?.model?.showLiveUnavailable(recipient: prepared.recipient, .microphone)
                }
            }
        }
    }

    func end() {
        if offered != nil {
            cancel()
            return
        }
        guard let runner else {
            model?.showLiveEnd(.byUser)
            return
        }
        // The microphone is released first thing; the island goes idle on
        // the runner's `.ended`.
        audio?.stop()
        Task { await runner.end() }
    }

    func setMuted(_ muted: Bool) { audio?.isMuted = muted }

    /// Quitting: the microphone goes now, the connection with the process.
    func shutdown() {
        audio?.stop()
        if let runner { Task { await runner.end() } }
    }

    // MARK: inside

    private func launch(_ prepared: LiveVendors.Prepared) {
        guard let model, let launcher, runner == nil else { return }
        guard !voiceBusy() else {
            model.showLiveEnd(.byUser)
            return
        }
        model.showLiveStarting(recipient: prepared.recipient)
        let mode = Self.mode(model.draftMode)
        let pieces = launcher.livePieces(mode: mode)
        let tasks = SessionLiveTasks(
            session: launcher.session, request: pieces.request,
            onEvent: { [weak self] e in
                guard Self.showsDelegated(e) else { return }
                Task { @MainActor in self?.model?.applyLive(.engine(e)) }
            })
        let toolbox = LiveToolbox(
            wiring: launcher.wiring, mode: { mode }, grounder: pieces.grounder, checker: pieces.checker, tasks: tasks)
        let audio = LiveAudioEngine()
        let runner = LiveRunner(
            conversation: LiveConversation(backend: prepared.backend, toolbox: toolbox, spoken: prepared.speaks),
            audio: audio, frames: launcher.wiring.frames, clock: launcher.wiring.clock,
            options: LiveRunner.Options(playVoice: prepared.speaks))
        self.runner = runner
        self.audio = audio
        model.setLiveMuted(false)
        ticket = launcher.liveBegan()
        let updates = runner.updates
        pump = Task { @MainActor [weak self] in
            for await u in updates {
                self?.model?.applyLive(u)
                if case .ended = u { self?.finished() }
            }
        }
        keepCapturing = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.launcher?.liveKeepsCapturing()
            }
        }
        // A refusal or a microphone that does not open ends the runner
        // with its reason, which the island then shows.
        let judge = pieces.judge
        Task {
            await launcher.prepareLiveGate(judge: judge)
            try? await runner.start()
        }
    }

    private func finished() {
        keepCapturing?.cancel()
        keepCapturing = nil
        audio?.stop()
        audio = nil
        if let ticket { launcher?.liveEnded(ticket) }
        ticket = nil
        runner = nil
        pump = nil
    }

    /// The live model acts in the background (it never moves the real
    /// pointer); dry run and guide never act.
    nonisolated static func mode(_ chosen: RunMode) -> RunMode {
        let mode = chosen.offeredOrDryRun
        return mode == .takeover ? .background : mode
    }

    /// What a task the live model handed over shows on the island: its
    /// steps, confirmations, questions, pauses and drawings. Its start and
    /// end stay out: the conversation keeps the island.
    nonisolated static func showsDelegated(_ e: EngineEvent) -> Bool {
        switch e {
        case .step, .confirm, .question, .paused, .notice, .draw: true
        default: false
        }
    }
}
