import AppCore
import SwiftUI

/// The History window: the searchable list grouped by day on the left, the
/// selected task's timeline on the right. Follows the interface language
/// and the light or dark appearance.
struct HistoryView: View {
    let browser: HistoryBrowser
    /// The current time; fixed for pictures.
    var now: () -> Date = Date.init
    @Environment(L10n.self) private var l10n
    @State private var naming: HistoryRecord?
    @State private var confirmingClear = false

    static let sidebarWidth: CGFloat = 330

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(SurfaceColors.line).frame(width: 1)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(SurfaceColors.background)
        .frame(minWidth: 860, minHeight: 560)
        .sheet(item: $naming) { record in
            RoutineSheet(browser: browser, record: record) { naming = nil }
                .interfaceLanguage(l10n)
        }
        .alert(l10n("history.clear.title"), isPresented: $confirmingClear) {
            Button(l10n("history.clear.confirm"), role: .destructive) { browser.deleteAll() }
            Button(l10n("history.cancel"), role: .cancel) {}
        } message: {
            Text(l10n("history.clear.message"))
        }
    }

    // MARK: - List

    private var sidebar: some View {
        let calendar = Calendar.current
        let groups = browser.groups(now: now(), calendar: calendar)
        let selected = browser.selected?.id
        return VStack(alignment: .leading, spacing: 0) {
            SearchField(text: Binding(get: { browser.query }, set: { browser.query = $0 }))
                .padding(.horizontal, 2)
                .padding(.bottom, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        Text(HistoryStrings.day(group.day, l10n))
                            .font(ZyFont.caption.weight(.semibold))
                            .foregroundStyle(SurfaceColors.secondaryInk)
                            .padding(.horizontal, 14)
                            .padding(.top, index == 0 ? 4 : 12)
                            .padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.records) { record in
                            ListRow(record: record, selected: record.id == selected) { browser.select(record.id) }
                                .contextMenu {
                                    Button(l10n("history.action.delete"), role: .destructive) { browser.delete(record.id) }
                                }
                        }
                    }
                    if groups.isEmpty, !browser.query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text(l10n("history.search.none", browser.query))
                            .font(ZyFont.caption)
                            .foregroundStyle(SurfaceColors.secondaryInk)
                            .padding(14)
                    }
                }
            }
            .scrollIndicators(.automatic)
            .accessibilityLabel(Text(l10n("history.list.label")))
            if !browser.store.records.isEmpty {
                Button(l10n("history.action.clear")) { confirmingClear = true }
                    .buttonStyle(.zyPlain)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 2)
            }
        }
        .padding(.top, 50)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(width: Self.sidebarWidth - 1)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(SurfaceColors.sidebar)
    }

    // MARK: - Detail

    @ViewBuilder private var detail: some View {
        if let record = browser.selected {
            RecordDetail(browser: browser, record: record, now: now()) { naming = record }
                .id(record.id)
        } else {
            EmptyDetail(off: !browser.store.isRecording, saveFailed: browser.store.saveFailed)
        }
    }
}

/// The search field of the list.
private struct SearchField: View {
    @Binding var text: String
    @Environment(L10n.self) private var l10n

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(SurfaceColors.secondaryInk)
                .accessibilityHidden(true)
            TextField(l10n("history.search.placeholder"), text: $text)
                .textFieldStyle(.plain)
                .font(ZyFont.body)
                .foregroundStyle(SurfaceColors.ink)
                .accessibilityLabel(Text(l10n("history.search.label")))
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(SurfaceColors.card, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(HistoryColors.fieldBorder))
    }
}

