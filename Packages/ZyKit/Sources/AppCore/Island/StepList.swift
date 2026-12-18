import Foundation

/// The wording of one step in the island, chosen by code from what the
/// action does. A model's sentence never becomes a step title; the only
/// names that appear are an element's or app's name, and nothing that is
/// typed is ever shown (password fields or not).
public enum StepPhrase {
    /// Longest name shown inside a step title, in characters.
    public static let maxName = 40

    /// Every template key with its number of arguments.
    public static let allKeys: [(key: String, args: Int)] = [
        ("island.step.click", 0), ("island.step.clickNamed", 1),
        ("island.step.type", 0), ("island.step.typeNamed", 1), ("island.step.typePassword", 0),
        ("island.step.open", 1), ("island.step.press", 1),
        ("island.step.scroll", 0), ("island.step.wait", 0), ("island.step.drag", 0),
        ("island.step.move", 0), ("island.step.focus", 0), ("island.step.copy", 0),
        ("island.step.other", 0),
    ]

    /// What an action does, as far as the step title is concerned.
    public enum Kind: Hashable, Sendable {
        case click, type, open, press, scroll, wait, drag, move, focus, copy, other
    }

    /// The title for an action of `kind` on the element or app called `name`.
    /// `secure`: the target is a password field (its name is still shown,
    /// the typed text never is).
    public static func text(_ kind: Kind, name: String? = nil, keys: [String] = [], secure: Bool = false)
        -> LocalizedText
    {
        let n = name.map(clean) ?? ""
        switch kind {
        case .click: return n.isEmpty ? LocalizedText("island.step.click") : LocalizedText("island.step.clickNamed", [n])
        case .type:
            if secure { return LocalizedText("island.step.typePassword") }
            return n.isEmpty ? LocalizedText("island.step.type") : LocalizedText("island.step.typeNamed", [n])
        case .open: return n.isEmpty ? LocalizedText("island.step.other") : LocalizedText("island.step.open", [n])
        case .press:
            let combo = keyCombo(keys)
            return combo.isEmpty ? LocalizedText("island.step.other") : LocalizedText("island.step.press", [combo])
        case .scroll: return LocalizedText("island.step.scroll")
        case .wait: return LocalizedText("island.step.wait")
        case .drag: return LocalizedText("island.step.drag")
        case .move: return LocalizedText("island.step.move")
        case .focus: return LocalizedText("island.step.focus")
        case .copy: return LocalizedText("island.step.copy")
        case .other: return LocalizedText("island.step.other")
        }
    }

    /// The title for a step the engine reported. The engine reports the
    /// command line (`press #4`, `open "Mail"`, `press cmd+return`, `type`);
    /// anything that does not read as a command becomes "Other action", so
    /// free text from a model never shows up as a step.
    public static func text(forStepLine line: String) -> LocalizedText {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let verb = words.first?.lowercased() else { return text(.other) }
        let rest = words.count > 1 ? String(words[1]) : ""
        let onElement = rest.hasPrefix("#")
        switch verb {
        case "click", "double": return text(.click)
        case "press" where onElement: return text(.click)
        case "type": return text(.type)
        case "focus": return text(.focus)
        case "scroll": return text(.scroll)
        case "wait": return text(.wait)
        case "drag": return text(.drag)
        case "move": return text(.move)
        case "copy": return text(.copy)
        case "press":
            // Character keys are typing; their keys are never shown.
            let keys = rest.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
            return StepText.showsTypedKeys(keys) ? text(.type) : text(.press, keys: keys)
        case "hold", "release": return text(.other)
        case "open":
            guard case .command(let parsed)? = CommandParser.parse(trimmed, width: nil, height: nil),
                case .open(let target) = parsed.command
            else { return text(.other) }
            return text(.open, name: openName(target))
        default: return text(.other)
        }
    }

    /// What `open` names in a title: an app or folder by its name, a web or
    /// mail address by its host only (an address may carry a whole message).
    static func openName(_ target: String) -> String {
        if let url = URL(string: target), let scheme = url.scheme?.lowercased() {
            if scheme == "mailto" {
                let address = target.dropFirst("mailto:".count).split(separator: "?").first.map(String.init) ?? ""
                return address.split(separator: "@").last.map(String.init) ?? ""
            }
            if let host = url.host(), !host.isEmpty { return host }
            if scheme == "file" { return url.lastPathComponent }
        }
        if target.hasPrefix("/") || target.hasPrefix("~") {
            return (target as NSString).lastPathComponent
        }
        return target
    }

    /// `cmd+shift+return` -> `⌘⇧Return`.
    static func keyCombo(_ keys: [String]) -> String {
        let symbols: [String: String] = [
            "cmd": "⌘", "command": "⌘", "shift": "⇧", "option": "⌥", "alt": "⌥", "ctrl": "⌃", "control": "⌃",
            "fn": "fn ",
        ]
        var out = ""
        for raw in keys {
            let k = raw.trimmingCharacters(in: .whitespaces).lowercased()
            guard !k.isEmpty, k.unicodeScalars.allSatisfy({ $0.isASCII }) else { continue }
            if let s = symbols[k] {
                out += s
            } else {
                out += k.count == 1 ? k.uppercased() : k.prefix(1).uppercased() + k.dropFirst()
            }
        }
        return String(out.prefix(24))
    }

