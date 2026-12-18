import Foundation

/// Why screen capture is paused, as the island words it.
public enum CapturePause: String, Hashable, Sendable, CaseIterable, Codable {
    /// A password field may be on screen and could not be located.
    case passwordField
    case accessibilityOff
    case screenRecordingOff
    /// The shared app has no open window.
    case sharedAppGone
    case locked
    /// An app on the "never look" list is on screen.
    case excludedApp
    /// The user switched to another Space.
    case spaceChanged
    /// macOS secure input is on (a password field has focus).
    case secureInput

    public init(_ hold: HoldReason) {
        switch hold {
        case .cannotMask: self = .passwordField
        case .excludedAppVisible: self = .excludedApp
        case .permissionMissing: self = .screenRecordingOff
        case .sourceGone: self = .sharedAppGone
        case .screenLocked: self = .locked
        case .spaceChanged: self = .spaceChanged
        }
    }

    /// Whether Continue makes sense: the user can fix the cause and go on.
    /// A missing permission needs Settings first.
    public var canContinue: Bool {
        switch self {
        case .accessibilityOff, .screenRecordingOff: false
        default: true
        }
    }
}

/// Something the island says to VoiceOver when its state changes.
public struct IslandAnnouncement: Hashable, Sendable {
    public let text: LocalizedText
    /// Confirmations, questions and failures interrupt; the rest waits.
    public let high: Bool

    public init(_ text: LocalizedText, high: Bool) {
        self.text = text
        self.high = high
    }
}

/// A live conversation as the island shows it.
public struct LiveSession: Hashable, Sendable {
    /// Who receives the screen and voice ("Google", "OpenAI").
    public let recipient: String
    public let startedAt: Double
}

/// Everything the island shows, derived from the engine's events and the
/// user's own actions on the island. A value type with no clock of its own:
/// every call takes the current `SessionClock` time, so tests drive it with
/// a manual clock.
///
/// Rules kept here:
/// - Acting collapses to the step counter after the pointer has been away
///   for `collapseAfter` seconds, and expands again when it comes back.
/// - Done closes itself after `doneCloseAfter` seconds without the pointer
///   on it; never while the pointer is on it.
/// - Esc closes the text box or collapses; a second Esc within
///   `doubleEscape` seconds stops the task.
/// - A confirmation or question is answered once: after the answer the
///   island no longer offers it, whatever arrives later.
/// - After the user took over, Continue works only once they have kept the
///   mouse and keyboard still for `stillBeforeContinue` seconds. The task
///   never continues by itself.
public struct IslandPresenter: Sendable {
    public static let collapseAfter = 3.0
    public static let doneCloseAfter = 8.0
    public static let doubleEscape = 0.6
    public static let stillBeforeContinue = 1.5

    public private(set) var phase: IslandPhase = .idle
    public private(set) var mode: RunMode = .background
    /// The user's own words for the task (shown as its title).
    public private(set) var taskTitle: String = ""
    public private(set) var transcript: String = ""
    public private(set) var transcriptFinal = false
    public private(set) var steps = StepList()
    /// Guide mode: the steps in the model's words and the one the user is on.
    public private(set) var guideSteps = GuideSteps()
    public private(set) var confirm: ConfirmRequest?
    public private(set) var question: QuestionRequest?
    public private(set) var pause: PauseReason?
    public private(set) var capturePause: CapturePause?
    /// The latest sentence the task said (guide explanation, live reply).
    public private(set) var lastSaid: String?
    public private(set) var answer: AnswerCard?
    public private(set) var outcome: TaskOutcome?
    public private(set) var quotaVendor: String?
    public private(set) var live: LiveSession?
    public private(set) var taskStartedAt: Double?
    public private(set) var pointerInside = false
    /// A dry run finished: "Run it" may start the real task.
    public private(set) var dryRunReady = false
    /// Continue works now (see `stillBeforeContinue`); kept current by
    /// `tick` and `userInput`.
    public private(set) var continueReady = true

