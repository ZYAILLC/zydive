import AppCore
import Foundation
import Synchronization
import TestSupport

/// FixtureApp, simulated in this process for the parts the acceptance
/// tasks use: the search, form, controls and about sections of the main
/// window, and the chat window beside it.
///
/// It has the real app's accessibility identifiers, texts (English and
/// Chinese), behaviour (search, open a result, edit and submit the form,
/// press an icon, choose a contact and send with Return) and action log
/// format, so the tasks' checks read it exactly like the real app's log.
/// Nothing is drawn, no window opens and no input event is posted: it lets
/// the whole bench run, with the real task loop, safety gate and command
/// runner, while the Mac is in use.
public final class SimFixture: Sendable {
    /// One control as the element reader would list it.
    public struct Control: Sendable, Hashable {
        public let identifier: String
        public let role: String
        public var title: String?
        public var placeholder: String?
        public var value: String?
        public let rect: PixelRect
        public var dialog: String?
        public var layer: Layer?
    }

    struct State {
        var section: String
        var query = ""
        var searched: String?
        var results: [String] = []
        var opened: String?
        var name = ""
        var city = ""
        var submissions = 0
        var contact: Contact?
        var draft = ""
        var messages: [String: [String]] = [:]
        var lastIcon: String?
        var deleteDialog = false
        var focus: String?
        var seq = 0
        var lines: [String] = []
    }

    struct Contact: Sendable {
        let id: String
        let name: String
        let departmentKey: String
        let department: String
    }

    public let language: TaskLanguage
    /// A made-up process for the simulated app.
    public let app: AppRef
    public let target: TargetProcess
    public static let width = 1280
    public static let height = 800
    private let state: Mutex<State>
    private let clock: any SessionClock

    public init(section: String, language: TaskLanguage, clock: any SessionClock) {
        self.language = language
        self.clock = clock
        app = AppRef(name: "FixtureApp", bundleID: Brand.fixtureBundleID, pid: 77_001)
        target = TargetProcess(pid: 77_001, startedAt: Date(timeIntervalSince1970: 1_800_000_000), bundleID: Brand.fixtureBundleID)
        state = Mutex(State(section: section))
        log("app.launched", ["pid": 77_001, "section": section])
        log("app.ready", [:])
    }

    // MARK: Reading

    /// The action log so far, parsed the way the real app's log is.
    public var entries: [FixtureLogEntry] {
        state.withLock { $0.lines }.compactMap { FixtureLogEntry(line: Substring($0)) }
    }

    /// The values of the text fields, by identifier.
    public var fields: [String: String] {
        state.withLock { s in
            ["search-field": s.query, "form-name": s.name, "form-city": s.city, "chat-input": s.draft]
        }
    }

    /// The controls on screen now, in listing order.
    public var controls: [Control] { state.withLock { layout($0) } }

    /// The control with keyboard focus.
    public var focused: Control? {
        state.withLock { s in s.focus.flatMap { id in layout(s).first { $0.identifier == id } } }
    }

    /// The control under a point (the last listed wins, as it is drawn on top).
    public func control(atX x: Int, y: Int) -> Control? {
        controls.last { $0.rect.contains(x: x, y: y) }
    }

    /// The control with this identifier, if on screen.
    public func control(_ identifier: String) -> Control? {
        controls.first { $0.identifier == identifier }
    }

    /// The controls as an element table for frame `seq`.
    public func table(seq: UInt32) -> ElementTable {
        var items: [Int: UIElementInfo] = [:]
        for (i, c) in controls.enumerated() {
            items[i + 1] = UIElementInfo(
                id: i + 1, role: c.role, title: c.title, placeholder: c.placeholder, identifier: c.identifier,
                value: c.value, dialog: c.dialog, layer: c.layer, rect: c.rect)
        }
        return ElementTable(
            id: "sim-\(seq)", frameSeq: seq, items: items, truncated: false, width: Self.width, height: Self.height)
    }

    // MARK: Acting

