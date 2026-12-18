import AppCore
import Foundation

/// What another AI tool may do with the computer, on the app's own engine.
///
/// - Looking returns the newest masked frame (secure fields already blacked
///   out). While capture is held (a secure field that could not be masked,
///   a never-look app on screen, the screen locked) no image is returned,
///   and none while macOS secure input is on (a password field has focus).
/// - Acting hands every line to the one `CommandRunner`, with the tool as
///   origin, so the safety gate checks it like any other line and "Ask me
///   first" can never be off for it. Beyond the gate, every line that
///   changes the screen asks the user in the island first (`ExternalConfirm`);
///   only letting go of keys and buttons, and waiting, do not.
/// - Nothing acts while the stop switch is tripped, or while the user's own
///   task runs.
public final class ComputerBridge: Sendable {
    public struct Options: Sendable {
        /// Seconds a look waits for a fresh frame.
        public var frameWait: Double
        /// A frame older than this many seconds is not fresh.
        public var maxFrameAge: Double
        /// Seconds a look waits for the element table of its frame.
        public var tableWait: Double
        /// Seconds an act waits for the screen to react before looking again.
        public var settle: Double

        public init(frameWait: Double = 1.5, maxFrameAge: Double = 1.0, tableWait: Double = 0.2, settle: Double = 1.5) {
            self.frameWait = frameWait
            self.maxFrameAge = maxFrameAge
            self.tableWait = tableWait
            self.settle = settle
        }
    }

    public let wiring: AgentWiring
    let options: Options
    let mode: @Sendable () async -> RunMode
    let isBusy: @Sendable () async -> Bool
    let warmUp: @Sendable () async -> Void
    let emit: @Sendable (MCPEvent) -> Void
    let coolDown: @Sendable () async -> Void
    let lane = ActLane()

    /// - Parameters:
    ///   - mode: the run mode the user chose (dry run and guide never act).
    ///   - isBusy: true while the user's own task runs.
    ///   - warmUp: starts screen capture (the app's `AgentSession.warmUp`).
    ///   - coolDown: lets capture stop when no tool is connected any more
    ///     (the app's `AgentSession.coolDown`).
    ///   - emit: confirmations, questions and messages for the island.
    public init(
        wiring: AgentWiring, options: Options = Options(), mode: @escaping @Sendable () async -> RunMode,
        isBusy: @escaping @Sendable () async -> Bool = { false }, warmUp: @escaping @Sendable () async -> Void = {},
        coolDown: @escaping @Sendable () async -> Void = {}, emit: @escaping @Sendable (MCPEvent) -> Void = { _ in }
    ) {
        self.coolDown = coolDown
        self.wiring = wiring
        self.options = options
        self.mode = mode
        self.isBusy = isBusy
        self.warmUp = warmUp
        self.emit = emit
    }

    // MARK: look

    /// Why a look returns no image.
    public enum Withheld: Hashable, Sendable {
        case held(HoldReason)
        case secureInput
        case noFrame
        case zoomFailed
    }

    public struct Look: Sendable {
        /// The frame acted on; nil when there is none or capture is held.
        public let frame: Frame?
        public let table: ElementTable?
        /// The image to return: the frame, or the zoomed part. Nil when withheld.
        public let image: Data?
        public let withheld: Withheld?
        public let zoom: PixelRect?
        /// The run mode the user chose; nil when not known.
        public internal(set) var mode: RunMode? = nil
    }

    public func look(zoom: PixelRect? = nil) async -> Look {
        var out = await lookAtFrame(zoom: zoom)
        out.mode = await mode()
        return out
    }