    /// When the task paused because the user took over.
    private var tookOverAt: Double?
    /// The user's last mouse or keyboard input outside the island.
    private var userInputAt: Double?
    private var pointerLeftAt: Double?
    private var doneSince: Double?
    private var lastEscape: Double?
    private var taskRunning = false
    private var tickedPhase: IslandPhase = .idle
    private var tickedPhaseSince = 0.0
    private var announcements: [IslandAnnouncement] = []

    public init() {}

    // MARK: - Derived

    /// Seconds since the task (or live conversation) started; 0 without one.
    public func elapsed(at now: Double) -> Double {
        (taskStartedAt ?? live?.startedAt).map { max(0, now - $0) } ?? 0
    }

    /// The phase the island returns to while a task runs normally.
    private var taskPhase: IslandPhase {
        switch mode {
        case .dryRun: .dryRun
        case .guide: .guide
        case .background, .takeover: .acting
        }
    }

    // MARK: - The user's actions

    /// The idle island was clicked, or the "open the text box" shortcut pressed.
    public mutating func openInput() {
        guard phase == .idle || phase == .done || phase == .unverified || phase == .failed else { return }
        resetTask()
        set(.input)
    }

    /// A task is about to start from the island (or a shortcut). `text` is
    /// what the user typed or said.
    public mutating func beginTask(_ text: String, mode: RunMode, at now: Double) {
        resetTask()
        self.mode = mode
        taskTitle = text
        taskStartedAt = now
        taskRunning = true
        set(taskPhase)
    }

    public mutating func beginLive(recipient: String, at now: Double) {
        resetTask()
        live = LiveSession(recipient: recipient, startedAt: now)
        set(.live)
    }

    public mutating func endLive() {
        guard live != nil else { return }
        live = nil
        set(.idle)
    }

    /// Close, Esc in the text box, or the done state closing itself.
    public mutating func dismiss() {
        guard !taskRunning else { return }
        resetTask()
        set(.idle)
    }

    /// The confirmation was answered (button or ⌘Return). Returns false
    /// when it was already answered or replaced: the caller then does nothing.
    public mutating func answerConfirm(_ id: UUID) -> Bool {
        guard let c = confirm, c.id == id else { return false }
        confirm = nil
        if phase == .confirm { set(taskRunning ? taskPhase : .idle) }
        return true
    }

    /// The question was answered or dismissed. Same rule as `answerConfirm`.
    public mutating func answerQuestion(_ id: UUID) -> Bool {
        guard let q = question, q.id == id else { return false }
        question = nil
        if phase == .question { set(taskRunning ? taskPhase : .idle) }
        return true
    }

    /// The task failed at a limit (rounds, time, no progress): the failed
    /// card offers Continue.
    public var canContinueAfterLimit: Bool {
        phase == .failed && outcome?.canContinue == true
    }

    /// Continue after a pause, or after a limit stopped the task (the
    /// counts start again and the island shows the task working). The
    /// engine confirms with `.state(.working)` or `.state(.starting)`.
    /// False (and nothing changes) when there is nothing to continue, or
    /// the user took over and has not kept still long enough yet.
    @discardableResult
    public mutating func resume(at now: Double) -> Bool {
        if canContinueAfterLimit {
            outcome = nil
            quotaVendor = nil
            taskRunning = true
            set(taskPhase)
            return true
        }
        guard phase == .takeover || phase == .capturePaused else { return false }
        guard canContinue(at: now) else { return false }
        pause = nil
        tookOverAt = nil
        continueReady = true
        capturePause = nil
        set(taskPhase)
        return true
    }

    /// The user used the mouse or keyboard (outside the island) `idle`
    /// seconds before `now`, as the input watch saw it. Returns whether
    /// Continue changed.
    @discardableResult
    public mutating func userInput(idleFor idle: Double, at now: Double) -> Bool {
        guard idle.isFinite else { return refreshContinue(at: now) }
        let at = now - max(0, idle)
        userInputAt = max(userInputAt ?? at, at)
        return refreshContinue(at: now)
    }

    /// Whether Continue works at `now`: always, except after the user took
    /// over, until they kept still for `stillBeforeContinue` seconds.
    public func canContinue(at now: Double) -> Bool {
        guard phase == .takeover, pause == .userTookOver, let paused = tookOverAt else { return true }
        let still = max(paused, userInputAt ?? paused)
        return now - still >= Self.stillBeforeContinue
    }

