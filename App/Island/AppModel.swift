import AppCore
import AppKit
import MacBridge
import Observation

/// Starts tasks for the island. The island never calls into the engine: it
/// hands the request here and reads the returned event stream.
@MainActor
protocol TaskLauncher: AnyObject {
    /// Starts `text` in `mode`. Confirmations and questions are answered
    /// through `gate`; everything else arrives on the stream.
    func start(_ text: String, mode: RunMode, gate: any UserGate) -> AsyncStream<EngineEvent>
    func stop()
    /// Continue after a pause.
    func resume()
    /// Guide mode: the user did the step shown; go to the next one.
    func nextStep()
    /// "Check again" after a result that could not be confirmed.
    func checkAgain()
    /// Esc on the island: reading aloud stops.
    func escapePressed()
    /// Seconds since the user last used the mouse or keyboard outside the
    /// island, as the input watch saw it (infinity when unknown).
    var userIdleSeconds: Double { get }
}

/// What the interface shows, for the island and the menu bar.
///
/// Driven only by the engine's event stream (`consume`) and the user's own
/// actions on the island; the rules live in `IslandPresenter` (AppCore),
/// where they are tested.
@MainActor @Observable
final class AppModel {
    private(set) var island = IslandPresenter()
    /// The text box.
    var draft = ""
    /// The answer field of a question.
    var answerDraft = ""
    /// The mode the next task starts in.
    var draftMode: RunMode = .background
    /// The model the next task uses, as the text box row shows it; nil
    /// until one is set up.
    var modelName: String?
    /// Accessibility display options (kept current by the controller).
    var reduceMotion = false
    var increaseContrast = false
    /// Nothing can run yet: no model is set up.
    private(set) var setupMissing = false
    /// Who started what the island shows: the user, a routine, another AI
    /// tool (History records it).
    private(set) var origin: RequestOrigin = .user
    /// The other AI tool whose actions the island shows now, by the name
    /// the user gave its token.
    private(set) var externalTool: String?
    /// A how-to request is being shown in guide mode: the mode "Do it for
    /// me" runs it in afterwards; nil otherwise.
    private(set) var doItMode: RunMode?

    @ObservationIgnored let l10n: L10n
    @ObservationIgnored let clock: any SessionClock
    @ObservationIgnored let gate = IslandUserGate()
    @ObservationIgnored weak var launcher: (any TaskLauncher)?
    /// Starts listening (the microphone buttons); nil until voice input exists.
    @ObservationIgnored var onTalk: (() -> Void)?
    /// Picks the mode a task really starts in (the first task after
    /// onboarding is a dry run, `FirstRunDryRun`).
    @ObservationIgnored var adjustMode: (RunMode) -> RunMode = { $0 }
    /// Hears every engine event after the island (reading aloud).
    @ObservationIgnored var onEvent: (EngineEvent) -> Void = { _ in }
    /// A request may come soon (the text box opened): capture can start.
    @ObservationIgnored var onPrepare: () -> Void = {}
    /// The text box closed without a request.
    @ObservationIgnored var onRelax: () -> Void = {}
    /// Called with what VoiceOver should say after each change.
    @ObservationIgnored var announce: (IslandAnnouncement) -> Void = { _ in }
    /// A fixed time for offscreen rendering.
    @ObservationIgnored var frozenNow: Double?
    @ObservationIgnored private var events: Task<Void, Never>?

    init(l10n: L10n, clock: any SessionClock = SystemSessionClock()) {
        self.l10n = l10n
        self.clock = clock
    }

    func now() -> Double { frozenNow ?? clock.now() }

    var taskRunning: Bool {
        switch island.phase {
        case .acting, .collapsed, .confirm, .question, .takeover, .capturePaused, .guide: true
        case .dryRun: !island.dryRunReady
        default: false
        }
    }

    // MARK: - Engine events

