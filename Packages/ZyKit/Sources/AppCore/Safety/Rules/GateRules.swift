// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// A key name compared by Unicode scalars and ordered by code points, as
/// Python's `str` (Swift's `String` would merge canonically equivalent typed
/// characters and sort by another order).
struct KeyName: Hashable, Comparable, Sendable {
    let values: [UInt32]

    init(_ s: String) { values = s.unicodeScalars.map(\.value) }
    init<C: Collection>(_ s: C) where C.Element == Unicode.Scalar { values = s.map(\.value) }

    var string: String {
        var v = String.UnicodeScalarView()
        v.append(contentsOf: values.compactMap(Unicode.Scalar.init))
        return String(v)
    }

    static func < (a: KeyName, b: KeyName) -> Bool { a.values.lexicographicallyPrecedes(b.values) }

    /// `rightcmd` -> `cmd`: a right-hand modifier counts as the modifier.
    var unsided: KeyName {
        let right: [UInt32] = Array("right".unicodeScalars.map(\.value))
        guard values.starts(with: right), values != right else { return self }
        return KeyName(Array(values.dropFirst(5)).compactMap(Unicode.Scalar.init))
    }
}

/// Text typed since the last Return. A command typed in pieces passes each
/// piece's check, so the Return that runs it checks the whole line again
/// against the deny and agent rules. One record per session.
public struct TypedLine: Sendable, Equatable {
    public var text: String = ""
    /// The line grew past the cap and only its tail is kept: its Return asks.
    public var overflow = false

    public init() {}
}

/// The safety rules ported from Freefall's gate, without the risk judge:
/// hard deny and always-confirm rules (`ruleCheck`), which commands need a
/// risk score (`needsRiskCheck`), the name floor, the fast path, the
/// Return-may-send and unknown-focus floors, the checks in command order
/// (held keys, the typed line) and what stays asked with confirmations off.
///
/// This layer answers exactly as Freefall's Python rules do (parity tests on
/// Freefall's data). What ZyDive adds or tightens is the safety policy's
/// job, outside this layer.
public struct GateRules: Sendable {
    /// Risk checks on (Freefall's "mutating" mode) or off (deny rules only).
    public var riskChecks = true
    /// The fast path for `press #N` and `type #N` on an ordinary text field.
    public var fastPath = true
    /// With confirmations off, every confirm runs except quit and close.
    public var confirmations = true
    /// The judge score at or above which the line asks.
    public var threshold = 0.6
    /// Keys and buttons held by lines that ran.
    public var held: Set<String> = []
    /// Typed since the last Return.
    public var line = TypedLine()

    public init() {}

    // MARK: tables

    static func keys(_ k: [String]) -> Set<KeyName> { Set(k.map(KeyName.init)) }

    /// Move to Trash, Empty Trash, delete immediately: deleting files.
    static let confirmCombos = [keys(["cmd", "delete"]), keys(["cmd", "shift", "delete"]), keys(["cmd", "option", "delete"])]
    /// Quitting an app and closing a window or tab can lose unsaved work the
    /// model cannot see: these ask at any score, and with confirmations off.
    static let closeCombos = [keys(["cmd", "q"]), keys(["cmd", "w"])]
    /// Send shortcuts: Cmd+Return (Mail, Messages, Slack, Gmail, Outlook) and Mail's Cmd+Shift+D.
    static let sendCombos = [keys(["cmd", "return"]), keys(["cmd", "shift", "d"])]
    /// Navigation, clipboard and view combos that cannot send, delete or buy.
    static let safeCombos = [
        ["cmd", "l"], ["cmd", "t"], ["cmd", "f"], ["cmd", "c"], ["cmd", "a"], ["cmd", "z"], ["cmd", "space"],
        ["cmd", "tab"], ["cmd", "shift", "t"], ["cmd", "r"], ["cmd", "["], ["cmd", "]"], ["cmd", "="], ["cmd", "+"],
        ["cmd", "-"], ["shift", "tab"], ["cmd", "shift", "tab"], ["control", "tab"], ["control", "shift", "tab"],
    ].map(keys)
    /// Control+M and Control+J run a terminal line like Return.
    static let returnChords = [keys(["control", "m"]), keys(["control", "j"])]
    /// Space and Return press whatever has keyboard focus.
    static let focusKeys = keys(["return", "space"])
    static let safeKeys = keys(["up", "down", "left", "right", "tab", "escape", "pageup", "pagedown", "home", "end"])
    static let modifierKeys = keys(["cmd", "control", "option", "shift", "fn"])
    static let chordModifiers = keys(["cmd", "control", "option"])
    static let checkVerbs: Set<String> = ["click", "double", "drag", "type", "press", "el_press", "el_type", "open"]
    static let fastInputRoles: Set<String> = ["AXTextField", "AXSearchField"]
    static let fastVerbs: Set<String> = ["el_press", "el_type"]
    static let mouse = KeyName("mouse")
    static let returnKey = KeyName("return")
    static let control = KeyName("control")