    private func lookAtFrame(zoom: PixelRect?) async -> Look {
        await warmUp()
        let frames = wiring.frames
        let clock = wiring.clock
        let end = clock.now() + options.frameWait
        var version = await frames.version
        while !Task.isCancelled {
            if await frames.isHeld { break }
            if let f = await frames.latest, clock.now() - f.capturedAt <= options.maxFrameAge { break }
            let left = end - clock.now()
            if left <= 0 { break }
            version = await frames.waitForUpdate(after: version, timeout: left)
        }
        if let hold = await frames.hold {
            return Look(frame: nil, table: nil, image: nil, withheld: .held(hold.reason), zoom: nil)
        }
        guard let frame = await frames.latest else {
            return Look(frame: nil, table: nil, image: nil, withheld: .noFrame, zoom: nil)
        }
        let table = await wiring.elements?.waitFor(
            seq: frame.seq, width: frame.width, height: frame.height, timeout: options.tableWait
        ).map(Self.withoutSecureFields)
        if await wiring.probe?.secureInput() == true {
            return Look(frame: frame, table: table, image: nil, withheld: .secureInput, zoom: nil)
        }
        // Capture may have been held while the table was read.
        if await frames.isHeld, let hold = await frames.hold {
            return Look(frame: nil, table: nil, image: nil, withheld: .held(hold.reason), zoom: nil)
        }
        guard let zoom else { return Look(frame: frame, table: table, image: frame.jpeg, withheld: nil, zoom: nil) }
        guard let region = FrameZoom.clamp(zoom, width: frame.width, height: frame.height),
            let part = FrameZoom.crop(frame.jpeg, frameWidth: frame.width, frameHeight: frame.height, region: region)
        else { return Look(frame: frame, table: table, image: nil, withheld: .zoomFailed, zoom: zoom) }
        return Look(frame: frame, table: table, image: part, withheld: nil, zoom: region)
    }

    /// Secure fields are never listed by the reader; this keeps it so for
    /// any table, whatever reader made it.
    static func withoutSecureFields(_ t: ElementTable) -> ElementTable {
        let items = t.items.filter { !ElementContext.isSecure(role: $0.value.role, subrole: $0.value.subrole ?? "") }
        if items.count == t.items.count { return t }
        return ElementTable(
            id: t.id, frameSeq: t.frameSeq, items: items, truncated: t.truncated, width: t.width, height: t.height,
            order: t.order)
    }

    // MARK: act

    /// What a tool hears when it tries to act while the user chose guide mode.
    static let guideRefusal =
        "\(Brand.appName) is in guide mode: it never acts. Show the user where with \(MCPTools.draw) and "
        + "explain with \(MCPTools.say); the user does each step."

    public enum LineStatus: String, Hashable, Sendable {
        /// It ran.
        case done
        /// Dry run or guide mode: it would run (and maybe ask first).
        case wouldRun = "would_run"
        case failed
        /// An earlier line failed, so it did not run.
        case notRun = "not_run"
    }

    public struct LineOutcome: Sendable {
        /// The line as the tool wrote it, typed text left out.
        public let text: String
        public let status: LineStatus
        public let code: FailureCode?
        /// Fixed English for the tool.
        public let detail: String?
        /// The user was asked about it (and answered `answer`).
        public let asked: Bool
        public let answer: ConfirmAnswer?
    }

    public enum ActRefusal: Error, Hashable, Sendable {
        /// The stop switch is tripped: nothing acts until the user starts again.
        case stopped
        /// The user's own task is running.
        case busy
        /// No look yet, or the look had no frame.
        case noLook
        /// The call was cancelled while another batch ran.
        case cancelled
    }

    /// Commands a tool may send in `zydive_act`.
    static func actable(_ c: Command) -> Bool {
        switch c {
        case .move, .click, .double, .drag, .scroll, .type, .press, .hold, .release, .releaseAll, .holdMouse,
            .releaseMouse, .open, .copy, .pressElement, .typeElement, .focusElement, .wait:
            true
        default:
            false
        }
    }

    /// Lines that never ask the extra question: letting go and waiting.
    static func asksUser(_ c: Command) -> Bool {
        switch c {
        case .release, .releaseAll, .releaseMouse, .wait: false
        default: actable(c)
        }
    }

    /// Runs `lines` in order on the frame and table of `look`. The first line
    /// that does not run (refused, declined, failed) ends the batch.
    public func act(_ lines: [String], on look: Look, client: MCPClient, recent: [String] = []) async throws(ActRefusal)
        -> [LineOutcome]
    {
        if wiring.stopSwitch?.isStopped == true { throw .stopped }
        if await isBusy() { throw .busy }
        guard let frame = look.frame else { throw .noLook }
        // One batch at a time, whichever tool sent it: the lines of two
        // batches never interleave.
        guard await lane.enter() else { throw .cancelled }
        let out = await actInLane(lines, frame: frame, table: look.table, client: client, recent: recent)
        await lane.leave()
        if wiring.stopSwitch?.isStopped == true, !out.contains(where: { $0.status == .done }) { throw .stopped }
        return out
    }

