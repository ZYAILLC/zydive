import AgentHost
import AppCore
import AppKit
import SwiftUI

/// Safety and privacy, last section: other AI tools. Off by default;
/// turning it on first says what the tools can do and where what they see
/// goes. Once on: the entry to paste into a tool, access tokens (each shown
/// once when made) and the tools connected now.
struct OtherToolsSection: View {
    let services: SettingsServices
    @Environment(L10n.self) private var l10n
    @State private var onNotice: [LocalizedText]?
    @State private var naming = false
    @State private var name = ""
    @State private var revoking: AccessTokenInfo?

    var body: some View {
        let s = services.settings
        SettingsSection(title: l10n("settings.safety.otherTools")) {
            SettingsRow(
                title: l10n("settings.safety.otherTools.row", Brand.appName),
                detail: l10n("settings.safety.otherTools.detail", Brand.appName),
                showsDivider: s.settings.otherAIToolsEnabled
            ) {
                SettingsSwitch(title: l10n("settings.safety.otherTools.row", Brand.appName), isOn: s.settings.otherAIToolsEnabled) {
                    on in
                    if case .needsConfirmation(let lines) = s.setOtherAIToolsEnabled(on) { onNotice = lines }
                }
            }
            if let tools = services.otherTools {
                if let problem = tools.problem {
                    RowNote(text: l10n(Self.problemKey(problem)), kind: .problem).padding(.top, 8)
                }
                if s.settings.otherAIToolsEnabled {
                    enabledRows(tools)
                }
            }
        }
        .task { await services.otherTools?.refresh() }
        .sheet(isPresented: Binding(get: { onNotice != nil }, set: { if !$0 { onNotice = nil } })) {
            NoticeSheet(
                lines: onNotice ?? [], keep: l10n("settings.safety.otherTools.onNotice.keepOff"),
                change: l10n("settings.safety.otherTools.onNotice.turnOn")
            ) { confirmed in
                if confirmed { s.confirmOtherAIToolsOn() }
                onNotice = nil
            }
            .environment(l10n)
        }
        .sheet(isPresented: $naming) {
            if let tools = services.otherTools {
                NewTokenSheet(tools: tools, name: $name) {
                    naming = false
                    name = ""
                }
                .environment(l10n)
            }
        }
        .confirmationDialog(
            l10n("settings.safety.otherTools.revoke.title", revoking?.label ?? ""),
            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), titleVisibility: .visible
        ) {
            Button(l10n("settings.safety.otherTools.revoke"), role: .destructive) {
                if let id = revoking?.id, let tools = services.otherTools { Task { await tools.revoke(id) } }
                revoking = nil
            }
            Button(l10n("settings.common.cancel"), role: .cancel) { revoking = nil }
        } message: {
            Text(l10n("settings.safety.otherTools.revoke.detail"))
        }
    }

    @ViewBuilder private func enabledRows(_ tools: OtherToolsModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(l10n("settings.safety.otherTools.setup"))
                .font(ZyFont.caption)
                .foregroundStyle(SurfaceColors.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            ConfigurationBox(text: tools.configuration())
        }
        .padding(.vertical, 10)
        Text(l10n("settings.safety.otherTools.tokens"))
            .font(ZyFont.bodyEmphasized)
            .foregroundStyle(SurfaceColors.ink)
        if tools.tokens.isEmpty {
            RowNote(text: l10n("settings.safety.otherTools.tokens.empty"))
        }
        ForEach(tools.tokens) { token in
            let connected = tools.clients.contains { $0.tokenID == token.id }
            HStack(spacing: 10) {
                Text(verbatim: token.label).font(ZyFont.body).foregroundStyle(SurfaceColors.ink)
                if connected {
                    Chip(text: l10n("settings.safety.otherTools.connected"), kind: .ok)
                }
                Spacer()
                Button(l10n("settings.safety.otherTools.revoke")) { revoking = token }
                    .buttonStyle(.zyPlain)
                    .accessibilityLabel(Text(l10n("settings.safety.otherTools.revokeNamed", token.label)))
            }
            .padding(.vertical, 4)
        }
        HStack {
            Spacer()
            Button(l10n("settings.safety.otherTools.newToken")) { naming = true }
                .buttonStyle(.zyPlain)
        }
        .padding(.vertical, 8)
    }

    static func problemKey(_ p: OtherToolsModel.Problem) -> String {
        switch p {
        case .cannotListen: "settings.safety.otherTools.problem.listen"
        case .keychain: "settings.safety.otherTools.problem.keychain"
        case .badName: "settings.safety.otherTools.problem.name"
        }
    }
}

