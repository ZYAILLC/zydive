import Foundation

/// What the gate knows about one line before deciding: the command as the
/// rules read it, what it lands on, and the keys down while it runs.
struct LineFacts: Sendable {
    let lineID: UUID
    let command: Command
    let verb: String
    let rule: RuleCommand
    /// The table element of a `#N` line.
    let element: UIElementInfo?
    /// A `#N` that is not in the table the line was planned on.
    let invalidElement: Bool
    /// What the line lands on: the `#N` element, the element read again
    /// under a click, or the focused element for typing, Return and Space.
    let targets: [RuleElement]
    /// Typing, pasting or pressing character keys into a password field (or
    /// while secure input is on).
    let secure: Bool
    /// Keys and buttons down while it runs (held by lines that ran, and by
    /// earlier lines of the round), as the rules name them.
    let held: Set<String>
    /// The link `open` opens; nil for an app or folder.
    let link: URL?
    let linkError: OpenTarget.LinkError?
    /// The fast lane may decide (off when the runner assesses again after
    /// accessibility could not set the focus).
    let allowFast: Bool
    /// The table element this round's `focus #N` / `press #N` focused, only
    /// while the focus read just now is still that element.
    let roundFocus: UIElementInfo?

    var targetName: String { targets.first?.name ?? "" }

    /// Every name of every target, and the dialog text around them.
    var targetTexts: [String] {
        targets.flatMap { $0.names + [$0.dialogText].filter { !$0.isEmpty } }
    }
}