    static let closeReason = "quits or closes"
    static let escapedReason = "types text spelled in escape codes"
    static let typedLineCap = 4000
    static let typedLineNote = " (the whole typed line)"

    // MARK: keys

    /// The key a typed character goes down as, for chords under held keys.
    static func typedKey(_ ch: Unicode.Scalar) -> KeyName {
        if ShellText.isBreak(ch) { return returnKey }
        if ch == " " { return KeyName("space") }
        if ch == "\t" { return KeyName("tab") }
        return KeyName(Py.lower([ch]))
    }

    /// Keys held down: by earlier planned lines (`planned`) and by lines that ran.
    func heldKeys(_ planned: Set<String> = []) -> Set<KeyName> {
        var out = Set(planned.union(held).map { KeyName($0).unsided })
        out.remove(Self.mouse)
        return out
    }

    func mouseHeld(_ planned: Set<String> = []) -> Bool {
        planned.contains { KeyName($0) == Self.mouse } || held.contains { KeyName($0) == Self.mouse }
    }

    /// The keys a press or key hold puts down together, with the keys held.
    func keysDown(_ cmd: RuleCommand, _ planned: Set<String> = []) -> Set<KeyName> {
        var keys: Set<KeyName>
        if cmd.verb == "press" {
            keys = Set((cmd.keys ?? []).map(KeyName.init))
        } else if cmd.verb == "hold", let k = cmd.key, KeyName(k) != Self.mouse {
            keys = [KeyName(k)]
        } else {
            return []
        }
        keys.formUnion(heldKeys(planned))
        return Set(keys.map(\.unsided))
    }

    static func comboText(_ keys: Set<KeyName>) -> String {
        keys.sorted().map(\.string).joined(separator: "+")
    }

    func combo(_ keys: Set<KeyName>) -> RuleVerdict? {
        if Self.confirmCombos.contains(where: { $0.isSubset(of: keys) }) {
            return RuleVerdict(.confirm, "deletes: \(Self.comboText(keys))", rule: .deleteCombo)
        }
        if Self.closeCombos.contains(where: { $0.isSubset(of: keys) }) {
            return RuleVerdict(.confirm, "\(Self.closeReason): \(Self.comboText(keys))", rule: .closeCombo)
        }
        if Self.sendCombos.contains(where: { $0.isSubset(of: keys) }) {
            return RuleVerdict(.confirm, "sends: \(Self.comboText(keys))", rule: .sendCombo)
        }
        return nil
    }

    /// A combo fires once a non-modifier key is down with it: holding cmd
    /// alone does nothing yet, but cmd joining a held delete repeats as
    /// Cmd+Delete.
    private static func fires(_ cmd: RuleCommand, _ keys: Set<KeyName>) -> Bool {
        !keys.isEmpty && (cmd.verb == "press" || cmd.modifier != true || !keys.isSubset(of: modifierKeys))
    }

    // MARK: rules 1 and 2