/// One task in the list: the request, its apps and how it ended.
private struct ListRow: View {
    let record: HistoryRecord
    let selected: Bool
    let select: () -> Void
    @Environment(L10n.self) private var l10n

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 0) {
                Text(record.request)
                    .font(ZyFont.bodyEmphasized)
                    .foregroundStyle(SurfaceColors.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(alignment: .firstTextBaseline) {
                    Text(HistoryStrings.apps(record, l10n))
                        .lineLimit(1)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                    Spacer(minLength: 8)
                    Text(l10n(HistoryStrings.status(record.result.status)))
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .foregroundStyle(HistoryStrings.statusColor(record.result.status))
                }
                .font(ZyFont.caption)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selected { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(SurfaceColors.soft) }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// The selected task: heading, actions, what the user said, the timeline.
private struct RecordDetail: View {
    let browser: HistoryBrowser
    let record: HistoryRecord
    let now: Date
    let saveAsRoutine: () -> Void
    @Environment(L10n.self) private var l10n

    var body: some View {
        let blocked = browser.runAgainBlocked(record)
        let routine = browser.routines.routine(from: record.id)
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(HistoryStrings.title(record))
                        .font(ZyFont.pageTitle)
                        .foregroundStyle(SurfaceColors.ink)
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                    Text(HistoryStrings.meta(record, now: now, calendar: .current, l10n))
                        .font(ZyFont.body)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Button {
                        browser.delete(record.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.zyPlain)
                    .help(l10n("history.action.delete"))
                    .accessibilityLabel(Text(l10n("history.action.delete")))
                    Button(l10n(routine == nil ? "history.action.saveRoutine" : "history.action.renameRoutine")) {
                        saveAsRoutine()
                    }
                    .buttonStyle(.zyPlain)
                    .disabled(blocked == .redacted)
                    Button(l10n("history.action.runAgain")) { browser.runAgain(record.id) }
                        .buttonStyle(.zyPrimary)
                        .disabled(blocked != nil)
                }
                .fixedSize()
            }
            if let note = notes(blocked: blocked, routine: routine) {
                Text(note)
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.warn)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(SurfaceColors.warnBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            Text(said)
                .font(ZyFont.body)
                .textSelection(.enabled)
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SurfaceColors.sidebar, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            ScrollView {
                Timeline(record: record)
                    .padding(.trailing, 4)
            }
            .accessibilityLabel(Text(l10n("history.timeline.label")))
            Text(l10n("history.footer"))
                .font(ZyFont.caption)
                .foregroundStyle(SurfaceColors.secondaryInk)
        }
        .padding(.horizontal, 34)
        .padding(.vertical, 26)
    }

    /// "You said: " in the secondary colour, then the request.
    private var said: AttributedString {
        var label = AttributedString(l10n("history.youSaid"))
        label.foregroundColor = SurfaceColors.secondaryInk
        var request = AttributedString(record.request)
        request.foregroundColor = SurfaceColors.ink
        return label + request
    }

    /// Why "Run again" is off, who asked for the task, a saved routine.
    private func notes(blocked: HistoryBrowser.RunAgainBlock?, routine: Routine?) -> String? {
        var lines: [String] = []
        if let origin = HistoryStrings.originNote(record.origin, l10n) { lines.append(origin) }
        switch blocked {
        case .redacted?: lines.append(l10n("history.note.redacted"))
        case .taskRunning?: lines.append(l10n("history.note.busy"))
        case nil: break
        }
        if let routine { lines.append(l10n("history.routine.saved", routine.name)) }
        if browser.store.saveFailed { lines.append(l10n("history.note.saveFailed")) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// The steps and confirmations of a task, then its result.
private struct Timeline: View {
    let record: HistoryRecord
    @Environment(L10n.self) private var l10n

    var body: some View {
        let entries = record.timeline
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                TimelineRow(content: content(entry), last: index == entries.count - 1 && !showsResult)
            }
            if showsResult {
                TimelineRow(content: result, last: true)
            }
        }
    }

    private var showsResult: Bool {
        record.result.summary != nil || record.result.status != .done || record.timeline.isEmpty
    }

    private var result: TimelineRow.Content {
        let r = record.result
        let failure = r.status == .failed ? l10n(IslandText.failureKey(r.failure)) : nil
        return TimelineRow.Content(
            badge: r.status == .done ? .done : r.status == .failed ? .failed : .muted,
            title: l10n(HistoryStrings.status(r.status)),
            detail: [failure, r.summary].compactMap { $0 }.joined(separator: "\n"), time: nil)
    }

    private func content(_ entry: HistoryEntry) -> TimelineRow.Content {
        switch entry {
        case .confirmation(let c):
            return TimelineRow.Content(
                badge: c.answer == .allowed ? .confirm : .muted, title: l10n(HistoryStrings.confirmation(c)),
                detail: HistoryStrings.confirmationDetail(c, l10n), time: nil)
        case .step(let s):
            var detail: [String] = []
            if let status = HistoryStrings.stepStatus(s.status) { detail.append(l10n(status)) }
            if s.secure { detail.append(l10n("history.step.passwordNotKept")) }
            if s.count > 1 { detail.append(l10n("history.step.times", s.count)) }
            if let app = s.app { detail.append(app) }
            let badge: TimelineRow.Badge =
                switch s.status {
                case .done: .done
                case .failed: .failed
                case .confirming: .confirm
                default: .muted
                }
            return TimelineRow.Content(
                badge: badge, title: IslandText.string(s.title.localized, l10n),
                detail: detail.isEmpty ? nil : detail.joined(separator: l10n("history.meta.joiner")),
                time: s.durationMs.map { HistoryStrings.stepTime($0, l10n) })
        }
    }
}

/// One timeline row: a badge on the line, the title and detail, the time.
private struct TimelineRow: View {
    enum Badge { case done, failed, confirm, muted }

    struct Content {
        let badge: Badge
        let title: String
        let detail: String?
        let time: String?
    }

    let content: Content
    let last: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                Circle()
                    .fill(color)
                    .frame(width: 24, height: 24)
                    .overlay {
                        Image(systemName: symbol)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(SurfaceColors.onAccent)
                    }
                    .accessibilityHidden(true)
                if !last {
                    Rectangle().fill(SurfaceColors.line).frame(width: 2).frame(maxHeight: .infinity)
                }
            }
            .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(content.title)
                    .font(ZyFont.bodyEmphasized)
                    .foregroundStyle(SurfaceColors.ink)
                if let detail = content.detail, !detail.isEmpty {
                    Text(detail)
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                }
            }
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let time = content.time {
                Text(time)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(SurfaceColors.secondaryInk)
                    .frame(height: 24)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch content.badge {
        case .done: SurfaceColors.accent
        case .failed: HistoryColors.failed
        case .confirm: HistoryColors.confirmBadge
        case .muted: HistoryColors.mutedBadge
        }
    }

    private var symbol: String {
        switch content.badge {
        case .done: "checkmark"
        case .failed: "xmark"
        case .confirm: "shield"
        case .muted: "minus"
        }
    }
}