    private func actInLane(_ lines: [String], frame: Frame, table: ElementTable?, client: MCPClient, recent: [String])
        async -> [LineOutcome]
    {
        let mode = await mode()
        // Checked again inside the lane: a stop may have come while waiting.
        let stopped = wiring.stopSwitch?.isStopped == true
        if mode.performsInput, !stopped { wiring.runner.allowInput() }
        var target: TargetProcess?
        if let app = frame.frontApp {
            target =
                await wiring.probe?.process(for: app)
                ?? TargetProcess(pid: app.pid, startedAt: .distantPast, bundleID: app.bundleID)
        }
        var out: [LineOutcome] = []
        var recentLines = recent
        var failed = false
        // Step rows keep counting across batches, so a new batch adds rows
        // to the island's list instead of replacing the last batch's.
        let firstStep = await lane.reserveSteps(lines.count)
        for (i, text) in lines.enumerated() {
            if failed {
                out.append(
                    LineOutcome(text: Self.redacted(text), status: .notRun, code: nil, detail: nil, asked: false, answer: nil))
                continue
            }
            let outcome = await actOne(
                text, index: i, step: firstStep + i + 1, frame: frame, table: table, mode: mode, target: target,
                client: client, recent: recentLines)
            out.append(outcome)
            if outcome.status == .failed { failed = true }
            if outcome.status == .done { recentLines.append(outcome.text) }
        }
        return out
    }

    private func actOne(
        _ text: String, index: Int, step: Int, frame: Frame, table: ElementTable?, mode: RunMode, target: TargetProcess?,
        client: MCPClient, recent: [String]
    ) async -> LineOutcome {
        func fail(_ shown: String, _ code: FailureCode?, _ detail: String) -> LineOutcome {
            LineOutcome(text: shown, status: .failed, code: code, detail: detail, asked: false, answer: nil)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isNewline) else {
            return fail(Self.redacted(text), .unsupported, "one command per line")
        }
        guard
            let result = CommandParser.parse(
                trimmed, width: frame.width, height: frame.height, index: index, elements: table)
        else { return fail(Self.redacted(text), .unsupported, "not a command") }
        let line: ParsedLine
        switch result {
        case .rejected(let r): return fail(Self.redacted(text), .unsupported, r.reason)
        case .command(let p): line = p
        }
        let shown = Self.shown(line)
        guard Self.actable(line.command) else {
            return fail(shown, .unsupported, "not an action; use \(MCPTools.say), \(MCPTools.ask), \(MCPTools.draw) or \(MCPTools.done)")
        }
        if wiring.stopSwitch?.isStopped == true || Task.isCancelled {
            return fail(shown, .cancelled, "stopped")
        }
        let context = RunContext(
            origin: client.origin, mode: mode, target: target, app: frame.frontApp, frame: frame, table: table,
            taskText: "", recentActions: Array(recent.suffix(4)), round: 0,
            keysGoTo: mode == .takeover ? frame.frontApp.map(AppExpectation.init) : nil,
            // This bridge asks the user about every acting line itself
            // (`ExternalConfirm`, with the tool's name), before the runner.
            confirmEveryAction: false)
        let runner = wiring.runner
        var verdict: GateVerdict?
        var asked = false
        var answer: ConfirmAnswer?
        if mode.performsInput, Self.asksUser(line.command) {
            let v = await runner.assess(line, context: context)
            verdict = v
            if case .allow = v.decision {
                asked = true
                let timeout = await wiring.gate.settings.confirmTimeout
                let request = ExternalConfirm.request(
                    line: line, verdict: v, client: client, appName: frame.frontApp?.name, now: wiring.clock.now(),
                    timeout: timeout)
                emit(.engine(client, .step(StepUpdate(id: step, text: shown, status: .confirming))))
                emit(.engine(client, .state(.confirming)))
                emit(.engine(client, .confirm(request)))
                let users = wiring.userGate
                let outcome = await Deadline.run(timeout: timeout, clock: wiring.clock) { await users.confirm(request) }
                switch outcome {
                case .value(let a): answer = a
                case .timedOut: answer = .timeout
                case .cancelled: answer = nil
                }
                emit(.engine(client, .state(answer == nil ? .stopped : .working)))
                switch answer {
                case .allow?:
                    break
                case .refuse?:
                    emit(.engine(client, .step(StepUpdate(id: step, text: shown, status: .failed))))
                    return LineOutcome(
                        text: shown, status: .failed, code: .refused, detail: "the user declined", asked: true,
                        answer: .refuse)
                case .timeout?:
                    emit(.engine(client, .step(StepUpdate(id: step, text: shown, status: .failed))))
                    return LineOutcome(
                        text: shown, status: .failed, code: .confirmTimeout, detail: "no answer in time", asked: true,
                        answer: .timeout)
                case nil:
                    return LineOutcome(
                        text: shown, status: .failed, code: .cancelled, detail: "stopped", asked: true, answer: nil)
                }
                if wiring.stopSwitch?.isStopped == true || Task.isCancelled {
                    return LineOutcome(
                        text: shown, status: .failed, code: .cancelled, detail: "stopped", asked: true, answer: answer)
                }
            }
        }
        emit(.engine(client, .step(StepUpdate(id: step, text: shown, status: .active))))
        let emit = self.emit
        let report = await runner.run(line, context: context, verdict: verdict) { note in
            switch note {
            case .confirming(let request):
                emit(.engine(client, .state(.confirming)))
                emit(.engine(client, .confirm(request)))
            case .answered:
                emit(.engine(client, .state(.working)))
            }
        }
        if report.answer != nil {
            asked = true
            answer = report.answer
        }
        if !report.result.ok, report.step == .mode {
            // Guide mode never acts, by construction: the tool hears what to do instead.
            emit(.engine(client, .step(StepUpdate(id: step, text: shown, status: .failed))))
            return LineOutcome(
                text: shown, status: .failed, code: .modeForbidsInput, detail: Self.guideRefusal, asked: false,
                answer: nil)
        }
        let status: LineStatus
        if !report.result.ok {
            status = .failed
        } else if report.sent || mode.performsInput {
            status = .done
        } else {
            status = .wouldRun
        }
        let stepStatus: StepUpdate.Status =
            switch status {
            case .failed: .failed
            case .wouldRun: .pending
            default: .done
            }
        emit(.engine(client, .step(StepUpdate(id: step, text: shown, status: stepStatus))))
        var detail = report.result.ok ? nil : report.result.detail
        if status == .wouldRun, report.wouldAsk { detail = "would ask the user first" }
        return LineOutcome(
            text: shown, status: status, code: report.result.ok ? nil : report.result.code, detail: detail, asked: asked,
            answer: answer)
    }

