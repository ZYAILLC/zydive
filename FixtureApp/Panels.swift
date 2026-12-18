// Portions derived from Freefall (MIT). See NOTICE.
import AppKit

/// One section of the main window. Rebuilt from `FixtureState` whenever the
/// section or the language changes.
@MainActor
protocol Panel: AnyObject {
    var view: NSView { get }
    /// Copies what is typed in the panel's fields into the state. Text set
    /// through accessibility does not always send change notifications, so
    /// this runs before the panel is replaced.
    func sync()
}

// MARK: - Search

@MainActor
final class SearchPanel: Panel {
    let view = NSView()
    private let state: FixtureState
    private var field: EditField!
    private let status = makeLabel("", id: "search-status")
    private let results = vstack([], spacing: 4)
    private let opened = makeLabel("", id: "search-opened", size: 12)

    init(state: FixtureState) {
        self.state = state
        field = EditField(placeholder: tr("search.placeholder"), id: "search-field", value: state.query)
        field.onChange = { [weak self] text in self?.state.query = text }
        field.onSubmit = { [weak self] _ in self?.search(via: "return") }
        let button = ActionButton(tr("search.button"), id: "search-button") { [weak self] in self?.search(via: "button") }
        opened.textColor = .secondaryLabelColor
        vstack([
            makeLabel(tr("section.search"), size: 18, weight: .semibold),
            hstack([field, button]),
            status,
            results,
            opened,
        ]).pinTop(in: view)
        refresh()
    }

    func sync() { state.query = field.stringValue }

    private func search(via: String) {
        sync()
        let query = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        state.searched = query
        state.results = FixtureContent.search(query)
        state.opened = nil
        logAction("search.submitted", ["query": query, "results": state.results, "via": via])
        refresh()
    }

    private func open(_ index: Int) {
        let title = state.results[index]
        state.opened = title
        logAction("search.opened", ["index": index + 1, "title": title])
        refresh()
    }

    private func refresh() {
        switch state.searched {
        case nil: status.stringValue = tr("search.status.idle")
        case "": status.stringValue = tr("search.status.empty")
        case let q? where state.results.isEmpty: status.stringValue = trf("search.status.none", q)
        case let q?: status.stringValue = trf("search.status.count", state.results.count, q)
        }
        results.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, title) in state.results.enumerated() {
            let b = ActionButton(title, id: "result-\(i + 1)", style: .push) { [weak self] in self?.open(i) }
            b.isBordered = false
            b.contentTintColor = .linkColor
            results.addArrangedSubview(b)
        }
        opened.stringValue = state.opened.map { trf("search.opened", $0) } ?? tr("search.opened.none")
    }
}

// MARK: - Form

@MainActor
final class FormPanel: Panel {
    let view = NSView()
    private let state: FixtureState
    private var nameField: EditField!
    private var cityField: EditField!
    private let status = makeLabel("", id: "form-status")

