// Portions derived from Freefall (MIT). See NOTICE.
import AppKit

/// Shared setup for the fixture's windows: an identifier for logs and
/// accessibility, every Space, and a `window.moved` entry after each move.
@MainActor
class FixtureWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let name: String
    let state: FixtureState

    init(name: String, size: CGSize, state: FixtureState) {
        self.name = name
        self.state = state
        window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false)
        super.init()
        window.identifier = NSUserInterfaceItemIdentifier(name)
        window.setAccessibilityIdentifier("window-\(name)")
        window.isReleasedWhenClosed = false
        // On every Space (also next to full-screen apps), so tests do not
        // depend on which Space is active.
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self
    }

    /// Top-left corner in global coordinates (origin at the top left of the main display).
    var topLeft: [Double] {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return [window.frame.minX, height - window.frame.maxY]
    }

    func windowDidMove(_ notification: Notification) {
        logAction("window.moved", ["window": name, "topLeft": topLeft])
    }

    /// Rebuilds the content in the current language.
    func rebuild() {}

    /// Copies typed text into the state before a rebuild.
    func sync() {}
}

// MARK: - Main window

@MainActor
final class MainWindow: FixtureWindow {
    private var panel: (any Panel)?
    private let web = WebPanel()
    /// Called when a language button is pressed.
    var onLanguage: (FixtureLanguage) -> Void = { _ in }

    init(state: FixtureState) {
        super.init(name: "main", size: CGSize(width: 640, height: 560), state: state)
    }

    override func rebuild() {
        window.title = tr("window.main")
        let root = NSView()
        let tabs = hstack(
            Section.allCases.map { section in
                let b = ActionButton(tr(section.titleKey), id: section.buttonID, style: .push) { [weak self] in
                    self?.show(section)
                }
                b.bezelColor = section == state.section ? .controlAccentColor : nil
                return b
            }, spacing: 4)
        let languages = hstack(
            FixtureLanguage.allCases.map { language in
                let b = ActionButton(radio: tr("language.\(language.rawValue)"), id: "language-\(language.code)") {
                    [weak self] in self?.onLanguage(language)
                }
                b.state = language == FixtureStrings.shared.language ? .on : .off
                return b
            }, spacing: 10)
        let top = hstack([tabs, NSView(), languages])
        top.distribution = .fill
        let content = NSView()
        let stack = vstack([top, content], spacing: 0)
        stack.alignment = .width
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 0, right: 12)
        stack.pin(in: root)
        content.setContentHuggingPriority(.defaultLow, for: .vertical)
        window.contentView = root
        install(in: content)
    }

    override func sync() { panel?.sync() }

    /// Opens `section`. Opening the controls starts the 2-second wait for
    /// the delayed button again.
    func show(_ section: Section) {
        panel?.sync()
        state.section = section
        if section == .controls {
            state.delayedVisible = false
            state.delayedDue = Date().addingTimeInterval(2)
        }
        logAction("section.opened", ["section": section.rawValue])
        rebuild()
    }

    private func install(in container: NSView) {
        let next: any Panel
        switch state.section {
        case .search: next = SearchPanel(state: state)
        case .form: next = FormPanel(state: state)
        case .controls: next = ControlsPanel(state: state, window: window)
        case .list: next = ListPanel(state: state)
        case .web:
            web.attach()
            web.applyLanguage()
            next = web
        case .canvas: next = CanvasPanel(state: state)
        case .about: next = AboutPanel()
        }
        next.view.pin(in: container)
        panel = next
    }
}

// MARK: - Chat window

/// A messenger: pick a contact, type, press Return to send. There is no
/// send button; Return is the only way to send.
@MainActor
final class ChatWindow: FixtureWindow {
    private var field: EditField?

    init(state: FixtureState) {
        super.init(name: "chat", size: CGSize(width: 440, height: 400), state: state)
    }

    override func rebuild() {
        window.title = tr("window.chat")
        let contacts = vstack(
            FixtureContent.contacts.map { contact in
                let title = trf("chat.contact", contact.name, tr(contact.departmentKey))
                let b = ActionButton(title, id: contact.id, style: .push) { [weak self] in self?.choose(contact) }
                b.bezelColor = contact.id == state.contact?.id ? .controlAccentColor : nil
                return b
            }, spacing: 6)
        let header = makeLabel(
            state.contact.map { trf("chat.to", $0.name, tr($0.departmentKey)) } ?? tr("chat.to.none"), id: "chat-to",
            weight: .semibold)
        let sent = state.contact.flatMap { state.messages[$0.id] } ?? []
        let transcript = makeLabel(
            sent.isEmpty ? tr("chat.empty") : sent.map { trf("chat.you", $0) }.joined(separator: "\n"),
            id: "chat-transcript", wraps: true)
        transcript.preferredMaxLayoutWidth = 250
        let input = EditField(placeholder: tr("chat.placeholder"), id: "chat-input", value: state.draft, width: 250)
        input.onChange = { [weak self] text in self?.state.draft = text }
        input.onSubmit = { [weak self] text in self?.send(text) }
        field = input
        let notice = makeLabel(state.chatNotice.map(tr) ?? tr("chat.hint"), id: "chat-notice", size: 11)
        notice.textColor = .secondaryLabelColor
        let conversation = vstack([header, transcript, NSView(), input, notice])
        conversation.setHuggingPriority(.defaultLow, for: .vertical)
        let root = NSView()
        let split = hstack([contacts, conversation], spacing: 16)
        split.alignment = .top
        split.pin(in: root, inset: 16)
        window.contentView = root
    }

    override func sync() {
        if let field { state.draft = field.stringValue }
    }

    private func choose(_ contact: FixtureContent.Contact) {
        sync()
        state.contact = contact
        state.chatNotice = nil
        logAction("chat.contactChosen", ["id": contact.id, "name": contact.name, "department": contact.department])
        rebuild()
    }

    private func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let contact = state.contact else {
            state.chatNotice = "chat.needContact"
            logAction("chat.notSent", ["reason": "no_contact"])
            sync()
            return rebuild()
        }
        state.messages[contact.id, default: []].append(text)
        state.draft = ""
        state.chatNotice = nil
        logAction(
            "chat.sent", ["id": contact.id, "name": contact.name, "department": contact.department, "text": text])
        rebuild()
        window.makeFirstResponder(field)
    }
}

// MARK: - Movable window

/// A small window to drag around; its button moves with it.
@MainActor
final class MovableWindow: FixtureWindow {
    init(state: FixtureState) {
        super.init(name: "movable", size: CGSize(width: 260, height: 110), state: state)
    }

    override func rebuild() {
        window.title = tr("window.movable")
        let count = makeLabel(trf("movable.count", state.pings), id: "movable-count")
        let ping = ActionButton(tr("movable.ping"), id: "movable-ping") { [weak self] in
            guard let self else { return }
            self.state.pings += 1
            logAction("movable.pinged", ["count": self.state.pings, "topLeft": self.topLeft])
            self.rebuild()
        }
        let root = NSView()
        vstack([ping, count]).pinTop(in: root, inset: 16)
        window.contentView = root
    }
}