/// The safety gate: decides for every line whether it runs, asks the user
/// first, or is refused. Every action of every origin (the user, routines,
/// the model, external tools, Antigravity, the realtime model) passes here
/// through the command runner.
///
/// `assess` runs the steps in order and the first one that decides wins:
///
/// 1. mode: explain mode only lets `say done note task plan ask wait
///    inspect` and drawing lines through
/// 2. refusals: dangerous terminal text, system key combinations,
///    download-and-run, other agents with their checks off, unsafe shown
///    text, refused links
/// 3. key combinations and typed text that always ask
/// 4. names that always ask: risky target or dialog names, password fields,
///    Return or Space with unknown focus, Return that may send (always in
///    chat apps), web sites new to the task
/// 5. the fast lane (`press #N` / `type #N` on an ordinary text field)
/// 6. a clear target (a named, pressable element outside dialogs)
/// 7. everything else: the risk judge, or the local word list without one
///
/// Lines that pass steps 1 to 4 go where the command table sends them;
/// anything not in the table goes to step 7. Then "Ask me first" being off
/// may turn a plain send or a recoverable delete into a run, never for
/// external origins (`AskMeFirst`).
///
/// The rules ported from Freefall (`GateRules`) are used unchanged; what
/// this app adds or tightens lives here.
public actor SafetyGate {
    public private(set) var settings: SafetySettings
    private var judge: (any Judge)?
    private let clock: any SessionClock
    /// The ported rules, with the keys held and the line typed so far.
    private var rules = GateRules()
    /// Web sites this task opened (registrable names).
    private var visited: Set<String> = []
    /// The round in which the judge allowed drawing on a canvas.
    private var canvasRound: Int?

    public init(settings: SafetySettings = SafetySettings(), judge: (any Judge)?, clock: any SessionClock) {
        self.settings = settings
        self.judge = judge
        self.clock = clock
        rules.threshold = settings.threshold
    }

    public func update(settings: SafetySettings) {
        self.settings = settings
        rules.threshold = settings.threshold
    }

    public func setJudge(_ judge: (any Judge)?) { self.judge = judge }

    /// A new task: forget the sites it opened, the typed line and the canvas round.
    public func beginTask() {
        visited = []
        canvasRound = nil
        rules.line = TypedLine()
    }

    /// The input backend let go of every key and button.
    public func releasedAll() { rules.held = [] }

    /// Keys and buttons held by lines that ran.
    public var held: Set<String> { rules.held }

    /// Web sites this task opened.
    public var visitedSites: Set<String> { visited }

    // MARK: assess

    /// The verdict for one line. `allowFast: false` skips the fast lane: a
    /// fast-lane line whose focus could not be set through accessibility is
    /// assessed again this way.
    public func assess(_ line: ParsedLine, context: PolicyContext, allowFast: Bool = true) async -> GateVerdict {
        let facts = makeFacts(
            line.id, line.command, context: context, planned: context.plannedHeld, allowFast: allowFast)
        var verdict = await evaluate(facts, canonical: line.canonical, context: context, planned: context.plannedHeld)
        verdict = await letJudgeDecide(verdict, facts: facts, canonical: line.canonical, context: context)
        return applyAskMeFirst(verdict, origin: context.origin)
    }

    /// The check in command order, just before the line runs, against the
    /// keys held now and the line typed so far: a held key may change what
    /// the line does (`hold cmd` then `press delete`), the focus may have
    /// moved, and Return checks the whole terminal line typed in pieces.
    public func finalize(_ verdict: GateVerdict, line: ParsedLine, context: PolicyContext) async -> GateVerdict {
        if case .deny = verdict.decision { return verdict }
        let facts = makeFacts(line.id, line.command, context: context, planned: [], allowFast: verdict.fastLaneOpen)
        var v = verdict.unfiltered
        var changed = false
        if facts.held != v.assumedHeld {
            // Assessed with other keys down: assess again as it runs now.
            let again = await evaluate(facts, canonical: line.canonical, context: context, planned: [])
            v = again.decision == v.decision && again.step == v.step ? again : again.redecided(by: .inOrder)
            changed = true
        } else if let strict = firstSteps(facts, context: context, planned: []),
            rank(strict.decision) > rank(v.decision) || Self.moreSensitive(strict, than: v)
        {
            // The focus moved or the target changed since the assessment.
            v = strict.redecided(by: .inOrder)
            changed = true
        }
        if let joined = typedLineCheck(facts), rank(joined.decision) > rank(v.decision) {
            v = joined
            changed = true
        }
        // Nothing changed since the judge let it through: it still runs.
        if !changed, verdict.step == .judgeCleared { return verdict }
        v = await letJudgeDecide(v, facts: facts, canonical: line.canonical, context: context)
        return applyAskMeFirst(v, origin: context.origin)
    }

    /// After a line ran (whatever its verdict but a refusal): what it holds,
    /// what it typed, which site it opened.
    public func noteRan(_ line: ParsedLine, context: PolicyContext) {
        let facts = makeFacts(line.id, line.command, context: context, planned: [], allowFast: false)
        if let url = facts.link, let site = SiteCheck.site(of: url) { visited.insert(site) }
        if GateRules.pressesReturn(facts.rule), let focus = context.focus, ReturnRule.isAddressBar(focus, app: context.app),
            case .address(let url) = SiteCheck.addressBarValue(focus.value), let site = SiteCheck.site(of: url)
        {
            visited.insert(site)
        }
        rules.noteRan(facts.rule)
    }

    // MARK: facts

    private func makeFacts(
        _ id: UUID, _ command: Command, context: PolicyContext, planned: Set<String>, allowFast: Bool
    ) -> LineFacts {
        let verb = command.wire.verb
        var element: UIElementInfo?
        var invalid = false
        if let ref = command.element {
            if let table = context.table, table.id == ref.table, let e = table.items[ref.number] {
                element = e
            } else {
                invalid = true
            }
        }
        let rule = RuleCommand(command, element: element)
        var targets: [RuleElement] = []
        // The round's focused element stands for the focus only while the
        // focus read just now is still on it: a later click, Tab or `open`
        // may have moved it, and then the live focus is the target.
        let roundFocus: UIElementInfo? = {
            guard let n = context.focusSetThisRound, let e = context.table?.items[n], let live = context.focus,
                Self.sameElement(live.element, e)
            else { return nil }
            return e
        }()
        let focusTarget: RuleElement? = roundFocus.map(RuleElement.init) ?? context.focus?.element
        switch command {
        case .pressElement, .typeElement, .focusElement:
            targets = element.map { [RuleElement($0)] } ?? []
        case .click(let x, let y, _, _), .double(let x, let y), .drag(let x, let y, _, _):
            if let hit = context.pointHit, hit.x == x, hit.y == y { targets = [hit.element] }
        case .holdMouse, .releaseMouse:
            if let hit = context.pointHit { targets = [hit.element] }
        case .type:
            targets = focusTarget.map { [$0] } ?? []
        case .press, .hold:
            if GateRules.pressesFocus(rule) { targets = focusTarget.map { [$0] } ?? [] }
        default:
            break
        }
        let secure =
            (rule.types || Self.pressEntersText(command))
            && (context.secureInput || targets.contains(where: Self.isSecure)
                || (command.element == nil && context.focus.map { Self.isSecure($0.element) } == true))
        var held = Set(rules.heldKeys(planned).map(\.string))
        if rules.mouseHeld(planned) { held.insert("mouse") }
        var link: URL?
        var linkError: OpenTarget.LinkError?
        if case .open(let name) = command {
            do { link = try OpenTarget.linkURL(name) } catch { linkError = error }
        }
        return LineFacts(
            lineID: id, command: command, verb: verb, rule: rule, element: element, invalidElement: invalid,
            targets: targets, secure: secure, held: held, link: link, linkError: linkError, allowFast: allowFast,
            roundFocus: roundFocus)
    }

    /// A key press or hold that puts text into the focused field. Into a
    /// password field it asks like typing does (the ported rules only see
    /// typed text).
    ///
    /// - With Command or Control down it is a shortcut, not text, except
    ///   paste (V).
    /// - Otherwise any character key counts (letters, digits, punctuation,
    ///   Space), whatever else is down: `press h+u+n+t+e+r` types key by key,
    ///   Shift and Option change the character (Option+P types π), and
    ///   `hold a` repeats it.
    /// - Keys that type nothing (Return, Tab, arrows, Escape, Delete,
    ///   function keys, modifiers alone) do not count.
    static func pressEntersText(_ command: Command) -> Bool {
        let keys: [String]
        switch command {
        case .press(let k): keys = k.map { $0.lowercased() }
        case .hold(let k): keys = [k.lowercased()]
        default: return false
        }
        let rest = keys.filter { !Keys.isModifier($0) }
        if keys.contains(where: chordModifiers.contains) { return rest.contains("v") }
        return rest.contains(where: producesCharacter)
    }

    /// Modifiers that turn a character key into a shortcut.
    static let chordModifiers: Set<String> = ["cmd", "rightcmd", "control", "rightcontrol"]

    /// A key that types a character: Space, or a one-character key name
    /// (letters, digits, punctuation).
    static func producesCharacter(_ key: String) -> Bool {
        if key == "space" { return true }
        guard key.unicodeScalars.count == 1, let c = key.unicodeScalars.first else { return false }
        return !CharacterSet.whitespacesAndNewlines.contains(c) && !CharacterSet.controlCharacters.contains(c)
    }

    /// The focus read now is the listed element: same role, the same
    /// non-empty name, and the same id when both have one. The focus reader
    /// reports one name (title, else description, placeholder or help), so
    /// it is compared with the name the rules use for the listed element.
    static func sameElement(_ focus: RuleElement, _ e: UIElementInfo) -> Bool {
        let listed = RuleElement(e)
        guard focus.role == e.role, !focus.name.isEmpty, focus.name == listed.name else { return false }
        if let a = RuleElement.stripped(focus.identifier), let b = RuleElement.stripped(listed.identifier) { return a == b }
        return true
    }

    /// Two reads of what a line acts on are the same element: same role and
    /// subrole, the same name (title, else label; both empty counts as the
    /// same), and the same placeholder, identifier and dialog.
    static func sameTarget(_ a: RuleElement, _ b: RuleElement) -> Bool {
        func name(_ e: RuleElement) -> String {
            (e.title ?? e.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return a.role == b.role && a.subrole == b.subrole && name(a) == name(b) && a.placeholder == b.placeholder
            && a.identifier == b.identifier && a.dialog == b.dialog
    }

    static func isSecure(_ el: RuleElement) -> Bool {
        Py.lower("\(el.role ?? "") \(el.subrole ?? "")".scalars).string.contains("secure")
    }

    // MARK: steps

    private func evaluate(_ facts: LineFacts, canonical: String, context: PolicyContext, planned: Set<String>) async
        -> GateVerdict
    {
        let allowFast = facts.allowFast
        if let v = firstSteps(facts, context: context, planned: planned) { return v }
        // A web address the user did not name, or one with a long query: the
        // judge decides whether opening it is a risk. When it says so, or
        // does not answer, the user is asked with the address shown.
        if judge != nil, let site = siteQuestion(facts, context: context),
            !(settings.judgeDecides && JudgeDecides.applies(to: context.origin) && SiteCheck.isBare(site.url))
        {
            let v = await judgeStep(facts, canonical: canonical, context: context, note: site.note)
            guard case .ask = v.decision else { return v }
            return GateVerdict(
                .ask(.unfamiliarURL), step: .judge, source: "\(v.assessment.source):\(site.source)", facts: facts,
                risk: v.assessment.risk, kind: .other, host: site.host, url: site.url)
        }
        let allow = { (step: GateStep, source: String) in
            GateVerdict(.allow, step: step, source: source, facts: facts, fast: true)
        }
        switch CommandRoute.route(verb: facts.verb, command: facts.command) {
        case .allow, .open:
            return allow(.commandTable, "table:\(facts.verb)")
        case .pressKeys:
            if CommandRoute.safeKeys(rules.keysDown(facts.rule, planned)) { return allow(.commandTable, "table:safe_keys") }
        case .hold:
            if facts.rule.key.map(KeyName.init) != GateRules.mouse, facts.rule.modifier == true {
                return allow(.commandTable, "table:hold_modifier")
            }
        case .elementPressOrFocus:
            if allowFast, let v = fastLane(facts, rule: facts.rule, planned: planned) { return v }
            if let v = clearTarget(facts, context: context, planned: planned) { return v }
        case .elementType:
            if allowFast, let v = fastLane(facts, rule: facts.rule, planned: planned) { return v }
        case .typeFocused:
            if allowFast, let e = facts.roundFocus {
                let asTyped = RuleCommand(verb: "el_type", text: facts.rule.text, element: RuleElement(e))
                if let v = fastLane(facts, rule: asTyped, planned: planned) { return v }
            }
        case .pointClick:
            if let v = clearTarget(facts, context: context, planned: planned) { return v }
        case .judge:
            break
        }
        return await judgeStep(facts, canonical: canonical, context: context)
    }

    /// Steps 1 to 4: the ones that refuse or always ask, whatever comes after.
    private func firstSteps(_ facts: LineFacts, context: PolicyContext, planned: Set<String>) -> GateVerdict? {
        // 1. mode
        if context.mode == .guide, !CommandRoute.allowedInExplainMode(verb: facts.verb, command: facts.command) {
            return GateVerdict(.deny(.modeForbidsActions), step: .mode, source: "mode:guide", facts: facts, fast: true)
        }
        if let v = hardDeny(facts, planned: planned) { return v }
        if let v = alwaysAsk(facts, planned: planned) { return v }
        return nameRule(facts, context: context, planned: planned)
    }

    static let fetch = try! NSRegularExpression(pattern: #"\b(?:curl|wget)\b"#, options: [.caseInsensitive])

    static func denyReason(_ rule: RuleID?, text: String) -> DenyReason {
        switch rule {
        case .agentWithChecksOff?: return .unsafeAgentLaunch
        default:
            let ns = text as NSString
            return fetch.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
                ? .downloadAndRun : .dangerousTerminalText
        }
    }

    /// Step 2.
    private func hardDeny(_ facts: LineFacts, planned: Set<String>) -> GateVerdict? {
        func deny(_ reason: DenyReason, _ source: String) -> GateVerdict {
            GateVerdict(.deny(reason), step: .hardDeny, source: source, facts: facts, fast: true)
        }
        if facts.invalidElement { return deny(.invalidTarget, "element_not_in_table") }
        if let v = rules.ruleCheck(facts.rule, planned: planned), v.action == .deny {
            return deny(Self.denyReason(v.rule, text: facts.rule.text ?? ""), "rules:\(v.reason)")
        }
        if HardDeny.systemCombo(facts.rule, rules: rules, planned: planned) {
            return deny(.systemKeyCombo, "system_key_combo")
        }
        if facts.rule.types, HardDeny.agent(facts.rule.text ?? "") == .checksOff {
            return deny(.unsafeAgentLaunch, "agent_checks_off")
        }
        if ShownTextCheck.refusal(facts.command) != nil { return deny(.unsafeShownText, "shown_text") }
        if facts.linkError != nil { return deny(.refusedLink, "refused_link") }
        return nil
    }

    /// Step 3.
    private func alwaysAsk(_ facts: LineFacts, planned: Set<String>) -> GateVerdict? {
        func ask(_ reason: AskReason, _ kind: RiskKind?, _ source: String, permanent: Bool = false) -> GateVerdict {
            GateVerdict(.ask(reason), step: .keyCombo, source: source, facts: facts, fast: true, kind: kind, permanent: permanent)
        }
        if let v = rules.ruleCheck(facts.rule, planned: planned), v.action == .confirm {
            if rules.closes(facts.rule, planned: planned) != nil {
                return ask(.riskyKeyCombo, .quit, "rules:\(v.reason)")
            }
            switch v.rule {
            case .deleteCombo?:
                // Cmd+Delete moves to the Trash; with Shift (empty the
                // Trash) or Option (delete immediately) it cannot be undone.
                let down = rules.keysDown(facts.rule, planned).union(rules.heldKeys(planned))
                let forever = down.contains(KeyName("shift")) || down.contains(KeyName("option"))
                return ask(.riskyKeyCombo, .delete, "rules:\(v.reason)", permanent: forever)
            case .closeCombo?: return ask(.riskyKeyCombo, .quit, "rules:\(v.reason)")
            case .sendCombo?: return ask(.riskyKeyCombo, .send, "rules:\(v.reason)")
            case .multilineText?: return ask(.multilineText, .other, "rules:\(v.reason)")
            default: return ask(.riskyTypedText, .other, "rules:\(v.reason)")
            }
        }
        if facts.rule.types, HardDeny.agent(facts.rule.text ?? "") == .startsSelf {
            return ask(.riskyTypedText, .other, "starts_agent")
        }
        return nil
    }

    /// Step 4.
    private func nameRule(_ facts: LineFacts, context: PolicyContext, planned: Set<String>) -> GateVerdict? {
        func ask(
            _ reason: AskReason, _ kind: RiskKind?, _ source: String, permanent: Bool = false, host: String? = nil,
            url: String? = nil
        ) -> GateVerdict {
            GateVerdict(
                .ask(reason), step: .name, source: source, facts: facts, fast: true, kind: kind, permanent: permanent,
                host: host, url: url)
        }
        // A password field first: whatever its name, the text is a secret.
        if facts.secure { return ask(.secureField, .credential, "secure_field") }
        let floor = GateRules.floor(facts.rule, targets: facts.targets)
        if !floor.isEmpty || facts.targets.contains(where: Self.extraRiskyName) {
            let texts = facts.targetTexts
            let kind = PolicyWords.kind(texts)
            return ask(.riskyName(kind), kind, floor.isEmpty ? "extra_risk_word" : "rules:\(floor)",
                permanent: kind == .delete && PolicyWords.permanent(texts))
        }
        if GateRules.pressesFocus(facts.rule), facts.rule.element == nil, facts.targets.isEmpty {
            return ask(.unknownFocus, nil, "unknown_focus")
        }
        if facts.rule.types, FieldRules.tabThenPress((facts.rule.text ?? "").scalars) {
            return ask(.unknownFocus, nil, "tab_then_press")
        }
        if GateRules.pressesReturn(facts.rule) {
            if ReturnRule.isChatApp(context.app) { return ask(.returnMaySend, .send, "return_in_chat_app") }
            if let focus = context.focus, ReturnRule.isAddressBar(focus, app: context.app) {
                let sites = visited.union(context.visitedSites)
                switch SiteCheck.checkAddressBar(focus.value, userText: context.userWords, visited: sites) {
                case .pass: return nil
                case .newSite(let host), .longQuery(let host):
                    // With a judge, it decides (`siteQuestion`).
                    if judge != nil { return nil }
                    let address = SiteCheck.addressBarValue(focus.value)
                    var url: String?
                    if case .address(let u) = address { url = u.absoluteString }
                    return ask(.unfamiliarURL, .other, "address_bar_site", host: host.isEmpty ? nil : host, url: url)
                case .unreadable:
                    return ask(.unfamiliarURL, .other, "address_bar_unreadable")
                }
            }
            let plain = rules.keysDown(facts.rule, planned).isSubset(of: GateRules.keys(["return", "shift"]))
            let app = plain ? context.app?.bundleID : nil
            // The focus read now as well as the target: Return goes wherever the focus is.
            let live = facts.rule.element == nil ? context.focus.map { [$0.element] } ?? [] : []
            if (facts.targets + live).contains(where: { FieldRules.returnMaySend($0, app: app) }) {
                return ask(.returnMaySend, .send, "return_may_send")
            }
        }
        if let url = facts.link {
            let sites = visited.union(context.visitedSites)
            switch SiteCheck.check(url, userText: context.userWords, visited: sites) {
            case .pass: break
            case .newSite(let host), .longQuery(let host):
                // With a judge, it decides (`siteQuestion`).
                if judge != nil { break }
                return ask(.unfamiliarURL, .other, "open_site", host: host, url: url.absoluteString)
            case .unreadable:
                return ask(.unfamiliarURL, .other, "open_site_unreadable", url: url.absoluteString)
            }
        }
        return nil
    }

    /// A target named with one of this app's extra risk words, or inside a
    /// dialog whose text has one (unless it backs out of the dialog).
    static func extraRiskyName(_ el: RuleElement) -> Bool {
        if el.names.contains(where: { PolicyWords.extraRisk($0) != nil }) { return true }
        let dialog = el.dialogText
        return !dialog.isEmpty && PolicyWords.extraRisk(dialog) != nil && !RiskWords.backsOut(el.name)
    }

    static func inDialog(_ el: RuleElement) -> Bool {
        !el.dialogText.isEmpty || el.layer == Layer.dialog.rawValue || el.layer == Layer.sheet.rawValue
    }

    /// Step 5: `press #N` or `type #N` of one plain line on an ordinary named
    /// text field, nothing held.
    private func fastLane(_ facts: LineFacts, rule: RuleCommand, planned: Set<String>) -> GateVerdict? {
        guard let why = rules.fastAllow(rule, planned: planned), let el = rule.element, !Self.inDialog(el),
            !el.names.contains(where: PolicyWords.risky)
        else { return nil }
        return GateVerdict(.allow, step: .fastLane, source: "fast_lane: \(why)", facts: facts, fast: true, axOnly: true)
    }

    /// Roles a click presses.
    static let pressableRoles: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXDisclosureTriangle", "AXTab",
    ]
    /// Roles a web page cannot fake into something else: links, tabs, radio
    /// buttons and check boxes.
    static let webSafeRoles: Set<String> = ["AXLink", "AXRadioButton", "AXCheckBox", "AXTab"]

    /// Step 6: a `#N` element, or the element read again under a click,
    /// that is clearly named, not in a dialog, with nothing held, and not a
    /// plain button inside a web page.
    private func clearTarget(_ facts: LineFacts, context: PolicyContext, planned: Set<String>) -> GateVerdict? {
        let el: RuleElement
        let inWeb: Bool?
        if let e = facts.element, let n = facts.command.element?.number {
            el = RuleElement(e)
            inWeb = context.webArea[n]
        } else if let hit = context.pointHit, case .some((let x, let y)) = Self.clickPoint(facts.command), hit.x == x,
            hit.y == y, Self.pressableRoles.contains(hit.element.role ?? ""),
            x >= hit.rect.x, x < hit.rect.maxX, y >= hit.rect.y, y < hit.rect.maxY
        {
            el = hit.element
            inWeb = hit.inWebArea
        } else {
            return nil
        }
        let visible = [el.title, el.label].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !visible.isEmpty else { return nil }
        let names = el.names
        if names.contains(where: { PolicyWords.risky($0) || PolicyWords.ambiguous($0) }) { return nil }
        if Self.inDialog(el) { return nil }
        if !rules.heldKeys(planned).isEmpty || rules.mouseHeld(planned) { return nil }
        if inWeb != false {
            let role = el.role ?? ""
            let tab = (el.subrole ?? "") == "AXTabButton"
            guard Self.webSafeRoles.contains(role) || tab else { return nil }
        }
        return GateVerdict(.allow, step: .clearTarget, source: "clear_target", facts: facts, fast: true)
    }

    static func clickPoint(_ command: Command) -> (Int, Int)? {
        switch command {
        case .click(let x, let y, _, _), .double(let x, let y): (x, y)
        default: nil
        }
    }

    /// Step 7: the risk judge; without one, the local word list on the
    /// user's request and the recent actions.
    private func judgeStep(_ facts: LineFacts, canonical: String, context: PolicyContext, note: String? = nil) async
        -> GateVerdict
    {
        let canvasLine: Bool = {
            switch facts.command {
            case .drag, .holdMouse, .releaseMouse: return context.paintCanvas
            default: return false
            }
        }()
        if canvasLine, canvasRound == context.round {
            return GateVerdict(.allow, step: .judge, source: "judge:canvas_round", facts: facts, fast: true)
        }
        guard let judge else {
            let texts = [context.taskText, canonical] + context.recentActions + facts.targetTexts
            if texts.contains(where: PolicyWords.risky) {
                return GateVerdict(.ask(.localWordList), step: .judge, source: "local_words", facts: facts, fast: true)
            }
            return GateVerdict(.allow, step: .judge, source: "local_words", facts: facts, fast: true)
        }
        let outcome = await askJudge(judge, facts, canonical: canonical, context: context, note: note)
        switch outcome {
        case .answer(let a):
            let kind = a.kind == .other ? nil : a.kind
            if a.score >= settings.threshold {
                let forever = kind == .delete && PolicyWords.permanent(facts.targetTexts + [canonical])
                return GateVerdict(
                    .ask(.judged(a.kind ?? .other)), step: .judge, source: "judge", facts: facts, risk: a.score,
                    kind: kind ?? .other, permanent: forever)
            }
            if canvasLine { canvasRound = context.round }
            return GateVerdict(.allow, step: .judge, source: "judge", facts: facts, risk: a.score)
        case .timedOut:
            return GateVerdict(.ask(.judgeUnavailable), step: .judge, source: "judge:timeout", facts: facts)
        case .failed:
            return GateVerdict(.ask(.judgeUnavailable), step: .judge, source: "judge:error", facts: facts)
        case .malformed:
            return GateVerdict(.ask(.judgeUnavailable), step: .judge, source: "judge:malformed", facts: facts)
        }
    }

    /// One risk question to the judge about a line, with what a rule found
    /// (`note`) when one flagged it.
    private func askJudge(
        _ judge: any Judge, _ facts: LineFacts, canonical: String, context: PolicyContext, note: String?
    ) async -> JudgeCall.Outcome {
        var action = canonical
        if let t = facts.targets.first { action += " on " + t.describe }
        if let app = context.app { action += " in app " + RuleText.quote(app.name) }
        if let note { action += "; " + note }
        let point: (x: Int, y: Int)? = {
            if let p = Self.clickPoint(facts.command) { return (p.0, p.1) }
            if case .drag(let x, let y, _, _) = facts.command { return (x, y) }
            return facts.element.map { $0.rect.center }
        }()
        return await JudgeCall.ask(
            judge, .risk(action: action), context: JudgeContext(frame: context.frame, table: context.table, targetPoint: point),
            timeout: settings.judgeTimeout, clock: clock)
    }

    /// "Let the judge decide" (`JudgeDecides`): a rule's question goes to
    /// the judge, and the line runs when the judge finds it harmless.
    private func letJudgeDecide(_ v: GateVerdict, facts: LineFacts, canonical: String, context: PolicyContext) async
        -> GateVerdict
    {
        // Text for a password field always asks, whichever rule spoke first.
        guard settings.judgeDecides, let judge, JudgeDecides.applies(to: context.origin), !v.judgeKept, !v.secure,
            !facts.secure, case .ask(let reason) = v.decision
        else { return v }
        if reason == .judgeUnavailable {
            // No rule flagged it and the judge did not answer: the local
            // word list decides, as it does without a judge.
            let texts = [context.taskText, canonical] + context.recentActions + facts.targetTexts
            return texts.contains(where: PolicyWords.risky) ? v : v.clearedByJudge(risk: nil)
        }
        // A web address the judge was already asked about.
        if reason == .unfamiliarURL, v.step == .judge { return v }
        guard let note = JudgeDecides.note(reason) else { return v }
        switch await askJudge(judge, facts, canonical: canonical, context: context, note: note) {
        case .answer(let a):
            return a.score < settings.threshold ? v.clearedByJudge(risk: a.score) : v.keptByJudge(risk: a.score)
        case .timedOut, .failed, .malformed:
            return v
        }
    }

    /// The web address a line opens when the new-site check does not pass
    /// it: an `open` link, or Return in a browser's address bar. `note`
    /// tells the judge what the check found, with the user's own words.
    private func siteQuestion(_ facts: LineFacts, context: PolicyContext)
        -> (note: String, host: String?, url: String?, source: String)?
    {
        let sites = visited.union(context.visitedSites)
        var result: SiteCheck.Result = .pass
        var url: URL?
        var source = "open_site"
        if let link = facts.link {
            result = SiteCheck.check(link, userText: context.userWords, visited: sites)
            url = link
        } else if GateRules.pressesReturn(facts.rule), let focus = context.focus,
            ReturnRule.isAddressBar(focus, app: context.app)
        {
            result = SiteCheck.checkAddressBar(focus.value, userText: context.userWords, visited: sites)
            if case .address(let u) = SiteCheck.addressBarValue(focus.value) { url = u }
            source = "address_bar_site"
        }
        let words = PlainText.line(context.userWords, limit: 300)
        let said = words.isEmpty ? "the user's own words are not known" : "the user's own words: " + RuleText.quote(words)
        let address = url.map { "opens the web address " + RuleText.quote(PlainText.line($0.absoluteString, limit: 300)) }
        switch result {
        case .pass, .unreadable:
            return nil
        case .newSite(let host):
            let what = (address ?? "opens a web address") + ", whose site \(host) the user did not name"
            return ("\(what); \(said)", host.isEmpty ? nil : host, url?.absoluteString, source)
        case .longQuery(let host):
            let what = (address ?? "opens a web address") + ", which carries a long query"
            return ("\(what); \(said)", host.isEmpty ? nil : host, url?.absoluteString, source)
        }
    }

    // MARK: command order

    /// On a Return, the whole line typed since the last one: the deny and
    /// agent rules of the port, and this app's own agent rule.
    private func typedLineCheck(_ facts: LineFacts) -> GateVerdict? {
        let rule = facts.rule
        guard rules.entersLine(rule), !rules.line.text.isEmpty || rules.line.overflow else { return nil }
        let typed = rule.types && !rules.chords()
        let whole = rules.line.text + (typed ? rule.text ?? "" : "")
        if let v = rules.lineCheck(rule) {
            if v.action == .deny {
                return GateVerdict(
                    .deny(Self.denyReason(v.rule, text: whole)), step: .inOrder, source: "typed_line:\(v.reason)",
                    facts: facts, fast: true)
            }
            if v.action == .confirm {
                return GateVerdict(
                    .ask(.riskyTypedText), step: .inOrder, source: "typed_line:\(v.reason)", facts: facts, fast: true,
                    kind: .other)
            }
        }
        switch HardDeny.agent(whole) {
        case .checksOff?:
            return GateVerdict(
                .deny(.unsafeAgentLaunch), step: .inOrder, source: "typed_line:agent_checks_off", facts: facts, fast: true)
        case .startsSelf?:
            return GateVerdict(
                .ask(.riskyTypedText), step: .inOrder, source: "typed_line:starts_agent", facts: facts, fast: true,
                kind: .other)
        case nil:
            return nil
        }
    }

    // MARK: ask me first

    /// With "Ask me first" off, a plain send or a recoverable delete runs.
    /// External origins always behave as if it were on.
    private func applyAskMeFirst(_ v: GateVerdict, origin: RequestOrigin) -> GateVerdict {
        guard !settings.askMeFirst, AskMeFirst.applies(to: origin), case .ask(let reason) = v.decision,
            !AskMeFirst.stillAsks(reason: reason, kind: v.kind, permanent: v.permanent)
        else { return v }
        return v.allowedWithAskMeFirstOff()
    }

    /// Both ask, but `strict` (read now) asks about a password field or a
    /// delete that cannot be undone and `v` (assessed earlier) did not: the
    /// confirmation must hide the text and say so, and "Ask me first" being
    /// off must not let it through.
    static func moreSensitive(_ strict: GateVerdict, than v: GateVerdict) -> Bool {
        guard case .ask = strict.decision, case .ask = v.decision else { return false }
        return (strict.secure && !v.secure) || (strict.permanent && !v.permanent)
    }

    private func rank(_ d: Decision) -> Int {
        switch d {
        case .allow: 0
        case .ask: 1
        case .deny: 2
        }
    }
}