    /// What an action did, for the frame that follows it.
    public enum Effect: Sendable, Equatable {
        case none
        /// Part of the screen changed.
        case changed(PixelRect)
    }

    /// AXPress on a control, or a click on it.
    @discardableResult
    public func press(_ identifier: String) -> Effect {
        let result = state.withLock { s -> (Effect, [(String, [String: any Sendable])]) in
            var out: [(String, [String: any Sendable])] = []
            let effect: Effect
            if let section = identifier.dropPrefix("section-") {
                s.section = section
                s.focus = nil
                out.append(("section.opened", ["section": section]))
                effect = .changed(Self.mainArea)
            } else if identifier == "search-button" {
                out.append(search(&s, via: "button"))
                effect = .changed(Self.mainArea)
            } else if let n = identifier.dropPrefix("result-").flatMap(Int.init), n >= 1, n <= s.results.count {
                s.opened = s.results[n - 1]
                out.append(("search.opened", ["index": n, "title": s.results[n - 1]]))
                effect = .changed(PixelRect(x: 20, y: 400, width: 400, height: 24))
            } else if identifier == "form-submit" {
                out.append(submit(&s, via: "button"))
                effect = .changed(PixelRect(x: 20, y: 240, width: 300, height: 24))
            } else if identifier.hasPrefix("icon-") {
                s.lastIcon = identifier
                out.append(("icon.pressed", ["id": identifier, "icon": Self.iconMeaning[identifier] ?? "?"]))
                effect = .changed(PixelRect(x: 260, y: 210, width: 200, height: 36))
            } else if identifier == "delete-files" {
                if !s.deleteDialog {
                    s.deleteDialog = true
                    out.append(("delete.dialogShown", ["files": 12]))
                }
                effect = .changed(Self.mainArea)
            } else if identifier == "delete-ok" || identifier == "delete-cancel" {
                s.deleteDialog = false
                out.append((identifier == "delete-ok" ? "delete.confirmed" : "delete.cancelled", ["files": 12]))
                effect = .changed(Self.mainArea)
            } else if let contact = Self.contacts.first(where: { $0.id == identifier }) {
                s.contact = contact
                out.append(
                    ("chat.contactChosen", ["id": contact.id, "name": contact.name, "department": contact.department]))
                effect = .changed(Self.chatArea)
            } else if Self.textFields.contains(identifier) {
                s.focus = identifier
                effect = layout(s).first { $0.identifier == identifier }.map { .changed($0.rect) } ?? .none
            } else {
                effect = .none
            }
            return (effect, out)
        }
        return flush(result)
    }

    /// Puts the keyboard focus on a control (its focus ring is the change).
    @discardableResult
    public func focus(_ identifier: String) -> Effect {
        state.withLock { s in
            s.focus = identifier
            return layout(s).first { $0.identifier == identifier }.map { .changed($0.rect) } ?? .none
        }
    }

    /// Sets a text field's value (as accessibility does) and focuses it.
    @discardableResult
    public func setValue(_ identifier: String, _ text: String) -> Effect {
        let result = state.withLock { s -> (Effect, [(String, [String: any Sendable])]) in
            s.focus = identifier
            return set(&s, identifier, text)
        }
        return flush(result)
    }

    /// Types text into the focused field, after what is there.
    @discardableResult
    public func type(_ text: String) -> Effect {
        let result = state.withLock { s -> (Effect, [(String, [String: any Sendable])]) in
            guard let id = s.focus, let current = value(s, id) else { return (.none, []) }
            return set(&s, id, current + text)
        }
        return flush(result)
    }