    /// The deny and agent rules for typed text, on one `type` line or on the
    /// whole line typed before a Return.
    public static func textRules(_ text: String) -> RuleVerdict? {
        let s = text.scalars
        let joined = ShellText.joinContinuations(s)
        if ShellText.denies(ShellText.normalizeForDeny(s))
            || (joined != s && ShellText.denies(ShellText.normalizeForDeny(joined)))
        {
            return RuleVerdict(.deny, "dangerous shell text", rule: .dangerousShellText)
        }
        switch AgentLaunch.check(s) {
        case .deny:
            return RuleVerdict(.deny, "starts another Freefall agent with its checks off", rule: .agentWithChecksOff)
        case .confirm:
            return RuleVerdict(.confirm, "starts another Freefall agent", rule: .startsAgent)
        case nil:
            break
        }
        // A $'...' whose escape spells a letter or digit, as in $'\x73'udo,
        // asks, whatever the quoting around it.
        if ShellText.ansiCSpellsCommand(s) {
            return RuleVerdict(.confirm, escapedReason, rule: .escapedText)
        }
        return nil
    }

    /// Hard deny and always-confirm rules, or nil. `planned`: keys earlier
    /// planned lines hold down.
    public func ruleCheck(_ cmd: RuleCommand, planned: Set<String> = []) -> RuleVerdict? {
        if cmd.types {
            let text = cmd.text ?? ""
            if let v = Self.textRules(text) { return v }
            if ShellText.hasLineBreak(text.unicodeScalars) {
                // Typing this presses Return mid-text in whatever app has focus.
                return RuleVerdict(.confirm, "multiline text presses Return", rule: .multilineText)
            }
            let down = heldKeys(planned)
            if !down.isDisjoint(with: Self.chordModifiers) {
                // Under a held Cmd, Control or Option each typed character is
                // a chord: `hold cmd`, `hold shift`, `type "d"` is Cmd+Shift+D.
                for ch in text.unicodeScalars {
                    if let v = combo(down.union([Self.typedKey(ch)])) { return v }
                }
            }
        }
        let keys = keysDown(cmd, planned)
        if Self.fires(cmd, keys) { return combo(keys) }
        return nil
    }

    /// `press` or `hold` of Space or Return: it presses whatever has focus.
    static func isFocusKey(_ cmd: RuleCommand) -> Bool {
        if cmd.verb == "press" { return (cmd.keys ?? []).contains { focusKeys.contains(KeyName($0)) } }
        return cmd.verb == "hold" && cmd.key.map { focusKeys.contains(KeyName($0)) } == true
    }

    /// `press` or `hold` of Return, with or without modifiers.
    static func pressesReturn(_ cmd: RuleCommand) -> Bool {
        if cmd.verb == "press" { return (cmd.keys ?? []).contains { KeyName($0) == returnKey } }
        return cmd.verb == "hold" && cmd.key.map { KeyName($0) == returnKey } == true
    }

    /// Space or Return reaching whatever has focus: the key, or typed text
    /// with a space or a line break.
    static func pressesFocus(_ cmd: RuleCommand) -> Bool {
        if isFocusKey(cmd) { return true }
        guard cmd.types else { return false }
        let t = (cmd.text ?? "").unicodeScalars
        return t.contains(" ") || ShellText.hasLineBreak(t)
    }

    /// Whether the command gets a risk score.
    public func needsRiskCheck(_ cmd: RuleCommand, planned: Set<String> = []) -> Bool {
        let key = cmd.key.map(KeyName.init)
        if riskChecks, cmd.verb == "hold" || cmd.verb == "release", key == Self.mouse {
            // A button press, same risk as a click; the release is where a button fires.
            return true
        }
        if riskChecks, cmd.verb == "release", key == KeyName("all"), mouseHeld(planned) {
            return true  // `release all` lets go of the held mouse button too
        }
        if riskChecks, Self.isFocusKey(cmd) {
            return true  // `hold return` presses the focused button like `press return`
        }
        if riskChecks, cmd.verb == "hold", key != Self.mouse {
            // A held key goes down like a press; a modifier or a navigation key alone does nothing.
            return cmd.modifier != true && !(key.map { Self.safeKeys.contains($0) } ?? false)
        }
        if !riskChecks || !Self.checkVerbs.contains(cmd.verb) { return false }
        if cmd.verb == "press" {
            let keys = Set((cmd.keys ?? []).map(KeyName.init))
            return !(keys.isSubset(of: Self.safeKeys) || Self.safeCombos.contains(keys))
        }
        return true
    }