    private mutating func refreshContinue(at now: Double) -> Bool {
        let ready = canContinue(at: now)
        guard ready != continueReady else { return false }
        continueReady = ready
        return true
    }

    /// What Esc does: `.collapse` closes the text box or shrinks the island;
    /// `.stop` (a second Esc within `doubleEscape` seconds while a task runs)
    /// stops the task.
    public enum EscapeResult: Equatable, Sendable { case collapse, stop, none }

    public mutating func escape(at now: Double) -> EscapeResult {
        defer { lastEscape = now }
        if taskRunning, let last = lastEscape, now - last <= Self.doubleEscape {
            lastEscape = nil
            return .stop
        }
        switch phase {
        case .input:
            set(.idle)
            return .collapse
        case .acting:
            set(.collapsed)
            return .collapse
        case .done, .unverified, .failed:
            dismiss()
            return .collapse
        default:
            return taskRunning ? .collapse : .none
        }
    }

    /// The pointer entered or left the island's shape.
    public mutating func pointer(inside: Bool, at now: Double) {
        guard inside != pointerInside else { return }
        pointerInside = inside
        pointerLeftAt = inside ? nil : now
        if inside, phase == .collapsed { set(.acting) }
        if inside { doneSince = nil } else if phase == .done { doneSince = now }
    }

    /// Time passed: collapse an untouched working island, close a done one.
    /// Returns whether anything changed, so a caller that ticks often can
    /// leave an unchanged island alone (and its views undrawn).
    @discardableResult
    public mutating func tick(at now: Double) -> Bool {
        var changed = false
        if phase != tickedPhase {
            tickedPhase = phase
            tickedPhaseSince = now
            changed = true
        }
        // Away since it left, or since the island started acting if the
        // pointer was never on it.
        let away = max(pointerLeftAt ?? -.infinity, tickedPhaseSince)
        if phase == .acting, !pointerInside, now - away >= Self.collapseAfter {
            set(.collapsed)
            changed = true
        }
        if phase == .done, !pointerInside, let since = doneSince, now - since >= Self.doneCloseAfter {
            dismiss()
            changed = true
        }
        if refreshContinue(at: now) { changed = true }
        return changed
    }

    // MARK: - Engine events

    public mutating func apply(_ event: EngineEvent, at now: Double) {
        switch event {
        case .state(let s): applyState(s, at: now)
        case .heard(let text, let final):
            transcript = text
            transcriptFinal = final
            if phase == .idle || phase == .input { set(.listening) }
        case .step(let u):
            // A guide lists the model's own step titles; acting modes list
            // the commands that ran, never free text.
            if mode == .guide { guideSteps.apply(u) } else { steps.apply(u) }
        case .confirm(let r):
            confirm = r
            set(.confirm)
            announce(r.title, high: true)
        case .question(let q):
            question = q
            set(.question)
            announce(LocalizedText("island.announce.question", [q.question]), high: true)
        case .say(let text):
            lastSaid = text
        case .answer(let card):
            answer = card
        case .draw, .target:
            break
        case .notice(let n):
            applyNotice(n)
        case .paused(let reason):
            pause = reason
            confirm = nil
            question = nil
            if reason == .userTookOver {
                tookOverAt = now
                continueReady = false
            }
            switch reason {
            case .userTookOver, .confirmUnanswered:
                set(.takeover)
                announce(LocalizedText(Self.pauseKey(reason)), high: true)
            case .captureHeld:
                capturePause = capturePause ?? .passwordField
                set(.capturePaused)
                announce(LocalizedText(Self.captureKey(capturePause!)), high: true)
            case .secureInput:
                capturePause = .secureInput
                set(.capturePaused)
                announce(LocalizedText(Self.captureKey(.secureInput)), high: true)
            }
        case .finished(let o):
            finish(o, at: now)
        }
    }