    /// The line for the reply and the island, without text it types:
    /// typing, and keys that type characters (`press h+u+n+t+e+r` may be a
    /// password), show without them. Shortcuts (`press cmd+c`) and keys
    /// that type nothing (`press return`) show as written.
    static func shown(_ line: ParsedLine) -> String {
        switch line.command {
        case .type: return "type"
        case .typeElement(let e, _): return "type #\(e.number)"
        case .press(let keys) where typesCharacters(keys): return "press"
        case .hold(let key) where typesCharacters([key]): return "hold"
        case .release(let key) where typesCharacters([key]): return "release"
        default: return line.asWritten
        }
    }

    static func typesCharacters(_ keys: [String]) -> Bool {
        let lower = keys.map { $0.lowercased() }
        let rest = lower.filter { !Keys.isModifier($0) }
        guard rest.contains(where: { $0.count == 1 || $0 == "space" }) else { return false }
        let chord = lower.contains { ["cmd", "command", "ctrl", "control"].contains($0) } && rest.count == 1
        return !chord
    }

    /// A line that did not parse, cut short: it may hold text meant to be typed.
    static func redacted(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = t.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        return String(head.prefix(16))
    }

    /// Waits up to `settle` seconds for the screen to react after acting.
    public func settle(after seq: UInt32, since time: Double) async {
        guard options.settle > 0 else { return }
        _ = await wiring.frames.waitForChange(afterSeq: seq, since: time, timeout: options.settle)
    }

    // MARK: say, draw, ask

    public enum ShowRefusal: Error, Hashable, Sendable {
        /// The text asks for a password or code, holds a link or system
        /// marks, or is not a valid line.
        case refused(String)
        case stopped
    }

    /// Shows a short message in the island. Refused like any `say` line the
    /// gate refuses (asking for a password or a code, links).
    public func say(_ text: String, client: MCPClient) async throws(ShowRefusal) {
        try Self.checkShownText(text)
        let line = try parsedShown("say \(CommandParser.quote(text))")
        try await check(line, client: client)
        emit(.engine(client, .say(text)))
    }

    /// The tool says it finished. Nothing checks the result: completion
    /// checks belong to this app's own tasks. The island shows the summary
    /// as unverified.
    public func done(_ summary: String, client: MCPClient) async throws(ShowRefusal) {
        try Self.checkShownText(summary)
        let line = try parsedShown("done \(CommandParser.quote(summary))")
        try await check(line, client: client)
        emit(.engine(client, .finished(TaskOutcome(state: .unverified, summary: summary, failure: nil))))
    }