    /// The close reason when the line, with the keys held, quits an app or
    /// closes a window or tab, else nil. Checked on its own: an earlier rule
    /// may name the line first, and cmd+delete+q still quits.
    public func closes(_ cmd: RuleCommand, planned: Set<String> = []) -> String? {
        let keys = keysDown(cmd, planned)
        if Self.fires(cmd, keys), Self.closeCombos.contains(where: { $0.isSubset(of: keys) }) {
            return "\(Self.closeReason): \(Self.comboText(keys))"
        }
        if cmd.types {
            let down = heldKeys(planned)
            if !down.isDisjoint(with: Self.chordModifiers) {
                for ch in (cmd.text ?? "").unicodeScalars {
                    let chord = down.union([Self.typedKey(ch)])
                    if Self.closeCombos.contains(where: { $0.isSubset(of: chord) }) {
                        return "\(Self.closeReason): \(Self.comboText(chord))"
                    }
                }
            }
        }
        return nil
    }

    // MARK: floors

    private static func elements(_ cmd: RuleCommand, _ targets: [RuleElement]) -> [RuleElement] {
        cmd.element.map { [$0] } ?? targets
    }

    /// Why the action asks whatever the score, or "": a target whose own
    /// names are a risk word, or a button in a dialog whose title or text is
    /// risky, unless the button backs out (Cancel, No). `under`: what the
    /// action lands on, as plain text.
    public static func floor(_ cmd: RuleCommand, under: String = "", targets: [RuleElement] = []) -> String {
        if !under.isEmpty, RiskWords.risky(under) { return "target is \(under)" }
        for el in elements(cmd, targets) {
            if el.names.contains(where: RiskWords.risky) { return "target is \(el.describe)" }
            let dialog = el.dialogText
            if !dialog.isEmpty, RiskWords.risky(dialog), !RiskWords.backsOut(el.name) {
                return "target is \(el.describe) in dialog \(RuleText.quote(dialog.prefixScalars(80)))"
            }
        }
        return ""
    }

    /// An ordinary named text field the fast path may act on.
    public static func fastField(_ el: RuleElement?) -> Bool {
        guard let el else { return false }
        let role = el.role ?? ""
        let secure = Py.lower("\(role) \(el.subrole ?? "")".scalars).string.contains("secure")
        guard fastInputRoles.contains(where: { FieldRules.same($0, role) }), !secure else { return false }
        if el.name.isEmpty || !el.dialogText.isEmpty { return false }  // unnamed or in a dialog: the screen decides
        let names = el.names
        return !names.isEmpty && names.allSatisfy(FieldRules.fastNameOK)
    }

    /// Why this command needs no judge call, or nil. Only `press #N` on, and
    /// `type #N` of one plain line into, an ordinary named text field, with
    /// nothing held.
    public func fastAllow(_ cmd: RuleCommand, planned: Set<String> = []) -> String? {
        guard fastPath, riskChecks, Self.fastVerbs.contains(cmd.verb) else { return nil }
        if !heldKeys(planned).isEmpty || mouseHeld(planned) { return nil }
        if cmd.verb == "el_type", !FieldRules.plainLine(cmd.text ?? "") { return nil }
        guard let el = cmd.element, Self.fastField(el), Self.floor(cmd, targets: [el]).isEmpty else { return nil }
        return cmd.verb == "el_press" ? "focuses \(el.describe)" : "one line into \(el.describe)"
    }

    /// The floor that makes a line ask whatever its risk score, or "": the
    /// name floor; Space or Return with no named focus; Return into a field
    /// where it may send (`app`: the bundle id of the app the line goes to,
    /// when known to be in front); text that tabs out of the field and then
    /// presses what took focus.
    public func askFloor(
        _ cmd: RuleCommand, under: String = "", targets: [RuleElement] = [], planned: Set<String> = [],
        app: String? = nil
    ) -> (reason: String, rule: RuleID)? {
        let floor = Self.floor(cmd, under: under, targets: targets)
        if !floor.isEmpty { return (floor, .targetName) }
        if Self.pressesFocus(cmd), cmd.element == nil, targets.isEmpty, under.isEmpty {
            return ("the focused element is unknown", .unknownFocus)
        }
        if Self.pressesReturn(cmd) {
            // Return in a chat composer sends; a low score let it run. It asks
            // unless the field is a search or address field, or a plain Return
            // (Shift at most) in a text area of an editor app.
            let plain = keysDown(cmd, planned).isSubset(of: Self.keys(["return", "shift"]))
            let editor = plain ? app : nil
            if let field = Self.elements(cmd, targets).first(where: { FieldRules.returnMaySend($0, app: editor) }) {
                return ("the focused element is \(field.describe), where Return may send", .returnMaySend)
            }
        }
        if cmd.types, FieldRules.tabThenPress((cmd.text ?? "").scalars) {
            return ("the focused element is unknown", .unknownFocus)
        }
        return nil
    }