    private mutating func applyState(_ s: TaskState, at now: Double) {
        switch s {
        case .idle:
            if !taskRunning, phase == .listening { set(.idle) }
        case .listening:
            transcript = ""
            transcriptFinal = false
            set(.listening)
        case .starting, .working:
            if !taskRunning {
                taskRunning = true
                taskStartedAt = taskStartedAt ?? now
            }
            pause = nil
            tookOverAt = nil
            continueReady = true
            capturePause = nil
            if phase != .collapsed, phase != .confirm, phase != .question { set(taskPhase) }
        case .confirming, .asking, .paused:
            // Shown when the matching confirm / question / paused event arrives.
            break
        case .done, .unverified, .failed, .stopped:
            break
        }
    }

    private mutating func applyNotice(_ n: Notice) {
        switch n {
        case .captureHeld(let hold):
            capturePause = CapturePause(hold)
            if taskRunning {
                set(.capturePaused)
                announce(LocalizedText(Self.captureKey(capturePause!)), high: true)
            }
        case .captureResumed:
            capturePause = nil
            if phase == .capturePaused, pause == nil { set(taskPhase) }
        case .permissionMissing:
            capturePause = .accessibilityOff
            if taskRunning {
                set(.capturePaused)
                announce(LocalizedText(Self.captureKey(.accessibilityOff)), high: true)
            }
        case .quotaExhausted(let vendor):
            quotaVendor = vendor
        case .noVisibleChange, .tracingEnabled:
            break
        }
    }

    private mutating func finish(_ o: TaskOutcome, at now: Double) {
        outcome = o
        taskRunning = false
        confirm = nil
        question = nil
        pause = nil
        tookOverAt = nil
        continueReady = true
        capturePause = nil
        switch o.state {
        case .done:
            if mode == .dryRun {
                dryRunReady = true
                set(.dryRun)
            } else {
                set(.done)
                doneSince = pointerInside ? nil : now
            }
            announce(LocalizedText("island.announce.done"), high: false)
        case .unverified:
            set(.unverified)
            announce(LocalizedText("island.unverified.title"), high: false)
        case .failed:
            set(.failed)
            announce(LocalizedText("island.failed.title"), high: true)
        case .stopped:
            set(.idle)
            announce(LocalizedText("island.announce.stopped"), high: false)
        default:
            set(.idle)
        }
    }

    // MARK: - Announcements

    /// Announcements since the last call, oldest first.
    public mutating func takeAnnouncements() -> [IslandAnnouncement] {
        defer { announcements.removeAll() }
        return announcements
    }

    private mutating func announce(_ text: LocalizedText, high: Bool) {
        announcements.append(IslandAnnouncement(text, high: high))
    }

    private mutating func set(_ p: IslandPhase) {
        guard p != phase else { return }
        let old = phase
        phase = p
        switch p {
        case .listening: announce(LocalizedText("island.listening.title"), high: false)
        case .acting where old != .collapsed: announce(LocalizedText("island.acting.title"), high: false)
        case .dryRun where !dryRunReady: announce(LocalizedText("island.dryRun.title"), high: false)
        case .live: announce(LocalizedText("island.live.title"), high: false)
        default: break
        }
    }

    private mutating func resetTask() {
        mode = .background
        taskTitle = ""
        transcript = ""
        transcriptFinal = false
        steps.removeAll()
        guideSteps.removeAll()
        confirm = nil
        question = nil
        pause = nil
        tookOverAt = nil
        continueReady = true
        capturePause = nil
        lastSaid = nil
        answer = nil
        outcome = nil
        quotaVendor = nil
        live = nil
        taskStartedAt = nil
        taskRunning = false
        dryRunReady = false
        doneSince = nil
        lastEscape = nil
    }

    // MARK: - Text keys

    /// The title of a pause that waits for End task / Continue.
    public static func pauseKey(_ reason: PauseReason) -> String {
        switch reason {
        case .userTookOver: "island.takeover.title"
        case .confirmUnanswered: "island.takeover.unanswered"
        case .captureHeld: captureKey(.passwordField)
        case .secureInput: captureKey(.secureInput)
        }
    }

    /// The sentence shown while capture is paused.
    public static func captureKey(_ pause: CapturePause) -> String {
        "island.capturePaused.\(pause.rawValue)"
    }
}