/// Monospaced text to copy, with a copy button.
private struct ConfigurationBox: View {
    let text: String
    @Environment(L10n.self) private var l10n

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text(verbatim: text)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(SurfaceColors.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(SurfaceColors.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(SurfaceColors.line))
            Button(l10n("settings.safety.otherTools.copy")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            .buttonStyle(.zyPlain)
        }
    }
}

/// Names a new token, then shows it once with the entry to paste.
private struct NewTokenSheet: View {
    let tools: OtherToolsModel
    @Binding var name: String
    let close: () -> Void
    @Environment(L10n.self) private var l10n

    var body: some View {
        if let made = tools.newToken {
            SettingsSheet(
                title: l10n("settings.safety.otherTools.made.title", made.info.label),
                subtitle: l10n("settings.safety.otherTools.made.detail")
            ) {
                ConfigurationBox(text: made.configuration)
            } buttons: {
                Button(l10n("settings.common.done")) {
                    tools.dismissNewToken()
                    close()
                }
                .buttonStyle(.zyPrimary)
                .keyboardShortcut(.defaultAction)
            }
        } else {
            SettingsSheet(
                title: l10n("settings.safety.otherTools.newToken"),
                subtitle: l10n("settings.safety.otherTools.name.detail")
            ) {
                TextField(l10n("settings.safety.otherTools.name"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(make)
                if let problem = tools.problem, problem == .badName || problem == .keychain {
                    RowNote(text: l10n(OtherToolsSection.problemKey(problem)), kind: .problem)
                }
            } buttons: {
                Button(l10n("settings.common.cancel"), action: close)
                    .buttonStyle(.zyPlain)
                    .keyboardShortcut(.cancelAction)
                Button(l10n("settings.safety.otherTools.make"), action: make)
                    .buttonStyle(.zyPrimary)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func make() {
        let typed = name
        Task { await tools.issue(name: typed) }
    }
}

/// A notice before a setting changes: the first line is the title, the
/// rest the body; "keep" leaves the setting as it is.
struct NoticeSheet: View {
    let lines: [LocalizedText]
    let keep: String
    let change: String
    let answer: (Bool) -> Void
    @Environment(L10n.self) private var l10n

    var body: some View {
        SettingsSheet(title: lines.first.map { text($0) } ?? "") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(lines.dropFirst().enumerated()), id: \.offset) { _, line in
                    Text(text(line))
                        .font(ZyFont.body)
                        .foregroundStyle(SurfaceColors.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } buttons: {
            Button(keep) { answer(false) }
                .buttonStyle(.zyPrimary)
                .keyboardShortcut(.defaultAction)
            Button(change) { answer(true) }
                .buttonStyle(.zyPlain)
        }
    }

    private func text(_ t: LocalizedText) -> String {
        l10n.preference.text(t.key, table: StringTable(key: t.key)?.fileName ?? "", arguments: t.args)
    }

    /// Keys the package hands over (`OtherAITools.onNotice`), spelled out so
    /// the string check sees them in the app's sources.
    static let builtByThePackage = [
        "settings.safety.otherTools.onNotice.title", "settings.safety.otherTools.onNotice.sees",
        "settings.safety.otherTools.onNotice.asks", "settings.safety.otherTools.onNotice.sentTo",
        "settings.safety.otherTools.onNotice.off",
    ]
}