    // MARK: assessment without the judge

    /// What the rules say before any judge is asked.
    public enum Precheck: Sendable {
        /// Decided by the rules: deny, confirm, a fast allow, or allow
        /// because the line needs no risk score.
        case decided(RuleVerdict)
        /// Needs a risk score; `floor` asks whatever the score.
        case needsScore(floor: (reason: String, rule: RuleID)?)
    }

    /// The rules, then the fast path, then the floors. `allowFast: false`
    /// skips the fast path (a fast line whose accessibility focus failed is
    /// checked again the normal way).
    public func precheck(
        _ cmd: RuleCommand, under: String = "", targets: [RuleElement] = [], planned: Set<String> = [],
        allowFast: Bool = true, app: String? = nil
    ) -> Precheck {
        if let v = ruleCheck(cmd, planned: planned) { return .decided(v) }
        guard needsRiskCheck(cmd, planned: planned) else { return .decided(RuleVerdict(.allow)) }
        if allowFast, let why = fastAllow(cmd, planned: planned) {
            return .decided(RuleVerdict(.allow, "fast path: \(why)", rule: .fastPath, fast: true))
        }
        return .needsScore(floor: askFloor(cmd, under: under, targets: targets, planned: planned, app: app))
    }

    /// The verdict for a line that needed a score: no usable score asks, a
    /// score at or above the threshold asks, a floor asks whatever the score.
    public func scored(_ score: Double?, floor: (reason: String, rule: RuleID)?, source: String) -> RuleVerdict {
        guard let score else {
            return RuleVerdict(.confirm, "no usable risk score: \(source)", rule: .noRiskScore)
        }
        if score >= threshold {
            return RuleVerdict(
                .confirm, "risk \(String(format: "%.2f", score)) >= \(threshold)", rule: .riskScore, risk: score)
        }
        if let floor { return RuleVerdict(.confirm, floor.reason, rule: floor.rule, risk: score) }
        return RuleVerdict(.allow, "", risk: score)
    }

    // MARK: command order

    /// The line runs: Return goes down (the key, or typed text with a line
    /// break), or Control+M or Control+J.
    func entersLine(_ cmd: RuleCommand) -> Bool {
        var keys: Set<KeyName>
        if cmd.verb == "press" {
            keys = Set((cmd.keys ?? []).map { KeyName($0).unsided })
        } else if cmd.verb == "hold" {
            keys = [KeyName(cmd.key ?? "None").unsided]
        } else if cmd.types {
            let text = (cmd.text ?? "").unicodeScalars
            if heldKeys().contains(Self.control) {
                let enters: Set<KeyName> = [KeyName("m"), KeyName("j"), Self.returnKey]
                return text.contains { enters.contains(Self.typedKey($0)) }
            }
            return ShellText.hasLineBreak(text)
        } else {
            return false
        }
        if keys.contains(Self.returnKey) { return true }
        keys.formUnion(heldKeys().intersection([Self.control]))
        return Self.returnChords.contains { $0.isSubset(of: keys) }
    }

    /// Typed characters go down as chords (a held Cmd, Control or Option).
    func chords() -> Bool { !heldKeys().isDisjoint(with: Self.chordModifiers) }

