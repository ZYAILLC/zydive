import AppCore
import AppKit
import SwiftUI

/// General: custom instructions and memory. Both reach the model as
/// context only; neither can turn off a safety question, and the page says so.
struct PersonalGeneralSections: View {
    let services: SettingsServices
    @Environment(L10n.self) private var l10n
    @State private var confirmingClear = false

    var body: some View {
        let s = services.settings
        let p = services.personal
        let instructions = s.settings.customInstructions
        SettingsSection(title: l10n("settings.general.instructions")) {
            VStack(alignment: .leading, spacing: 8) {
                Text(l10n("settings.general.instructions.detail"))
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(
                    text: Binding(
                        get: { instructions },
                        set: { new in s.setCustomInstructions(new) })
                )
                .font(ZyFont.body)
                .foregroundStyle(SurfaceColors.ink)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
                .frame(height: 112)
                .background(SurfaceColors.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(SurfaceColors.line))
                .overlay(alignment: .topLeading) {
                    if instructions.isEmpty {
                        Text(l10n("settings.general.instructions.placeholder"))
                            .font(ZyFont.body)
                            .foregroundStyle(SurfaceColors.secondaryInk)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(Text(l10n("settings.general.instructions")))
                HStack {
                    Spacer()
                    Text(l10n("settings.general.instructions.count", instructions.count, AppSettings.customInstructionsLimit))
                        .font(ZyFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(SurfaceColors.secondaryInk)
                }
            }
            .padding(.top, 10)
        }
        SettingsSection(title: l10n("settings.general.memory")) {
            SettingsRow(title: l10n("settings.general.memory.row"), detail: l10n("settings.general.memory.detail")) {
                SettingsSwitch(title: l10n("settings.general.memory.row"), isOn: s.settings.memoryEnabled) { on in
                    s.setMemoryEnabled(on)
                }
            }
            if let problem = p.problem(in: .memory) {
                RowNote(text: PersonalProblemText.text(problem, l10n: l10n), kind: .problem).padding(.top, 8)
            }
            if p.memoryEntries.isEmpty {
                RowNote(text: l10n("settings.general.memory.empty")).padding(.top, 10)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(p.memoryEntries) { entry in
                        MemoryRow(entry: entry) { p.forget(entry.id) }
                    }
                }
                HStack {
                    Spacer()
                    Button(l10n("settings.general.memory.clear")) { confirmingClear = true }
                        .buttonStyle(.zyPlain)
                }
                .padding(.top, 10)
            }
        }
        .confirmationDialog(
            l10n("settings.general.memory.clear.title"), isPresented: $confirmingClear, titleVisibility: .visible
        ) {
            Button(l10n("settings.general.memory.clear.confirm"), role: .destructive) { p.clearMemory() }
            Button(l10n("settings.common.cancel"), role: .cancel) {}
        } message: {
            Text(l10n("settings.general.memory.clear.message"))
        }
        SettingsSection(title: l10n("settings.general.history")) {
            SettingsRow(
                title: l10n("settings.general.history.keep"), detail: l10n("settings.general.history.keep.detail"),
                showsDivider: false
            ) {
                PopUpChoice(
                    label: l10n("settings.general.history.keep"),
                    options: HistoryRetention.allCases.map { .init(value: $0, title: l10n(Self.retentionKey($0))) },
                    selection: s.settings.historyRetention, choose: { s.setHistoryRetention($0) })
            }
        }
    }
}

extension PersonalGeneralSections {
    static func retentionKey(_ r: HistoryRetention) -> String {
        switch r {
        case .days7: "settings.general.history.days7"
        case .days30: "settings.general.history.days30"
        case .forever: "settings.general.history.forever"
        case .off: "settings.general.history.off"
        }
    }
}

/// One remembered item: what kind it is, its text and a delete button.
private struct MemoryRow: View {
    let entry: MemoryEntry
    let forget: () -> Void
    @Environment(L10n.self) private var l10n

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Chip(text: l10n(entry.kind == .preference ? "settings.general.memory.preference" : "settings.general.memory.request"))
                .frame(minWidth: 64, alignment: .leading)
            Text(entry.text)
                .font(ZyFont.body)
                .foregroundStyle(SurfaceColors.ink)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            Button(action: forget) {
                Image(systemName: "trash")
                    .font(.system(size: 13))
                    .foregroundStyle(SurfaceColors.secondaryInk)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(l10n("settings.general.memory.forget", entry.text)))
            .help(l10n("settings.general.memory.forget.help"))
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Rectangle().fill(SurfaceColors.line).frame(height: 1) }
    }
}

/// Voice: the user's common words, given to the speech recognizer first.
struct CommonWordsSection: View {
    let services: SettingsServices
    @Environment(L10n.self) private var l10n
    @State private var typed = ""

    var body: some View {
        let p = services.personal
        SettingsSection(title: l10n("settings.voice.words")) {
            VStack(alignment: .leading, spacing: 10) {
                Text(l10n("settings.voice.words.detail"))
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    TextField(l10n("settings.voice.words.placeholder"), text: $typed)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                        .accessibilityLabel(Text(l10n("settings.voice.words.placeholder")))
                    Button(l10n("settings.voice.words.add"), action: add)
                        .buttonStyle(.zyPlain)
                        .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let problem = p.problem(in: .commonWords) {
                    RowNote(text: PersonalProblemText.text(problem, l10n: l10n), kind: .problem)
                }
                if p.words.isEmpty {
                    RowNote(text: l10n("settings.voice.words.empty"))
                } else {
                    WrapLayout(spacing: 6) {
                        ForEach(p.words, id: \.self) { word in
                            WordChip(word: word) { p.removeWord(word) }
                        }
                    }
                }
                Text(l10n("settings.voice.words.limit", CommonWordsStore.maxWords))
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.secondaryInk)
            }
            .padding(.top, 10)
        }
    }

    private func add() {
        if services.personal.addWords(typed) { typed = "" }
    }
}

/// A common word with a button that removes it.
private struct WordChip: View {
    let word: String
    let remove: () -> Void
    @Environment(L10n.self) private var l10n

    var body: some View {
        HStack(spacing: 4) {
            Text(word)
                .font(ZyFont.chip)
                .lineLimit(1)
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(l10n("settings.voice.words.remove", word)))
        }
        .foregroundStyle(SurfaceColors.softInk)
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 3)
        .background(SurfaceColors.soft, in: RoundedRectangle(cornerRadius: ZyMetrics.chipCornerRadius, style: .continuous))
    }
}

/// Lays its views out in rows, starting a new row when one is full.
struct WrapLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(subviews, width: width)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let used = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            for (index, x) in row.items {
                subviews[index].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: .unspecified)
            }
        }
    }

    private struct Row {
        var items: [(Int, CGFloat)] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if !row.items.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row(y: row.y + row.height + spacing)
            }
            let x = row.items.isEmpty ? 0 : row.width + spacing
            row.items.append((index, x))
            row.width = x + size.width
            row.height = max(row.height, size.height)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

/// What a refused change to memory, notes or words says.
enum PersonalProblemText {
    @MainActor
    static func text(_ error: PersonalDataError, l10n: L10n) -> String {
        switch error {
        case .empty: l10n("settings.personal.problem.empty")
        case .tooLong(let limit): l10n("settings.personal.problem.tooLong", limit)
        case .full(let limit): l10n("settings.personal.problem.full", limit)
        case .duplicate: l10n("settings.personal.problem.duplicate")
        case .unreadable: l10n("settings.personal.problem.unreadable")
        case .storage: l10n("settings.personal.problem.storage")
        }
    }
}