    /// Draws on the overlay. Each line is checked by the gate first.
    public func draw(_ lines: [String], on look: Look?, client: MCPClient) async throws(ShowRefusal) -> Int {
        var shown = 0
        for text in lines {
            let frame = look?.frame
            guard
                let r = CommandParser.parse(
                    text, width: frame?.width, height: frame?.height, elements: look?.table),
                case .command(let line) = r
            else { throw .refused("not a drawing line: \(Self.redacted(text))") }
            guard line.command.isShow else { throw .refused("not a drawing line: \(Self.redacted(text))") }
            try await check(line, client: client, frame: frame, table: look?.table)
            emit(.engine(client, .draw(DrawOp.shown(line, frame: frame, table: look?.table, pid: frame?.frontApp?.pid))))
            shown += 1
        }
        return shown
    }

    /// Asks the user in the island; the tool gets the answer, nil when the
    /// user dismissed it. The tool can never answer it itself.
    public func ask(_ question: String, options: [String], client: MCPClient) async throws(ShowRefusal) -> String? {
        let quoted = ([question] + options.prefix(4)).map(CommandParser.quote).joined(separator: " ")
        let line = try parsedShown("ask \(quoted)")
        try await check(line, client: client)
        guard case .ask(let q, let opts) = line.command else { throw .refused("not a question") }
        let request = QuestionRequest(question: q, options: opts)
        emit(.engine(client, .state(.asking)))
        emit(.engine(client, .question(request)))
        let users = wiring.userGate
        let answer = await Deadline.run(timeout: nil, clock: wiring.clock) { await users.choose(request) }
        emit(.engine(client, .state(.working)))
        switch answer {
        case .value(let a): return a
        case .timedOut, .cancelled: throw .stopped
        }
    }

    /// Text another AI tool shows the user. Stricter than for this app's
    /// own model, which may tell the user to type a password themselves: a
    /// tool's text never mentions entering a password or code, and holds no
    /// link.
    static func checkShownText(_ text: String) throws(ShowRefusal) {
        if ShownTextCheck.asksForSecret(text) {
            throw .refused("the text asks for a password or code; \(Brand.appName) never asks for one")
        }
        if CommandParser.stripLinks(text) != text {
            throw .refused("the text holds a link: write the address as plain text")
        }
    }

    private func parsedShown(_ text: String) throws(ShowRefusal) -> ParsedLine {
        guard let r = CommandParser.parse(text, width: nil, height: nil) else { throw .refused("not a valid line") }
        switch r {
        case .rejected(let rej): throw .refused(rej.reason)
        case .command(let line): return line
        }
    }

    /// The gate's verdict through the runner (meta and drawing lines never
    /// reach the input backend); refused unless it allows.
    private func check(_ line: ParsedLine, client: MCPClient, frame: Frame? = nil, table: ElementTable? = nil)
        async throws(ShowRefusal)
    {
        if wiring.stopSwitch?.isStopped == true { throw .stopped }
        let context = RunContext(origin: client.origin, mode: .guide, frame: frame, table: table)
        let report = await wiring.runner.run(line, context: context)
        guard report.result.ok else {
            if report.result.code == .cancelled { throw .stopped }
            throw .refused(report.result.detail ?? "refused")
        }
    }
}

/// Lets one act batch run at a time; a waiting call that is cancelled
/// leaves the queue.
actor ActLane {
    private var busy = false
    private var steps = 0
    private var waiting: [(id: UInt64, continuation: CheckedContinuation<Bool, Never>)] = []
    private var next: UInt64 = 0

    /// True when it is this call's turn; false when it was cancelled first.
    func enter() async -> Bool {
        if !busy {
            busy = true
            return true
        }
        next &+= 1
        let id = next
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    c.resume(returning: false)
                    return
                }
                waiting.append((id, c))
            }
        } onCancel: {
            Task { await self.drop(id) }
        }
    }

    /// Numbers for `count` step rows, after the ones handed out before.
    func reserveSteps(_ count: Int) -> Int {
        defer { steps += count }
        return steps
    }

    func leave() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().continuation.resume(returning: true)
        }
    }

    private func drop(_ id: UInt64) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: i).continuation.resume(returning: false)
    }
}