    /// One line, no control characters, at most `maxName` characters.
    static func clean(_ name: String) -> String {
        var out = ""
        var space = false
        for c in name.unicodeScalars {
            let cat = c.properties.generalCategory
            if cat == .control || cat == .format || cat == .lineSeparator || cat == .paragraphSeparator
                || c.properties.isWhitespace
            {
                space = !out.isEmpty
                continue
            }
            if space { out.append(" ") }
            space = false
            out.unicodeScalars.append(c)
        }
        return out.count <= maxName ? out : String(out.prefix(maxName - 1)) + "…"
    }
}

/// One row of the island's step list.
public struct StepRow: Hashable, Sendable, Identifiable {
    /// The id of the first step merged into this row.
    public let id: Int
    public let title: LocalizedText
    public let status: StepUpdate.Status
    /// Total time of the merged steps that finished, in milliseconds.
    public let durationMs: Int?
    /// How many engine steps this row stands for.
    public let count: Int
    /// In a dry run: this step would ask before running.
    public var asks: Bool { status == .confirming }

    public init(id: Int, title: LocalizedText, status: StepUpdate.Status, durationMs: Int?, count: Int = 1) {
        self.id = id
        self.title = title
        self.status = status
        self.durationMs = durationMs
        self.count = count
    }

    public var isCurrent: Bool { status == .active || status == .confirming }
}

/// The rows to show: at most `StepList.visible` around the current one, with
/// counts of the rows folded away above and below.
public struct StepWindow: Hashable, Sendable {
    public let rows: [StepRow]
    public let hiddenBefore: Int
    public let hiddenAfter: Int
}

/// Builds the step list from the engine's step updates.
public struct StepList: Hashable, Sendable {
    /// Rows shown around the current one.
    public static let visible = 5

    private var order: [Int] = []
    private var latest: [Int: StepUpdate] = [:]

    public init() {}

    public var isEmpty: Bool { order.isEmpty }

    /// Adds a step or replaces the one with the same id.
    public mutating func apply(_ update: StepUpdate) {
        if latest[update.id] == nil { order.append(update.id) }
        latest[update.id] = update
    }

    public mutating func removeAll() {
        order.removeAll()
        latest.removeAll()
    }

    /// All rows. Consecutive steps with the same title become one row
    /// (three scrolls in a row are one "Scroll"); a row is as far along as
    /// its latest step, and its time is the sum of its finished steps.
    public var rows: [StepRow] {
        var out: [StepRow] = []
        for id in order {
            guard let u = latest[id] else { continue }
            let title = StepPhrase.text(forStepLine: u.text)
            if let last = out.last, last.title == title, Self.mergeable(last.status, u.status) {
                let total: Int? =
                    switch (last.durationMs, u.durationMs) {
                    case (nil, nil): nil
                    case (let a, let b): (a ?? 0) + (b ?? 0)
                    }
                out[out.count - 1] = StepRow(
                    id: last.id, title: title, status: u.status, durationMs: total, count: last.count + 1)
            } else {
                out.append(StepRow(id: id, title: title, status: u.status, durationMs: u.durationMs))
            }
        }
        return out
    }

    /// A failed or skipped step stays its own row; done and running steps
    /// of the same kind merge.
    static func mergeable(_ a: StepUpdate.Status, _ b: StepUpdate.Status) -> Bool {
        let joins: Set<StepUpdate.Status> = [.done, .active, .pending, .confirming]
        return joins.contains(a) && joins.contains(b) && a != .pending
    }

    /// Index of the current row: the one running or waiting for the user,
    /// else the last finished one.
    public static func currentIndex(_ rows: [StepRow]) -> Int? {
        if let i = rows.lastIndex(where: { $0.isCurrent }) { return i }
        if let i = rows.lastIndex(where: { $0.status != .pending }) { return i }
        return rows.isEmpty ? nil : 0
    }

    /// The rows around the current one (`visible` at most).
    public var window: StepWindow { Self.window(rows) }

    public static func window(_ rows: [StepRow], size: Int = visible) -> StepWindow {
        guard rows.count > size, let current = currentIndex(rows) else {
            return StepWindow(rows: rows, hiddenBefore: 0, hiddenAfter: 0)
        }
        let start = min(max(0, current - size / 2), rows.count - size)
        return StepWindow(
            rows: Array(rows[start..<start + size]), hiddenBefore: start, hiddenAfter: rows.count - start - size)
    }

    /// "2/4" in the collapsed island: the current row's position and the
    /// number of rows; nil without steps.
    public var progress: (current: Int, total: Int)? {
        let r = rows
        guard let i = Self.currentIndex(r) else { return nil }
        return (i + 1, r.count)
    }
}