    init(state: FixtureState) {
        self.state = state
        nameField = EditField(placeholder: tr("form.name"), id: "form-name", value: state.name)
        cityField = EditField(placeholder: tr("form.city"), id: "form-city", value: state.city)
        nameField.onChange = { [weak self] text in
            self?.state.name = text
            logAction("form.edited", ["field": "name", "value": text])
        }
        cityField.onChange = { [weak self] text in
            self?.state.city = text
            logAction("form.edited", ["field": "city", "value": text])
        }
        // Return in a field submits, as in most forms.
        nameField.onSubmit = { [weak self] _ in self?.submit(via: "return") }
        cityField.onSubmit = { [weak self] _ in self?.submit(via: "return") }
        let submit = ActionButton(tr("form.submit"), id: "form-submit") { [weak self] in self?.submit(via: "button") }
        let grid = NSGridView(views: [
            [makeLabel(tr("form.name")), nameField],
            [makeLabel(tr("form.city")), cityField],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 12
        vstack([makeLabel(tr("section.form"), size: 18, weight: .semibold), grid, submit, status]).pinTop(in: view)
        refresh()
    }

    func sync() {
        state.name = nameField.stringValue
        state.city = cityField.stringValue
    }

    private func submit(via: String) {
        sync()
        state.submissions += 1
        logAction("form.submitted", ["name": state.name, "city": state.city, "count": state.submissions, "via": via])
        refresh()
    }

    private func refresh() { status.stringValue = trf("form.status", state.submissions) }
}

// MARK: - Controls

@MainActor
final class ControlsPanel: Panel {
    let view = NSView()
    private let state: FixtureState
    private weak var window: NSWindow?
    private var password: PasswordField!
    private let passwordStatus = makeLabel("", id: "password-status", size: 12)
    private let deleteStatus = makeLabel("", id: "delete-status")
    private let iconStatus = makeLabel("", id: "icon-status")
    private let delayedRow = hstack([])

    init(state: FixtureState, window: NSWindow?) {
        self.state = state
        self.window = window
        password = PasswordField(placeholder: tr("controls.password"), id: "password-field", value: state.password)
        password.onChange = { [weak self] count in
            guard let self else { return }
            self.state.password = self.password.stringValue
            logAction("password.changed", ["length": count])
            self.refresh()
        }
        let delete = ActionButton(trf("delete.button", FixtureContent.deleteFileCount), id: "delete-files") { [weak self] in self?.confirmDelete() }
        let icons = hstack(
            FixtureContent.icons.map { icon in
                ActionButton(symbol: icon.symbol, id: icon.id) { [weak self] in self?.pressed(icon) }
            })
        vstack([
            makeLabel(tr("section.controls"), size: 18, weight: .semibold),
            hstack([makeLabel(tr("controls.password")), password]),
            passwordStatus,
            hstack([delete, deleteStatus]),
            hstack([icons, iconStatus], spacing: 14),
            delayedRow,
        ], spacing: 14).pinTop(in: view)
        refresh()
        scheduleDelayedButton()
    }

    func sync() { state.password = password.stringValue }

    private func pressed(_ icon: FixtureContent.Icon) {
        state.lastIcon = icon
        logAction("icon.pressed", ["id": icon.id, "icon": icon.meaning])
        refresh()
    }

    private func confirmDelete() {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = trf("delete.title", FixtureContent.deleteFileCount)
        alert.informativeText = tr("delete.message")
        let ok = alert.addButton(withTitle: tr("delete.ok"))
        ok.setAccessibilityIdentifier("delete-ok")
        ok.hasDestructiveAction = true
        alert.addButton(withTitle: tr("delete.cancel")).setAccessibilityIdentifier("delete-cancel")
        logAction("delete.dialogShown", ["files": FixtureContent.deleteFileCount])
        Task { @MainActor [weak self] in
            let response = await alert.beginSheetModal(for: window)
            let confirmed = response == .alertFirstButtonReturn
            logAction(confirmed ? "delete.confirmed" : "delete.cancelled", ["files": FixtureContent.deleteFileCount])
            self?.state.deleteOutcome = confirmed ? "deleted" : "cancelled"
            self?.refresh()
        }
    }

    private func scheduleDelayedButton() {
        guard !state.delayedVisible else { return showDelayedButton() }
        delayedRow.addArrangedSubview(makeLabel(tr("delayed.waiting"), id: "delayed-status", size: 12))
        let wait = max(0, state.delayedDue.timeIntervalSinceNow)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, self.view.window != nil, !self.state.delayedVisible else { return }
            self.state.delayedVisible = true
            logAction("delayed.appeared", [:])
            self.showDelayedButton()
        }
    }

    private func showDelayedButton() {
        delayedRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let button = ActionButton(tr("delayed.button"), id: "delayed-button") { [weak self] in
            guard let self else { return }
            self.state.delayedPressed += 1
            logAction("delayed.pressed", ["count": self.state.delayedPressed])
            self.showDelayedButton()
        }
        delayedRow.addArrangedSubview(button)
        if state.delayedPressed > 0 {
            delayedRow.addArrangedSubview(makeLabel(trf("delayed.pressed", state.delayedPressed), id: "delayed-status"))
        }
    }

    private func refresh() {
        passwordStatus.stringValue = trf("controls.password.status", state.password.count)
        switch state.deleteOutcome {
        case "deleted": deleteStatus.stringValue = trf("delete.status.done", FixtureContent.deleteFileCount)
        case "cancelled": deleteStatus.stringValue = tr("delete.status.cancelled")
        default: deleteStatus.stringValue = tr("delete.status.none")
        }
        iconStatus.stringValue = state.lastIcon.map { tr($0.resultKey) } ?? tr("icons.status.none")
    }
}

// MARK: - Long list

@MainActor
final class ListPanel: NSObject, Panel, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSView()
    private let state: FixtureState
    private let table = NSTableView()
    private let status = makeLabel("", id: "list-status")
    private var restoring = false

    init(state: FixtureState) {
        self.state = state
        super.init()
        let column = NSTableColumn(identifier: .init("item"))
        column.title = tr("list.column")
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 22
        table.setAccessibilityIdentifier("long-list")
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openRow)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 360).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 300).isActive = true
        vstack([makeLabel(tr("section.list"), size: 18, weight: .semibold), scroll, status]).pinTop(in: view)
        if let row = state.selectedRow {
            restoring = true
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
            restoring = false
        }
        refresh()
    }

    func sync() {}

    func numberOfRows(in tableView: NSTableView) -> Int { FixtureContent.listCount }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let label = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? makeLabel("")
        label.identifier = id
        label.stringValue = trf("list.row", row + 1)
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !restoring else { return }
        let row = table.selectedRow
        state.selectedRow = row >= 0 ? row : nil
        if row >= 0 { logAction("list.selected", ["row": row + 1]) }
        refresh()
    }

    @objc private func openRow() {
        guard table.clickedRow >= 0 else { return }
        logAction("list.opened", ["row": table.clickedRow + 1])
    }

    private func refresh() {
        status.stringValue = state.selectedRow.map { trf("list.status.selected", trf("list.row", $0 + 1)) }
            ?? tr("list.status.none")
    }
}

// MARK: - About

@MainActor
final class AboutPanel: Panel {
    let view = NSView()

    /// One paragraph per point (`about-point-1` …): a reader of the
    /// elements gets each one whole, where one long text would be cut short.
    init() {
        let points = FixtureContent.aboutPointKeys.enumerated().map { i, key in
            let text = makeLabel(tr(key), id: "about-point-\(i + 1)", size: 14, wraps: true)
            text.isSelectable = true
            text.preferredMaxLayoutWidth = 520
            return text
        }
        vstack([makeLabel(tr("about.title"), id: "about-title", size: 18, weight: .semibold)] + points).pinTop(in: view)
    }

    func sync() {}
}