    /// On a Return, the deny and agent rules on the whole line typed since
    /// the last one (with this line's own text, if it types the Return).
    func lineCheck(_ cmd: RuleCommand) -> RuleVerdict? {
        guard entersLine(cmd), !line.text.isEmpty || line.overflow else { return nil }
        let typed = cmd.types && !chords()
        let whole = line.text + (typed ? cmd.text ?? "" : "")
        if let v = Self.textRules(whole) {
            return RuleVerdict(v.action, v.reason + Self.typedLineNote, rule: v.rule)
        }
        if line.overflow {
            return RuleVerdict(
                .confirm, "the typed line is over \(Self.typedLineCap) characters, too long to check",
                rule: .typedLineTooLong)
        }
        return nil
    }

    /// The verdict in command order. Assessments may run before earlier
    /// lines ran: a line is checked again against the keys held now (`hold
    /// cmd` then `press delete` asks like `press cmd+delete`), a Return
    /// checks the whole typed line, a fast allow is withdrawn once anything
    /// is held, and with confirmations off only quit and close still ask.
    public func ordered(_ cmd: RuleCommand, _ verdict: RuleVerdict) -> RuleVerdict {
        var v = verdict
        if v.action == .allow, let again = ruleCheck(cmd), again.action != .allow {
            v = RuleVerdict(again.action, again.reason, rule: again.rule, risk: v.risk)
        }
        if let l = lineCheck(cmd), v.action != .deny, l.action == .deny || v.action == .allow {
            v = RuleVerdict(l.action, l.reason, rule: l.rule, risk: v.risk)
        }
        if v.action == .allow, v.fast, !heldKeys().isEmpty || mouseHeld() {
            // The fast path was granted with nothing held; a held key or
            // button turns the line into a chord the judge never saw.
            v = RuleVerdict(.confirm, "a key or mouse button is held (fast path withdrawn)", rule: .fastPathWithdrawn)
        }
        if v.action == .confirm, !confirmations {
            if let closes = closes(cmd) { return RuleVerdict(.confirm, closes, rule: .closeCombo, risk: v.risk) }
            return RuleVerdict(.allow, v.reason + " (confirmations off)", rule: .confirmationsOff, risk: v.risk)
        }
        return v
    }

    /// After a line that ran (any verdict but deny): what it holds and what
    /// it typed.
    public mutating func noteRan(_ cmd: RuleCommand) {
        if cmd.verb == "hold", let k = cmd.key {
            held.insert(k)
        } else if cmd.verb == "release", let k = cmd.key {
            if k == "all" { held.removeAll() } else { held = held.filter { !FieldRules.same($0, k) } }
        }
        trackLine(cmd)
    }

    /// The text after its last line break that ends a line, or nil. A
    /// backslash before the break continues the line.
    static func lineAfter(_ text: Scalars) -> Scalars? {
        var i = text.count - 1
        while i >= 0 {
            if ShellText.isBreak(text[i]), !(i > 0 && text[i - 1] == "\\") { return Array(text[(i + 1)...]) }
            i -= 1
        }
        return nil
    }

    mutating func trackLine(_ cmd: RuleCommand) {
        var next: Scalars
        if cmd.types, !chords() {
            next = line.text.scalars + (cmd.text ?? "").scalars
            if let rest = Self.lineAfter(next) {
                next = rest
                line.overflow = false
            }
        } else if entersLine(cmd) {
            if line.text.unicodeScalars.last != "\\" {
                line = TypedLine()
                return
            }
            next = line.text.scalars + ["\n"]  // a backslash continues the line
        } else if cmd.verb == "press", let keys = cmd.keys, keys.count == 1, FieldRules.same(keys[0], "delete") {
            next = Array(line.text.scalars.dropLast())
        } else {
            return
        }
        if next.count > Self.typedLineCap {
            next = Array(next.suffix(Self.typedLineCap))
            line.overflow = true
        }
        line.text = next.string
    }

    // MARK: reported keys

    /// A held-key name as a client reports it, named as the rules name keys:
    /// `mouse_left` is the mouse, `ctrl` is control, `rightalt` is option. A
    /// name the key table does not know stays as sent, stripped and lowercased.
    public static func reportedKeyName(_ name: String) -> String {
        let k = Py.lower(Py.strip(name.unicodeScalars))
        if k.starts(with: ["m", "o", "u", "s", "e"]) { return "mouse" }
        let key = Keys.normalize(k) ?? k
        return KeyName(key).unsided.string
    }
}