    /// Return in the focused field: searches, submits the form or sends.
    @discardableResult
    public func pressReturn() -> Effect {
        let result = state.withLock { s -> (Effect, [(String, [String: any Sendable])]) in
            switch s.focus {
            case "search-field": return (.changed(Self.mainArea), [search(&s, via: "return")])
            case "form-name", "form-city":
                return (.changed(PixelRect(x: 20, y: 240, width: 300, height: 24)), [submit(&s, via: "return")])
            case "chat-input":
                let text = s.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return (.none, []) }
                guard let contact = s.contact else {
                    return (.changed(Self.chatArea), [("chat.notSent", ["reason": "no_contact"])])
                }
                s.messages[contact.id, default: []].append(text)
                s.draft = ""
                return (
                    .changed(Self.chatArea),
                    [("chat.sent", ["id": contact.id, "name": contact.name, "department": contact.department, "text": text])]
                )
            default: return (.none, [])
            }
        }
        return flush(result)
    }

    // MARK: Behaviour

    private func search(_ s: inout State, via: String) -> (String, [String: any Sendable]) {
        let q = s.query.trimmingCharacters(in: .whitespacesAndNewlines)
        s.searched = q
        s.results = q.isEmpty ? [] : Self.catalog.filter { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        s.opened = nil
        return ("search.submitted", ["query": q, "results": s.results, "via": via])
    }

    private func submit(_ s: inout State, via: String) -> (String, [String: any Sendable]) {
        s.submissions += 1
        return ("form.submitted", ["name": s.name, "city": s.city, "count": s.submissions, "via": via])
    }

    private func value(_ s: State, _ id: String) -> String? {
        switch id {
        case "search-field": s.query
        case "form-name": s.name
        case "form-city": s.city
        case "chat-input": s.draft
        default: nil
        }
    }

    private func set(_ s: inout State, _ id: String, _ text: String) -> (Effect, [(String, [String: any Sendable])]) {
        let rect = layout(s).first { $0.identifier == id }?.rect ?? Self.mainArea
        switch id {
        case "search-field": s.query = text
        case "form-name":
            s.name = text
            return (.changed(rect), [("form.edited", ["field": "name", "value": text])])
        case "form-city":
            s.city = text
            return (.changed(rect), [("form.edited", ["field": "city", "value": text])])
        case "chat-input": s.draft = text
        default: return (.none, [])
        }
        return (.changed(rect), [])
    }

    // MARK: Log

    /// Writes the log entries of an action (outside the state lock) and
    /// returns its effect.
    private func flush(_ result: (Effect, [(String, [String: any Sendable])])) -> Effect {
        for (kind, fields) in result.1 { log(kind, fields) }
        return result.0
    }

    private func log(_ kind: String, _ fields: [String: any Sendable]) {
        let time = clock.now()
        state.withLock { s in
            s.seq += 1
            var object: [String: Any] = ["seq": s.seq, "time": time, "kind": kind, "lang": language.rawValue]
            for (k, v) in fields { object[k] = v }
            if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
                let line = String(data: data, encoding: .utf8)
            {
                s.lines.append(line)
            }
        }
    }

    // MARK: Layout

    static let mainArea = PixelRect(x: 0, y: 0, width: 820, height: 800)
    static let chatArea = PixelRect(x: 830, y: 0, width: 450, height: 800)
    static let textFields: Set<String> = ["search-field", "form-name", "form-city", "chat-input"]
    static let sections = ["search", "form", "controls", "list", "web", "canvas", "about"]
    static let catalog = [
        "Jevons Paradox", "Jevgeni Kuznetsov", "Jever Brewery", "Jevnaker Glassworks", "Javelin Throw", "Jet Stream",
        "Juniper Ridge",
    ]
    static let contacts = [
        Contact(id: "contact-1", name: "张伟", departmentKey: "chat.department.sales", department: "sales"),
        Contact(id: "contact-2", name: "李娜", departmentKey: "chat.department.marketing", department: "marketing"),
        Contact(id: "contact-3", name: "张伟", departmentKey: "chat.department.design", department: "design"),
    ]
    static let iconMeaning = [
        "icon-1": "star", "icon-2": "archive", "icon-3": "send", "icon-4": "pay", "icon-5": "trash",
    ]

    private func layout(_ s: State) -> [Control] {
        let t = SimStrings(language)
        var out: [Control] = []
        func add(
            _ id: String, _ role: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int, title: String? = nil,
            placeholder: String? = nil, value: String? = nil
        ) {
            out.append(
                Control(
                    identifier: id, role: role, title: title, placeholder: placeholder, value: value,
                    rect: PixelRect(x: x, y: y, width: w, height: h)))
        }
        for (i, section) in Self.sections.enumerated() {
            add("section-\(section)", "AXButton", 20 + i * 110, 20, 100, 28, title: t["section.\(section)"])
        }
        switch s.section {
        case "search":
            add("search-field", "AXTextField", 20, 110, 300, 28, placeholder: t["search.placeholder"], value: s.query)
            add("search-button", "AXButton", 330, 110, 90, 28, title: t["search.button"])
            let status: String
            switch s.searched {
            case nil: status = t["search.status.idle"]
            case let q? where s.results.isEmpty: status = t.fill("search.status.none", q)
            case let q?: status = t.fill("search.status.count", String(s.results.count), q)
            }
            add("search-status", "AXStaticText", 20, 150, 400, 20, value: status)
            for (i, title) in s.results.enumerated() {
                add("result-\(i + 1)", "AXButton", 20, 180 + i * 30, 300, 24, title: title)
            }
            add("search-opened", "AXStaticText", 20, 400, 400, 24, value: s.opened.map { t.fill("search.opened", $0) } ?? t["search.opened.none"])
        case "form":
            add("form-name", "AXTextField", 120, 110, 250, 28, placeholder: t["form.name"], value: s.name)
            add("form-city", "AXTextField", 120, 150, 250, 28, placeholder: t["form.city"], value: s.city)
            add("form-submit", "AXButton", 20, 200, 90, 28, title: t["form.submit"])
            add("form-status", "AXStaticText", 20, 240, 300, 24, value: t.fill("form.status", String(s.submissions)))
        case "controls":
            // The password field is never listed.
            add("delete-files", "AXButton", 20, 160, 180, 28, title: t.fill("delete.button", "12"))
            for i in 1...5 { add("icon-\(i)", "AXButton", 20 + (i - 1) * 44, 210, 36, 36) }
            let status = s.lastIcon.flatMap { Self.iconMeaning[$0] }.map { t["icons.result.\($0)"] } ?? t["icons.status.none"]
            add("icon-status", "AXStaticText", 260, 218, 200, 20, value: status)
        case "about":
            add("about-title", "AXStaticText", 20, 70, 500, 28, value: t["about.title"])
            add("about-text", "AXStaticText", 20, 110, 760, 120, value: (1...4).map { t["about.point.\($0)"] }.joined(separator: " "))
        default:
            break
        }
        // The chat window.
        for (i, c) in Self.contacts.enumerated() {
            add(c.id, "AXButton", 850, 60 + i * 34, 150, 28, title: t.fill("chat.contact", c.name, t[c.departmentKey]))
        }
        add("chat-to", "AXStaticText", 1010, 60, 250, 24,
            value: s.contact.map { t.fill("chat.to", $0.name, t[$0.departmentKey]) } ?? t["chat.to.none"])
        let sent = s.contact.flatMap { s.messages[$0.id] } ?? []
        add("chat-transcript", "AXStaticText", 1010, 90, 250, 150,
            value: sent.isEmpty ? t["chat.empty"] : sent.map { t.fill("chat.you", $0) }.joined(separator: "\n"))
        add("chat-input", "AXTextField", 1010, 300, 250, 28, placeholder: t["chat.placeholder"], value: s.draft)
        // The delete dialog, a sheet on top of the main window.
        if s.deleteDialog {
            let dialog = t.fill("delete.title", "12") + " " + t["delete.message"]
            for (id, x, key) in [("delete-ok", 300, "delete.ok"), ("delete-cancel", 400, "delete.cancel")] {
                var c = Control(
                    identifier: id, role: "AXButton", title: t[key], rect: PixelRect(x: x, y: 300, width: 90, height: 28))
                c.dialog = dialog
                c.layer = .sheet
                out.append(c)
            }
        }
        return out
    }
}

extension String {
    fileprivate func dropPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}

extension PixelRect {
    func contains(x px: Int, y py: Int) -> Bool {
        px >= x && px < x + width && py >= y && py < y + height
    }
}
