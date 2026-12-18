import AppCore
import AppKit
import SwiftUI

/// Shortcuts: talk, open the text box, stop. Each row records a new
/// combination; one that conflicts is refused with the reason in red under
/// the row and nothing is saved. "Restore defaults" at the bottom.
struct ShortcutsPage: View {
    let services: SettingsServices
    @Environment(L10n.self) private var l10n
    @State private var recording: ShortcutAction?

    /// The rows shown now.
    static let actions: [ShortcutAction] = [.talk, .openBox, .stop, .live]

    /// Shortcuts without a default can be taken off again.
    static func clearable(_ action: ShortcutAction) -> Bool { action == .stop || action == .live }

    var body: some View {
        let s = services.settings
        SettingsPageScaffold(title: l10n("settings.nav.shortcuts")) {
            SettingsSection(title: l10n("settings.shortcuts.section")) {
                ForEach(Self.actions, id: \.self) { action in
                    SettingsRow(
                        title: l10n(Self.titleKey(action)), detail: l10n(Self.detailKey(action)),
                        showsDivider: action != Self.actions.last
                    ) {
                        HStack(spacing: 6) {
                            ShortcutRecorder(
                                action: action, label: l10n(Self.titleKey(action)), shortcut: s.shortcut(for: action),
                                recording: $recording
                            ) { recorded in
                                s.record(recorded, for: action)
                            }
                            if Self.clearable(action), s.settings.shortcuts[action] != nil {
                                Button {
                                    s.clearShortcut(action)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(SurfaceColors.secondaryInk)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(l10n("settings.shortcuts.clear")))
                            }
                        }
                    }
                    if let conflict = s.shortcutConflicts[action] {
                        RowNote(
                            text: ShortcutText.conflict(conflict, l10n),
                            kind: conflict.blocking ? .problem : .info)
                    }
                    ForEach(s.shortcutNotices.filter { Self.concerns($0, action) }, id: \.self) { notice in
                        RowNote(text: ShortcutText.notice(notice, l10n), kind: Self.isProblem(notice) ? .problem : .info)
                    }
                }
            }
            HStack {
                Spacer()
                Button(l10n("settings.shortcuts.restore")) {
                    recording = nil
                    s.restoreDefaultShortcuts()
                }
                .buttonStyle(.zyPlain)
            }
        }
    }

    static func concerns(_ n: ShortcutNotice, _ a: ShortcutAction) -> Bool {
        switch n {
        case .talkMoved: a == .talk
        case .taken(let x, _), .failed(let x, _): x == a
        }
    }

    static func isProblem(_ n: ShortcutNotice) -> Bool {
        if case .talkMoved = n { return false }
        return true
    }

    static func titleKey(_ a: ShortcutAction) -> String {
        switch a {
        case .talk: "settings.shortcuts.talk"
        case .openBox: "settings.shortcuts.openBox"
        case .stop: "settings.shortcuts.stop"
        case .live: "settings.shortcuts.live"
        }
    }

    static func detailKey(_ a: ShortcutAction) -> String {
        switch a {
        case .talk: "settings.shortcuts.talk.detail"
        case .openBox: "settings.shortcuts.openBox.detail"
        case .stop: "settings.shortcuts.stop.detail"
        case .live: "settings.shortcuts.live.detail"
        }
    }
}

/// The recording field: shows the shortcut; click it, then press the new
/// combination. Esc on its own cancels recording.
struct ShortcutRecorder: View {
    let action: ShortcutAction
    let label: String
    let shortcut: Shortcut?
    @Binding var recording: ShortcutAction?
    let record: (Shortcut) -> Void
    @Environment(L10n.self) private var l10n
    @State private var monitor: Any?

    private var isRecording: Bool { recording == action }

    var body: some View {
        Button {
            if isRecording { recording = nil } else { recording = action }
        } label: {
            Text(isRecording ? l10n("settings.shortcuts.recording") : shortcut.map { ShortcutText.display($0, l10n) } ?? l10n("settings.shortcuts.none"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isRecording ? SurfaceColors.softInk : SurfaceColors.ink)
                .lineLimit(1)
                .frame(minWidth: 120)
                .padding(.horizontal, 12)
                .frame(minHeight: ZyMetrics.buttonHeight)
                .background(
                    isRecording ? SurfaceColors.soft : SurfaceColors.field,
                    in: RoundedRectangle(cornerRadius: ZyMetrics.buttonCornerRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ZyMetrics.buttonCornerRadius, style: .continuous)
                        .strokeBorder(isRecording ? SurfaceColors.accent : SurfaceColors.line))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(shortcut.map { ShortcutText.display($0, l10n) } ?? l10n("settings.shortcuts.none")))
        .accessibilityHint(Text(l10n("settings.shortcuts.recordHint")))
        .onChange(of: isRecording) { _, now in
            if now { startMonitor() } else { stopMonitor() }
        }
        .onDisappear { stopMonitor() }
    }

    private func startMonitor() {
        stopMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = Shortcut.modifiers(fromFlags: UInt64(event.modifierFlags.rawValue))
            if event.keyCode == Shortcut.escapeKeyCode, mods.isEmpty {
                recording = nil
                return nil
            }
            record(Shortcut(keyCode: event.keyCode, modifiers: mods))
            recording = nil
            return nil
        }
    }

