// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Runs the realtime model's tool calls on the app's own engine.
///
/// - Every action goes through the one `CommandRunner` with the realtime
///   model as origin: the same safety gate, confirmations in the island
///   (the runner asks the `UserGate`; the request is also sent out as
///   `EngineEvent.confirm` for the island to show), run mode, stop switch,
///   secure input and stale-frame checks as any other line. There is no
///   second path.
/// - Targets are named in words and found locally (`TargetResolver`):
///   element table first, then the grounder. Coordinates and `#N` written
///   by the realtime model are refused.
/// - `act` runs at most `LiveTools.maxLines` lines, in order; the first line
///   that does not run ends the call and the lines after it do not run.
///   Batches never interleave, and a batch queued behind one the user
///   declined or the gate refused does not run.
/// - Nothing runs while the connection is being restored, while the stop
///   switch is tripped, or while a delegated task runs.
public actor LiveToolbox {
    public struct Options: Sendable {
        public var resolver: TargetResolver.Options
        /// Seconds `find` keeps looking.
        public var findWait: Double
        /// Seconds to wait for the screen to react to a line before the next
        /// line's target is looked up.
        public var settle: Double
        /// Seconds `check` waits for a frame taken after the last action.
        public var checkWait: Double
        /// Seconds the verifier may take.
        public var checkTimeout: Double

        public init(
            resolver: TargetResolver.Options = TargetResolver.Options(), findWait: Double = 0.6, settle: Double = 1.0,
            checkWait: Double = 1.2, checkTimeout: Double = 8
        ) {
            self.resolver = resolver
            self.findWait = findWait
            self.settle = settle
            self.checkWait = checkWait
            self.checkTimeout = checkTimeout
        }
    }

    public let wiring: AgentWiring
    let resolver: TargetResolver
    let options: Options
    let mode: @Sendable () async -> RunMode
    let checker: (any LiveChecker)?
    let tasks: (any LiveTasks)?

    /// What the island shows: steps, confirmations, messages, drawings.
    public nonisolated let events: AsyncStream<EngineEvent>
    private let eventSink: AsyncStream<EngineEvent>.Continuation
    /// Notes for the realtime model (a delegated task ended).
    public nonisolated let notes: AsyncStream<String>
    private let noteSink: AsyncStream<String>.Continuation

    /// Refs `find` handed out, by name (`t1` ...); the newest 64.
    private var found: [String: Found] = [:]
    private var foundOrder: [String] = []
    private var nextRef = 0
    private var connected = true
    /// Bumped when the gate refused a line or the user declined one.
    private var denials = 0
    private var busy = false
    private var lane: [CheckedContinuation<Void, Never>] = []
    private var steps = 0
    /// The user's own final sentences, newest last (the gate's task text).
    private var heardWords: [String] = []
    /// Lines that ran, newest last (the gate's recent actions).
    private var recent: [String] = []
    private var lastActAt: Double?
    /// When the latest `act` sent input, until its frame is taken.
    private var actAwaitingFrame: Double?
    /// Where the latest line with an element target acted, across calls
    /// (the model often clicks a field's button in the next call).
    private var lastTarget: PixelRect?

    struct Found {
        let description: String
        let target: ResolvedTarget
    }

    /// - Parameters:
    ///   - mode: the run mode the user chose (dry run and guide never act).
    ///   - grounder: finds targets on the frame when the element table has none.
    ///   - checker: answers `check`.
    ///   - tasks: where `task` goes.
    public init(
        wiring: AgentWiring, mode: @escaping @Sendable () async -> RunMode, grounder: (any LiveGrounder)? = nil,
        checker: (any LiveChecker)? = nil, tasks: (any LiveTasks)? = nil, options: Options = Options()
    ) {
        self.wiring = wiring
        self.mode = mode
        self.checker = checker
        self.tasks = tasks
        self.options = options
        resolver = TargetResolver(
            frames: wiring.frames, elements: wiring.elements, grounder: grounder, clock: wiring.clock,
            options: options.resolver)
        (events, eventSink) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
        (notes, noteSink) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    /// The session ended: no more events or notes.
    public func finish() {
        eventSink.finish()
        noteSink.finish()
    }

    // MARK: state from the session

    /// False while the connection is being restored: nothing runs.
    public func setConnected(_ on: Bool) { connected = on }

    /// A final sentence the user said (the vendor's transcript).
    public func heard(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        heardWords.append(t)
        if heardWords.count > 6 { heardWords.removeFirst(heardWords.count - 6) }
    }

    // MARK: calls

    /// Runs one tool call and returns the result for the model. The log
    /// gets the tool's name and whether it worked, never its arguments.
    public func handle(_ call: ToolCall) async -> JSONValue {
        let before = lastActAt
        let result = await run(call)
        if call.name == LiveTools.act, let after = lastActAt, after != before { actAwaitingFrame = after }
        var fields = ["tool": Self.known.contains(call.name) ? call.name : "unknown"]
        fields["ok"] = result.objectValue?["ok"] == .bool(true) ? "true" : "false"
        await wiring.log?.event("live_tool", fields)
        return result
    }

    static let known: Set<String> = [
        LiveTools.act, LiveTools.find, LiveTools.check, LiveTools.say, LiveTools.draw, LiveTools.task,
    ]

    private func run(_ call: ToolCall) async -> JSONValue {
        guard let args = call.arguments.objectValue, args["_raw"] == nil else {
            return Self.failure("bad arguments: expected a JSON object")
        }
        switch call.name {
        case LiveTools.act:
            guard let lines = Self.lines(args["lines"]) else { return Self.failure("bad arguments: lines must be a list of strings") }
            return await act(lines)
        case LiveTools.find:
            return await find(Self.string(args["target"]) ?? "")
        case LiveTools.check:
            return await check(Self.string(args["question"]) ?? "")
        case LiveTools.say:
            return await say(Self.string(args["text"]) ?? "")
        case LiveTools.draw:
            guard let lines = Self.lines(args["lines"]) else { return Self.failure("bad arguments: lines must be a list of strings") }
            return await draw(lines)
        case LiveTools.task:
            return await task(Self.string(args["op"]) ?? "status", text: Self.string(args["text"]) ?? "")
        default:
            return Self.failure("unknown tool \(LiveLines.quoted(call.name))")
        }
    }

    // MARK: act

    static let queuedAfterDenial = "skipped: an earlier action was refused or declined, so this one did not run"

    /// Why nothing may run now, or nil.
    private func blocked() async -> String? {
        if wiring.stopSwitch?.isStopped == true { return "stopped by the user; nothing runs until they start again" }
        if !connected { return "the connection dropped; nothing runs until it is back" }
        if await tasks?.isRunning() == true { return "busy: a delegated task is running (task stop to cancel it)" }
        return nil
    }

    func act(_ given: [String]) async -> JSONValue {
        let lines = given.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if lines.isEmpty { return Self.failure("no lines") }
        // Refuse an oversized batch before any line runs: running only its
        // first lines would make the model retry the whole batch.
        if lines.count > LiveTools.maxLines {
            return Self.failure("act accepts at most \(LiveTools.maxLines) lines. No lines ran.", done: [])
        }
        if let why = await blocked() { return Self.failure(why, done: []) }
        let denialsBefore = denials
        guard await enterLane() else { return Self.failure("stopped", done: []) }
        defer { leaveLane() }
        if denials != denialsBefore { return Self.failure(Self.queuedAfterDenial, done: []) }

        let mode = await mode()
        if mode.performsInput, wiring.stopSwitch?.isStopped != true { wiring.runner.allowInput() }
        let first = steps
        steps += lines.count
        var done: [JSONValue] = []
        var focus: FocusMark?
        var previous: (seq: UInt32, at: Double)?
        for (i, line) in lines.enumerated() {
            let step = first + i + 1
            func notRun() -> [JSONValue] {
                for j in (i + 1)..<max(i + 1, lines.count) {
                    eventSink.yield(.step(StepUpdate(id: first + j + 1, text: Self.shownBefore(lines[j]), status: .skipped)))
                }
                return lines[(i + 1)...].map { .string($0) }
            }
            if let why = await blocked() {
                eventSink.yield(.step(StepUpdate(id: step, text: Self.shownBefore(line), status: .skipped)))
                return Self.failure(why, done: done, failed: line, notRun: notRun())
            }
            if Task.isCancelled { return Self.failure("cancelled", done: done, failed: line, notRun: notRun()) }
            // The previous line changed the screen: look up this line's
            // target on a frame that shows the change (or the newest after
            // `settle` seconds).
            if let previous, options.settle > 0, !LiveLines.refs(LiveLines.clean(line)).isEmpty {
                _ = await wiring.frames.waitForChange(afterSeq: previous.seq, since: previous.at, timeout: options.settle)
            }
            let prepared: Prepared
            let hint = TargetMatcher.Hint(typedInto: Self.typesNext(lines, after: i), near: lastTarget)
            switch await prepare(line, for: .act, focus: focus, hint: hint) {
            case .failure(let e):
                eventSink.yield(.step(StepUpdate(id: step, text: Self.shownBefore(line), status: .failed)))
                var result = Self.failure(e.message, done: done, failed: line, notRun: notRun())
                // A target named wrongly: the names that are there to pick from.
                if case .notFound = e, case .object(var o) = result {
                    let names = await resolver.visibleNames()
                    if !names.isEmpty {
                        o["on_screen"] = .array(names.map(JSONValue.string))
                        result = .object(o)
                    }
                }
                return result
            case .success(let p):
                prepared = p
            }
            let shown = prepared.shown
            let parsed = prepared.line
            if let r = prepared.target { lastTarget = r }
            let context = RunContext(
                origin: .liveModel, mode: mode, target: await target(for: prepared.frame), app: prepared.frame.frontApp,
                frame: prepared.frame, table: prepared.table, taskText: heardWords.joined(separator: "\n"),
                recentActions: Array(recent.suffix(4)),
                focusSetThisRound: focus?.number(for: parsed.command, table: prepared.table),
                keysGoTo: mode == .takeover ? prepared.frame.frontApp.map(AppExpectation.init) : nil,
                // The user is in the conversation and directs each step by
                // voice: the same checks as their own tasks, not a question
                // for every action. The task text is only what they said.
                confirmEveryAction: false, taskTextIsUsers: true)
            eventSink.yield(.step(StepUpdate(id: step, text: shown, status: .active)))
            let sink = eventSink
            let report = await wiring.runner.run(parsed, context: context) { note in
                if case .confirming(let request) = note {
                    sink.yield(.step(StepUpdate(id: step, text: shown, status: .confirming)))
                    sink.yield(.confirm(request))
                }
            }
            if report.result.ok {
                let wouldRun = !report.sent && !mode.performsInput && parsed.command.usesInput
                eventSink.yield(.step(StepUpdate(id: step, text: shown, status: wouldRun ? .pending : .done)))
                var status = wouldRun ? "would run" : "ok"
                if wouldRun, report.wouldAsk { status += "; would ask the user first" }
                done.append(.string("\(line.trimmingCharacters(in: .whitespaces)) (\(status))"))
                if report.sent {
                    recent.append(parsed.canonical)
                    if recent.count > 8 { recent.removeFirst() }
                    lastActAt = report.result.postedAt ?? report.finishedAt
                    if parsed.command.changesScreen { previous = (prepared.frame.seq, report.startedAt) }
                }
                focus = await FocusMark.after(parsed.command, table: prepared.table, frame: prepared.frame, previous: focus, probe: wiring.probe)
                continue
            }
            eventSink.yield(.step(StepUpdate(id: step, text: shown, status: .failed)))
            let code = report.result.code ?? .eventFailed
            if case .deny? = report.decision { denials += 1 }
            if code == .refused || code == .confirmTimeout { denials += 1 }
            let detail = report.result.detail ?? code.rawValue
            return Self.failure("\(code.rawValue): \(detail)", done: done, failed: line, notRun: notRun())
        }
        return .object(["ok": .bool(true), "done": .array(done)])
    }

    /// What `act` and `draw` lines are prepared for.
    enum Purpose {
        case act
        case draw
    }

    struct Prepared {
        let line: ParsedLine
        let frame: Frame
        let table: ElementTable?
        /// The line for the island: as the model wrote it, typed text left out.
        let shown: String
        /// Where the line's element target is, when it has one.
        var target: PixelRect? = nil
    }

    /// Whether `lines[i]` is followed by typing into what it clicks: a `type`
    /// with no target of its own, after any keys or waits (`press cmd+a`).
    /// A `type @"…"` line types into its own target.
    static func typesNext(_ lines: [String], after i: Int) -> Bool {
        let line = LiveLines.clean(lines[i])
        guard let verb = LiveLines.verb(line) else { return false }
        if verb.verb == "type" { return !LiveLines.refs(line).isEmpty }
        for next in lines.dropFirst(i + 1) {
            let n = LiveLines.clean(next)
            guard let v = LiveLines.verb(n) else { return false }
            switch v.verb {
            case "press", "wait": continue
            case "type": return LiveLines.refs(n).isEmpty
            default: return false
            }
        }
        return false
    }

    /// Commands the realtime model may send in `act`.
    static func actable(_ c: Command) -> Bool {
        switch c {
        case .move, .click, .double, .drag, .scroll, .type, .press, .hold, .release, .releaseAll, .holdMouse,
            .releaseMouse, .open, .pressElement, .typeElement, .focusElement, .wait:
            true
        default:
            false
        }
    }

    /// Finds the line's targets, rewrites it into an ordinary line and parses
    /// it against the frame and table the targets were found in.
    func prepare(_ raw: String, for purpose: Purpose, focus: FocusMark?, hint: TargetMatcher.Hint = .none) async
        -> Result<Prepared, LiveLineError>
    {
        if raw.contains(where: \.isNewline) { return .failure(.multiline) }
        let line = LiveLines.clean(raw)
        guard let verb = LiveLines.verb(line) else { return .failure(.notACommand) }
        let isDrawing = verb.verb == "point" || DrawLines.isDrawVerb(verb.verb.scalars)
        switch purpose {
        case .act where isDrawing: return .failure(.notAnAction)
        case .draw where !isDrawing: return .failure(.notADrawing)
        default: break
        }
        let refs = LiveLines.refs(line)
        let byElement = LiveLines.elementForm(verb.verb) || LiveLines.plainClick(line, raw: verb.raw, refs: refs)
        if byElement, refs.count > 1 { return .failure(.rejected("one target per line")) }

        var texts: [String] = []
        var points: [FramePoint] = []
        var numbers = Set<Int>()
        var frame: Frame?
        var table: ElementTable?
        var whole: String?
        var placed: PixelRect?
        for ref in refs {
            let target: ResolvedTarget
            switch await resolve(ref.ref, hint: hint) {
            case .failure(let e): return .failure(e)
            case .success(let t): target = t
            }
            frame = target.frame
            if byElement {
                if let e = target.element, let t = target.table {
                    placed = e.rect
                    texts.append("#\(e.id)")
                    numbers.insert(e.id)
                    table = t
                } else if LiveLines.plainClick(line, raw: verb.raw, refs: refs) || verb.verb == "point" {
                    // Found only as a place: click (or point at) that place.
                    let p = target.center
                    points.append(p)
                    whole = verb.verb == "point" ? nil : "click \(p.x) \(p.y)"
                    texts.append("\(p.x) \(p.y)")
                } else {
                    return .failure(.needsElement)
                }
            } else {
                let p = target.center
                points.append(p)
                texts.append("\(p.x) \(p.y)")
            }
        }
        if refs.isEmpty {
            // No target: keys, typing into the focus, waiting, opening. A
            // plain `type` right after a field was focused keeps that
            // field's frame and table, so it counts as typing into it.
            if let focus, verb.verb == "type" {
                frame = focus.frame
                table = focus.table
            } else {
                switch await resolver.current() {
                case .failure(let f): return .failure(LiveLineError(f, ""))
                case .success(let (f, t)):
                    frame = f
                    table = t
                }
            }
        }
        guard let frame else { return .failure(.noFrame) }
        let rewritten = whole ?? LiveLines.rewrite(line, refs: refs, with: texts)
        guard let result = CommandParser.parse(rewritten, width: frame.width, height: frame.height, elements: table) else {
            return .failure(.notACommand)
        }
        let parsed: ParsedLine
        switch result {
        case .rejected(let r): return .failure(.rejected(r.reason))
        case .command(let p): parsed = p
        }
        if let problem = LiveLines.check(parsed.command, points: points, elements: numbers) { return .failure(problem) }
        switch purpose {
        case .act:
            guard Self.actable(parsed.command) else { return .failure(.notAnAction) }
        case .draw:
            guard parsed.command.isShow, !Self.isPointText(parsed.command) else { return .failure(.notADrawing) }
        }
        return .success(Prepared(line: parsed, frame: frame, table: table, shown: Self.shown(line, parsed), target: placed))
    }

    static func isPointText(_ c: Command) -> Bool {
        if case .pointText = c { return true }
        return false
    }

    /// The island's text for a line: as the model wrote it, but typing (and
    /// keys that type characters) without the text.
    static func shown(_ written: String, _ parsed: ParsedLine) -> String {
        switch parsed.command {
        case .type, .typeElement: "type"
        case .press, .hold, .release: StepText.of(parsed)
        default: written
        }
    }

    /// The island's text for a line that never parsed: its first word.
    static func shownBefore(_ line: String) -> String {
        let t = LiveLines.clean(line)
        let head = t.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        return String(head.prefix(16))
    }

    private func target(for frame: Frame) async -> TargetProcess? {
        guard let app = frame.frontApp else { return nil }
        return await wiring.probe?.process(for: app)
            ?? TargetProcess(pid: app.pid, startedAt: .distantPast, bundleID: app.bundleID)
    }

    // MARK: targets

    /// A description or a find ref, found on the screen now.
    func resolve(_ ref: LiveRef, hint: TargetMatcher.Hint = .none) async -> Result<ResolvedTarget, LiveLineError> {
        switch ref {
        case .described(let d):
            let text = d.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return .failure(.rejected("empty target")) }
            return await resolver.resolve(text, hint: hint).mapError { LiveLineError($0, text) }
        case .found(let id):
            guard let f = found[id] else { return .failure(.unknownRef(id)) }
            return await again(f, id: id)
        }
    }

    /// A target `find` returned, on the screen now: the same element in the
    /// newest table (same role and names, about the same place), or the
    /// same place while the screen did not change around it.
    private func again(_ f: Found, id: String) async -> Result<ResolvedTarget, LiveLineError> {
        switch f.target.place {
        case .element(let e):
            switch await resolver.current() {
            case .failure(let failure): return .failure(LiveLineError(failure, f.description))
            case .success(let (frame, table)):
                guard let table else { return .failure(.refGone(id)) }
                if table.id == f.target.table?.id, let same = table[e.id] {
                    return .success(ResolvedTarget(place: .element(same), frame: frame, table: table, via: .elements, score: 1))
                }
                let c = e.rect.center
                let match = table.ordered.first { o in
                    o.role == e.role && o.names == e.names && abs(o.rect.center.x - c.x) <= 24
                        && abs(o.rect.center.y - c.y) <= 24
                }
                guard let match else { return .failure(.refGone(id)) }
                return .success(ResolvedTarget(place: .element(match), frame: frame, table: table, via: .elements, score: 1))
            }
        case .point(let p):
            if await wiring.frames.isHeld { return .failure(.captureHeld) }
            guard let latest = await wiring.frames.latest else { return .failure(.noFrame) }
            let radius = await wiring.runner.staleRadius
            if await wiring.frames.isStale(seq: f.target.frame.seq, point: (p.x, p.y), radius: radius) {
                return .failure(.refGone(id))
            }
            return .success(ResolvedTarget(place: .point(p), frame: latest, table: nil, via: .grounder, score: f.target.score))
        }
    }

    func find(_ description: String) async -> JSONValue {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return Self.failure("find needs a target") }
        switch await resolver.resolve(text, wait: options.findWait) {
        case .failure(.notFound):
            return .object(["ok": .bool(true), "found": .bool(false), "target": .string(text)])
        case .failure(let f):
            return Self.failure(LiveLineError(f, text).message)
        case .success(let t):
            nextRef += 1
            let id = "t\(nextRef)"
            found[id] = Found(description: text, target: t)
            foundOrder.append(id)
            if foundOrder.count > 64 { found[foundOrder.removeFirst()] = nil }
            return .object([
                "ok": .bool(true), "found": .bool(true), "ref": .string(id), "label": .string(t.label),
                "via": .string(t.via == .elements ? "elements" : "screen"),
            ])
        }
    }

    // MARK: check, say, draw, task

    /// The frame that shows the latest `act`'s steps, once per `act` that
    /// sent input: the first frame taken after its last step, then any that
    /// follow while the screen keeps changing (until it is still for
    /// `afterStepsQuiet` seconds), all within `checkWait`. Nil while capture
    /// is held, when no frame came after the steps, or when no `act` is
    /// waiting for one.
    public func frameAfterSteps() async -> Frame? {
        guard let after = actAwaitingFrame else { return nil }
        actAwaitingFrame = nil
        let clock = wiring.clock
        let end = clock.now() + options.checkWait
        var version = await wiring.frames.version
        // A frame taken after the steps.
        while !Task.isCancelled {
            if let f = await wiring.frames.latest, f.capturedAt > after { break }
            let left = end - clock.now()
            if left <= 0 { break }
            version = await wiring.frames.waitForUpdate(after: version, timeout: left)
        }
        // Then newer ones while the screen still changes.
        while !Task.isCancelled {
            let left = min(Self.afterStepsQuiet, end - clock.now())
            if left <= 0 { break }
            let next = await wiring.frames.waitForUpdate(after: version, timeout: left)
            if next == version { break }
            version = next
        }
        if await wiring.frames.isHeld { return nil }
        guard let frame = await wiring.frames.latest, frame.capturedAt > after else { return nil }
        return frame
    }

    /// Seconds without a new frame after which the screen counts as settled.
    static let afterStepsQuiet = 0.3

    func check(_ question: String) async -> JSONValue {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let checker else { return Self.failure("no verifier is set up") }
        // Look at a frame taken after the last action.
        let clock = wiring.clock
        let end = clock.now() + options.checkWait
        var version = await wiring.frames.version
        while let after = lastActAt, !Task.isCancelled {
            if let f = await wiring.frames.latest, f.capturedAt > after + 0.15 { break }
            let left = end - clock.now()
            if left <= 0 { break }
            version = await wiring.frames.waitForUpdate(after: version, timeout: left)
        }
        if await wiring.frames.isHeld { return Self.failure(LiveLineError.captureHeld.message) }
        guard let frame = await wiring.frames.latest else { return Self.failure(LiveLineError.noFrame.message) }
        if await wiring.probe?.secureInput() == true {
            return Self.failure("secure input is on (a password field has focus); the screen is not checked")
        }
        let question = q.isEmpty ? "Is the task done?" : q
        let outcome = await TimedCall.run(timeout: options.checkTimeout, clock: clock) { () -> Double? in
            try? await checker.check(question, frame: frame)
        }
        guard case .value(let p?) = outcome else { return Self.failure("no answer") }
        return .object([
            "ok": .bool(true), "answer": .string(p >= 0.5 ? "yes" : "no"),
            "probability": .number((p * 100).rounded() / 100),
        ])
    }

    /// Text shown to the user: never asks for a password or code, holds no
    /// link, and passes the gate like any `say` line.
    func say(_ text: String) async -> JSONValue {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return Self.failure("say needs text") }
        let shown = String(t.prefix(300))
        if let why = Self.shownTextProblem(shown) { return Self.failure(why) }
        guard case .command(let line)? = CommandParser.parse("say \(CommandParser.quote(shown))", width: nil, height: nil)
        else { return Self.failure("not a valid message") }
        if let why = await gateShown(line, frame: nil, table: nil) { return Self.failure(why) }
        eventSink.yield(.say(shown))
        return .object(["ok": .bool(true)])
    }

    static func shownTextProblem(_ text: String) -> String? {
        if ShownTextCheck.asksForSecret(text) {
            return "the text asks for a password or code; \(Brand.appName) never asks for one"
        }
        if CommandParser.stripLinks(text) != text { return "the text holds a link: write the address as plain text" }
        return nil
    }

    /// The gate's verdict through the runner (shown lines never reach the
    /// input backend); a reason when it does not allow.
    private func gateShown(_ line: ParsedLine, frame: Frame?, table: ElementTable?) async -> String? {
        if wiring.stopSwitch?.isStopped == true { return "stopped by the user" }
        let context = RunContext(origin: .liveModel, mode: .guide, frame: frame, table: table)
        let report = await wiring.runner.run(line, context: context)
        if report.result.ok { return nil }
        if case .deny? = report.decision { denials += 1 }
        return report.result.detail ?? "refused"
    }

    func draw(_ given: [String]) async -> JSONValue {
        let lines = given.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if lines.isEmpty { return Self.failure("no lines") }
        if lines.count > LiveTools.maxLines {
            return Self.failure("draw accepts at most \(LiveTools.maxLines) lines. Nothing was drawn.", done: [])
        }
        if wiring.stopSwitch?.isStopped == true { return Self.failure("stopped by the user", done: []) }
        let denialsBefore = denials
        guard await enterLane() else { return Self.failure("stopped", done: []) }
        defer { leaveLane() }
        if denials != denialsBefore { return Self.failure(Self.queuedAfterDenial, done: []) }
        var done: [JSONValue] = []
        for (i, line) in lines.enumerated() {
            let rest = lines[(i + 1)...].map { JSONValue.string($0) }
            let prepared: Prepared
            switch await prepare(line, for: .draw, focus: nil) {
            case .failure(let e): return Self.failure(e.message, done: done, failed: line, notRun: rest)
            case .success(let p): prepared = p
            }
            if case .draw(let d) = prepared.line.command, let text = d.text ?? d.label,
                let why = Self.shownTextProblem(text)
            {
                return Self.failure(why, done: done, failed: line, notRun: rest)
            }
            if let why = await gateShown(prepared.line, frame: prepared.frame, table: prepared.table) {
                return Self.failure(why, done: done, failed: line, notRun: rest)
            }
            // With the command and where it goes (the frame's mapping, the
            // element's rectangle), so the overlay can place it.
            eventSink.yield(
                .draw(
                    DrawOp.shown(
                        prepared.line, frame: prepared.frame, table: prepared.table, pid: prepared.frame.frontApp?.pid)))
            done.append(.string("\(line.trimmingCharacters(in: .whitespaces)) (drawn)"))
        }
        return .object(["ok": .bool(true), "done": .array(done)])
    }

    func task(_ op: String, text: String) async -> JSONValue {
        guard let tasks else { return Self.failure("tasks are not available") }
        switch op {
        case "delegate":
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return Self.failure("delegate needs text") }
            if wiring.stopSwitch?.isStopped == true { return Self.failure("stopped by the user") }
            if !connected { return Self.failure("the connection dropped; nothing runs until it is back") }
            switch await tasks.delegate(t) {
            case .busy:
                return Self.failure("busy: a task is already running")
            case .refused(let why):
                return Self.failure(why)
            case .started(let finished):
                let notes = noteSink
                Task {
                    let o = await finished()
                    var note = "[\(Brand.appName) note] The delegated task ended (\(o.state.rawValue))"
                    if let s = o.summary, !s.isEmpty { note += ": \(String(s.prefix(300)))" }
                    notes.yield(note)
                }
                return .object([
                    "ok": .bool(true),
                    "note": .string("the planner is working; you will get a note when it ends"),
                ])
            }
        case "add":
            return .object(["ok": .bool(await tasks.add(text))])
        case "status":
            return .object(["ok": .bool(true), "tasks": .array(await tasks.status().map(JSONValue.string))])
        case "stop":
            await tasks.stop()
            return .object(["ok": .bool(true)])
        default:
            return Self.failure("unknown op \(LiveLines.quoted(op)): use delegate, add, status or stop")
        }
    }

    // MARK: lane

    /// Batches waiting for the one that runs.
    var waitingBatches: Int { lane.count }

    /// One `act` or `draw` batch at a time, in the order they came.
    private func enterLane() async -> Bool {
        if !busy {
            busy = true
            return true
        }
        await withCheckedContinuation { lane.append($0) }
        if Task.isCancelled {
            // Our turn came, but the call was cancelled meanwhile: pass it on.
            leaveLane()
            return false
        }
        return true
    }

    private func leaveLane() {
        if lane.isEmpty {
            busy = false
        } else {
            lane.removeFirst().resume()
        }
    }

    // MARK: JSON

    static func failure(_ error: String, done: [JSONValue]? = nil, failed: String? = nil, notRun: [JSONValue]? = nil)
        -> JSONValue
    {
        var o: [String: JSONValue] = ["ok": .bool(false), "error": .string(error)]
        if let done { o["done"] = .array(done) }
        if let failed { o["failed"] = .string(failed) }
        if let notRun, !notRun.isEmpty { o["not_run"] = .array(notRun) }
        return .object(o)
    }

    static func string(_ v: JSONValue?) -> String? {
        if case .string(let s)? = v { return s }
        return nil
    }

    /// A list of strings, or one string with a line per item.
    static func lines(_ v: JSONValue?) -> [String]? {
        switch v {
        case .string(let s)?:
            return s.split(whereSeparator: \.isNewline).map(String.init)
        case .array(let items)?:
            var out: [String] = []
            for item in items {
                guard case .string(let s) = item else { return nil }
                out.append(s)
            }
            return out
        default:
            return nil
        }
    }
}

/// The field a `focus #N` or `press #N` of this batch focused, once the
/// focus was seen to arrive there: a plain `type` after it then counts as
/// `type #N` (with the same frame and table). Anything else that may move
/// the focus forgets it.
struct FocusMark {
    let number: Int
    let table: ElementTable
    let frame: Frame

    func number(for command: Command, table: ElementTable?) -> Int? {
        guard case .type = command, table?.id == self.table.id else { return nil }
        return number
    }

    static func after(
        _ command: Command, table: ElementTable?, frame: Frame, previous: FocusMark?, probe: (any TargetProbe)?
    ) async -> FocusMark? {
        let number: Int
        switch command {
        case .focusElement(let e), .pressElement(let e): number = e.number
        default: return command.mayLeaveFocus ? nil : previous
        }
        guard let table, let el = table[number], let focus = await probe?.focus(),
            SafetyGate.sameElement(focus.element, el)
        else { return nil }
        return FocusMark(number: number, table: table, frame: frame)
    }
}