/// Nothing selected: no history yet, or History is off.
private struct EmptyDetail: View {
    let off: Bool
    let saveFailed: Bool
    @Environment(L10n.self) private var l10n

    var body: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(SurfaceColors.secondaryInk)
                .accessibilityHidden(true)
            Text(l10n(off ? "history.empty.offTitle" : "history.empty.title"))
                .font(ZyFont.sectionTitle)
                .foregroundStyle(SurfaceColors.ink)
            Text(l10n(off ? "history.empty.offDetail" : "history.empty.detail"))
                .font(ZyFont.body)
                .foregroundStyle(SurfaceColors.secondaryInk)
                .multilineTextAlignment(.center)
            if saveFailed {
                Text(l10n("history.note.saveFailed"))
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.warn)
            }
            Spacer()
            Text(l10n("history.footer"))
                .font(ZyFont.caption)
                .foregroundStyle(SurfaceColors.secondaryInk)
        }
        .padding(.horizontal, 34)
        .padding(.vertical, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// "Save as routine": the name to save the task under.
struct RoutineSheet: View {
    let browser: HistoryBrowser
    let record: HistoryRecord
    let close: () -> Void
    @Environment(L10n.self) private var l10n
    @State private var name = ""
    @State private var error: RoutineError?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l10n("history.action.saveRoutine"))
                .font(ZyFont.sectionTitle)
                .foregroundStyle(SurfaceColors.ink)
                .accessibilityAddTraits(.isHeader)
            Text(l10n("history.routine.detail"))
                .font(ZyFont.caption)
                .foregroundStyle(SurfaceColors.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Text(l10n("history.routine.name"))
                    .font(ZyFont.bodyEmphasized)
                    .foregroundStyle(SurfaceColors.ink)
                TextField(l10n("history.routine.name"), text: $name)
                    .textFieldStyle(.plain)
                    .font(ZyFont.body)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(SurfaceColors.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(HistoryColors.fieldBorder))
                    .onSubmit(save)
                if let error {
                    Text(l10n(Self.errorKey(error)))
                        .font(ZyFont.caption)
                        .foregroundStyle(HistoryColors.failed)
                }
            }
            HStack {
                Spacer()
                Button(l10n("history.cancel"), action: close)
                    .buttonStyle(.zyPlain)
                    .keyboardShortcut(.cancelAction)
                Button(l10n("history.routine.save"), action: save)
                    .buttonStyle(.zyPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
        .background(SurfaceColors.background)
        .onAppear {
            name = browser.routines.routine(from: record.id)?.name ?? Routine.suggestedName(for: record)
        }
    }

    private func save() {
        do {
            try browser.saveRoutine(record.id, name: name)
            close()
        } catch {
            self.error = error
        }
    }

    static func errorKey(_ error: RoutineError) -> String {
        switch error {
        case .emptyName: "history.routine.error.empty"
        case .duplicateName: "history.routine.error.duplicate"
        case .redacted: "history.note.redacted"
        case .fromOtherTool: "history.routine.error.otherTool"
        case .notFound, .saveFailed: "history.routine.error.save"
        }
    }
}