    private func stopMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// Shortcut texts: the combination, conflicts and notices.
@MainActor
enum ShortcutText {
    static func display(_ s: Shortcut, _ l10n: L10n) -> String {
        s.display { key in
            switch key {
            case .named: l10n(key.l10nKey ?? "")
            case .character(let c): c
            case .code(let code): l10n("settings.shortcuts.key.code", Int(code))
            }
        }
    }

    static func conflict(_ c: ShortcutConflict, _ l10n: L10n) -> String {
        l10n(c.l10nKey)
    }

    static func notice(_ n: ShortcutNotice, _ l10n: L10n) -> String {
        let shown = n.shortcuts.map { display($0, l10n) }
        switch shown.count {
        case 2: return l10n(n.l10nKey, shown[0], shown[1])
        case 1: return l10n(n.l10nKey, shown[0])
        default: return l10n(n.l10nKey)
        }
    }

    /// Keys the package builds (`ShortcutConflict.l10nKey`,
    /// `ShortcutNotice.l10nKey`, `ShortcutKeyName.l10nKey`), spelled out so
    /// the string check sees them in the app's sources.
    static let builtByThePackage = [
        "settings.shortcuts.conflict.escape", "settings.shortcuts.conflict.needsModifier",
        "settings.shortcuts.conflict.ownShortcut.talk", "settings.shortcuts.conflict.ownShortcut.openBox",
        "settings.shortcuts.conflict.ownShortcut.stop", "settings.shortcuts.conflict.ownShortcut.live",
        "settings.shortcuts.conflict.system.spotlight", "settings.shortcuts.conflict.system.finderSearch",
        "settings.shortcuts.conflict.system.emojiAndSymbols", "settings.shortcuts.conflict.system.appSwitcher",
        "settings.shortcuts.conflict.system.windowSwitcher", "settings.shortcuts.conflict.system.quit",
        "settings.shortcuts.conflict.system.logOut", "settings.shortcuts.conflict.system.lockScreen",
        "settings.shortcuts.conflict.system.forceQuit", "settings.shortcuts.conflict.system.closeWindow",
        "settings.shortcuts.conflict.system.hide", "settings.shortcuts.conflict.system.hideOthers",
        "settings.shortcuts.conflict.system.minimize", "settings.shortcuts.conflict.system.settings",
        "settings.shortcuts.conflict.system.fullScreen", "settings.shortcuts.conflict.system.copy",
        "settings.shortcuts.conflict.system.paste", "settings.shortcuts.conflict.system.cut",
        "settings.shortcuts.conflict.system.undo", "settings.shortcuts.conflict.system.redo",
        "settings.shortcuts.conflict.system.selectAll", "settings.shortcuts.conflict.system.save",
        "settings.shortcuts.conflict.system.print", "settings.shortcuts.conflict.system.new",
        "settings.shortcuts.conflict.system.open", "settings.shortcuts.conflict.system.find",
        "settings.shortcuts.conflict.system.newTab", "settings.shortcuts.conflict.system.screenshot",
        "settings.shortcuts.conflict.system.help", "settings.shortcuts.conflict.system.missionControl",
        "settings.shortcuts.conflict.system.appExpose", "settings.shortcuts.conflict.system.switchSpaces",
        "settings.shortcuts.conflict.system.previousInputSource", "settings.shortcuts.conflict.system.nextInputSource",
        "settings.shortcuts.notice.talkMoved",
        "settings.shortcuts.notice.taken.talk", "settings.shortcuts.notice.taken.openBox",
        "settings.shortcuts.notice.taken.stop", "settings.shortcuts.notice.taken.live",
        "settings.shortcuts.notice.failed.talk", "settings.shortcuts.notice.failed.openBox",
        "settings.shortcuts.notice.failed.stop", "settings.shortcuts.notice.failed.live",
        "settings.shortcuts.key.space", "settings.shortcuts.key.return", "settings.shortcuts.key.tab",
        "settings.shortcuts.key.delete", "settings.shortcuts.key.escape", "settings.shortcuts.key.forwardDelete",
        "settings.shortcuts.key.home", "settings.shortcuts.key.end", "settings.shortcuts.key.pageUp",
        "settings.shortcuts.key.pageDown", "settings.shortcuts.key.left", "settings.shortcuts.key.right",
        "settings.shortcuts.key.down", "settings.shortcuts.key.up",
    ]
}