    /// Reads `stream` until it ends, updating the island on the main actor.
    func consume(_ stream: AsyncStream<EngineEvent>) {
        events?.cancel()
        events = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { return }
                self.apply(event)
            }
        }
    }

    func apply(_ event: EngineEvent) {
        island.apply(event, at: now())
        if case .finished = event { gate.cancelAll() }
        if case .paused = event { gate.cancelAll() }
        flush()
        onEvent(event)
    }

    private func flush() {
        for a in island.takeAnnouncements() { announce(a) }
    }

    /// Changes the island with the current time and speaks what changed.
    private func update(_ change: (inout IslandPresenter, Double) -> Void) {
        change(&island, now())
        flush()
    }

    // MARK: - The user's actions

    func openTextBox() {
        update { p, _ in p.openInput() }
        onPrepare()
    }

    func cycleMode() {
        let order = RunMode.islandCycle
        let i = order.firstIndex(of: draftMode) ?? 0
        draftMode = order[(i + 1) % order.count]
    }

    /// Start (button or Return in the text box).
    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        start(text, mode: draftMode, showHowTo: true)
    }

    /// `showHowTo`: the user's own words in a mode that acts. A request that
    /// asks how or where to do something ("how do I ...", 怎么……) is then
    /// shown in guide mode first, and the done island offers "Do it for me"
    /// in the mode the user had chosen.
    func start(_ text: String, mode requested: RunMode, origin: RequestOrigin = .user, showHowTo: Bool = false) {
        var chosen = requested.offeredOrDryRun
        doItMode = nil
        if showHowTo, origin == .user, chosen.performsInput, RunMode.guide.isOffered, HowToRequest.matches(text) {
            doItMode = chosen
            chosen = .guide
        }
        let mode = adjustMode(chosen)
        if mode != .guide { doItMode = nil }
        externalTool = nil
        self.origin = origin
        update { p, now in p.beginTask(text, mode: mode, at: now) }
        guard let launcher else {
            setupMissing = true
            apply(.finished(TaskOutcome(state: .failed, summary: nil, failure: nil)))
            return
        }
        setupMissing = false
        consume(launcher.start(text, mode: mode, gate: gate))
    }

    /// Yes / no on the confirmation (buttons or ⌘Return). Only the request
    /// the island shows right now can be answered, and only once.
    func answerConfirm(allow: Bool) {
        guard let c = island.confirm, island.answerConfirm(c.id) else { return }
        gate.resolve(c.id, allow ? .allow : .refuse)
        flush()
    }

    /// Only the user's own input answers: never an event this app posted
    /// (tagged), and nothing while the input path is acting.
    static let answers = ConfirmAnswerFilter()

    /// A click on the island's buttons. Mouse events this app posts itself
    /// never answer, even if one lands on the island.
    func answerConfirmByClick(allow: Bool) {
        guard Self.answers.acceptsClick(NSApp.currentEvent?.cgEvent) else { return }
        answerConfirm(allow: allow)
    }

    /// ⌘Return, the system hot key registered while a confirmation waits.
    func answerConfirmByShortcut() {
        guard Self.answers.acceptsShortcut() else { return }
        answerConfirm(allow: true)
    }

    func answerQuestionByClick(_ answer: String?) {
        guard Self.answers.acceptsClick(NSApp.currentEvent?.cgEvent) else { return }
        answerQuestion(answer)
    }

    func answerQuestion(_ answer: String?) {
        guard let q = island.question, island.answerQuestion(q.id) else { return }
        let text = answer?.trimmingCharacters(in: .whitespacesAndNewlines)
        gate.resolve(q.id, answer: (text?.isEmpty ?? true) ? nil : text)
        answerDraft = ""
        flush()
    }

    func stop() {
        gate.cancelAll()
        launcher?.stop()
        if launcher == nil || externalTool != nil {
            externalTool = nil
            apply(.finished(TaskOutcome(state: .stopped, summary: nil, failure: nil)))
        }
    }

    // MARK: - Other AI tools

    /// Shows what another AI tool does. The first event while the island
    /// is free starts a display under the tool's name; the tool's `done`
    /// (or its leaving) ends it.
    func showExternal(_ event: EngineEvent, tool: String) {
        if externalTool == nil {
            guard !taskRunning else {
                // The user's own task has the island; a tool's questions
                // still reach the user there.
                switch event {
                case .confirm, .question: apply(event)
                default: break
                }
                return
            }
            externalTool = tool
            origin = .externalTool(name: tool)
            update { p, now in p.beginTask(l10n("island.external.title", tool), mode: draftMode, at: now) }
        }
        if case .finished = event { externalTool = nil }
        apply(event)
    }

    /// The tool left: its display ends.
    func endExternal(_ tool: String) {
        guard externalTool == tool else { return }
        externalTool = nil
        apply(.finished(TaskOutcome(state: .stopped, summary: nil, failure: nil)))
    }

    /// Continue; after a takeover only once the user kept still long
    /// enough (the button is disabled until then).
    func resume() {
        var resumed = false
        update { p, now in resumed = p.resume(at: now) }
        if resumed { launcher?.resume() }
    }

    func nextGuideStep() { launcher?.nextStep() }

    /// After a how-to request was shown: do it, in the mode the user had chosen.
    func doItForMe() {
        guard let mode = doItMode, !taskRunning, !origin.isExternal else { return }
        let text = island.taskTitle
        guard !text.isEmpty else { return }
        start(text, mode: mode, origin: origin)
    }

    func checkAgain() { launcher?.checkAgain() }

    /// "Try again" after a failure, "Run it" after a dry run.
    func runAgain(as mode: RunMode? = nil) {
        let text = island.taskTitle
        guard !text.isEmpty, !origin.isExternal else { return }
        start(text, mode: mode ?? island.mode, origin: origin)
    }

    func askAgain() {
        update { p, _ in p.openInput() }
    }

    func dismiss() {
        update { p, _ in p.dismiss() }
        if !taskRunning { onRelax() }
    }

    func endLive() {
        update { p, _ in p.endLive() }
    }

    /// Esc on the island; a second Esc soon after stops the task.
    func escape() {
        var result = IslandPresenter.EscapeResult.none
        update { p, now in result = p.escape(at: now) }
        // Every Esc stops reading aloud, also after the task ended.
        launcher?.escapePressed()
        if result == .stop { stop() }
    }

    func pointer(inside: Bool) {
        update { p, now in p.pointer(inside: inside, at: now) }
    }

    /// Runs with the pointer tracker (up to 60 times a second): the island
    /// is replaced only when the tick changed it, so idle views stay undrawn.
    func tick() {
        var copy = island
        let now = now()
        var changed = false
        if copy.phase == .takeover, let launcher {
            changed = copy.userInput(idleFor: launcher.userIdleSeconds, at: now)
        }
        guard copy.tick(at: now) || changed else { return }
        island = copy
        flush()
    }

    func copyAnswer() {
        guard let body = island.answer?.body ?? island.outcome?.summary else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(body, forType: .string)
    }

    /// For offscreen rendering: show `event`s as if they arrived at `at`.
    func replay(_ events: [EngineEvent], task: String?, mode: RunMode = .background, at: Double) {
        island = IslandPresenter()
        if let task { island.beginTask(task, mode: mode, at: at - 9) }
        for e in events { island.apply(e, at: at) }
        _ = island.takeAnnouncements()
    }

    /// For offscreen rendering: change the island directly.
    func mutateForRendering(_ change: (inout IslandPresenter) -> Void) {
        change(&island)
        _ = island.takeAnnouncements()
    }

    func markSetupMissing() { setupMissing = true }

    /// The request started a saved routine by its name.
    func markRoutine() { origin = .routine }
}
