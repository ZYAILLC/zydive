import AppCore
import SwiftUI

/// The settings window: the sidebar with the pages and the page on show.
/// Every page follows the system's light or dark appearance (or the one
/// chosen in General) and the interface language, at once.
struct SettingsRootView: View {
    let services: SettingsServices
    @Environment(L10n.self) private var l10n

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(SurfaceColors.line).frame(width: 1)
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(SurfaceColors.background)
        .frame(minWidth: ZyMetrics.settingsMinimumSize.width, minHeight: ZyMetrics.settingsMinimumSize.height)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(SettingsPage.shown, id: \.self) { page in
                let selected = services.settings.page == page
                Button {
                    services.settings.page = page
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: Self.symbol(page))
                            .font(.system(size: 14))
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        Text(l10n(Self.titleKey(page)))
                            .font(selected ? ZyFont.bodyEmphasized : ZyFont.body)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(selected ? SurfaceColors.softInk : SurfaceColors.ink)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(SurfaceColors.soft)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.top, 54)
        .padding(.horizontal, 12)
        .frame(width: ZyMetrics.settingsSidebarWidth - 1)
        .frame(maxHeight: .infinity)
        .background(SurfaceColors.sidebar)
    }

    @ViewBuilder private var page: some View {
        switch services.settings.page {
        case .general: GeneralPage(services: services)
        case .models: ModelsPage(services: services)
        case .voice: VoicePage(services: services)
        case .safety: SafetyPage(services: services)
        case .shortcuts: ShortcutsPage(services: services)
        case .appNotes: AppNotesPage(services: services)
        case .about: AboutPage(services: services)
        }
    }

    static func titleKey(_ page: SettingsPage) -> String {
        switch page {
        case .general: "settings.nav.general"
        case .models: "settings.nav.models"
        case .voice: "settings.nav.voice"
        case .safety: "settings.nav.safety"
        case .shortcuts: "settings.nav.shortcuts"
        case .appNotes: "settings.nav.appNotes"
        case .about: "settings.nav.about"
        }
    }

    static func symbol(_ page: SettingsPage) -> String {
        switch page {
        case .general: "gearshape"
        case .models: "cpu"
        case .voice: "mic"
        case .safety: "shield"
        case .shortcuts: "keyboard"
        case .appNotes: "note.text"
        case .about: "info.circle"
        }
    }
}

/// General: language, appearance, the island's display, login, menu bar.
struct GeneralPage: View {
    let services: SettingsServices
    @Environment(L10n.self) private var l10n

    var body: some View {
        let s = services.settings
        SettingsPageScaffold(title: l10n("settings.nav.general")) {
            SettingsSection(title: l10n("settings.general.interface")) {
                SettingsRow(title: l10n("settings.general.language"), detail: l10n("settings.general.language.detail")) {
                    SegmentedChoice(
                        options: AppLanguage.allCases.map { .init(value: $0, title: l10n(LanguagePicker.nameKey($0))) },
                        selection: Binding(get: { l10n.language }, set: { s.setLanguage($0) })
                    )
                    .accessibilityLabel(Text(l10n("settings.general.language")))
                }
                SettingsRow(title: l10n("settings.general.appearance")) {
                    SegmentedChoice(
                        options: [
                            .init(value: Appearance.system, title: l10n("settings.general.appearance.system")),
                            .init(value: .light, title: l10n("settings.general.appearance.light")),
                            .init(value: .dark, title: l10n("settings.general.appearance.dark")),
                        ],
                        selection: Binding(get: { s.settings.appearance }, set: { s.setAppearance($0) })
                    )
                    .accessibilityLabel(Text(l10n("settings.general.appearance")))
                }
                SettingsRow(title: l10n("settings.general.islandScreen")) {
                    PopUpChoice(
                        label: l10n("settings.general.islandScreen"),
                        options: [
                            .init(value: IslandScreen.pointer, title: l10n("settings.general.islandScreen.pointer")),
                            .init(value: .main, title: l10n("settings.general.islandScreen.main")),
                        ],
                        selection: s.settings.islandScreen, choose: { s.setIslandScreen($0) })
                }
                SettingsRow(title: l10n("settings.general.openAtLogin")) {
                    SettingsSwitch(title: l10n("settings.general.openAtLogin"), isOn: s.opensAtLogin) {
                        s.setOpensAtLogin($0)
                    }
                }
                if s.loginItemFailed {
                    RowNote(text: l10n("settings.general.openAtLogin.failed"), kind: .problem)
                }
                SettingsRow(
                    title: l10n("settings.general.menuBarIcon"),
                    detail: l10n("settings.general.menuBarIcon.detail", Brand.appName), showsDivider: false
                ) {
                    SettingsSwitch(title: l10n("settings.general.menuBarIcon"), isOn: s.settings.showMenuBarIcon) {
                        s.setShowMenuBarIcon($0)
                    }
                }
            }
            PersonalGeneralSections(services: services)
        }
    }
}

/// About: the mark, the version, what the app sends where, credits, and
/// deleting everything the app keeps on this Mac.
struct AboutPage: View {
    let services: SettingsServices
    @Environment(L10n.self) private var l10n
    @State private var confirmingErase = false
    @State private var eraseResult: Bool?
    @State private var showingNotices = false
    @State private var diagnostics: DiagnosticsPreview?

    var body: some View {
        SettingsPageScaffold(title: l10n("settings.nav.about")) {
            HStack(alignment: .center, spacing: 16) {
                LogoMark(size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: Brand.appName)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(SurfaceColors.ink)
                    Text(l10n("settings.about.version", services.version))
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                        .textSelection(.enabled)
                    Text(l10n("settings.about.tagline"))
                        .font(ZyFont.body)
                        .foregroundStyle(SurfaceColors.ink)
                }
            }
            if let updates = services.updates {
                UpdateSection(controller: updates, openURL: services.openURL)
            }
            SettingsSection(title: l10n("settings.about.privacy")) {
                SettingsRow(title: l10n("settings.about.privacy.direct"), detail: l10n("settings.about.privacy.direct.detail", Brand.appName)) {
                    EmptyView()
                }
                SettingsRow(title: l10n("settings.about.privacy.keys"), detail: l10n("settings.about.privacy.keys.detail")) {
                    EmptyView()
                }
                SettingsRow(
                    title: l10n("settings.about.privacy.local"), detail: l10n("settings.about.privacy.local.detail"),
                    showsDivider: false
                ) {
                    EmptyView()
                }
            }
            SettingsSection(title: l10n("settings.about.credits")) {
                SettingsRow(
                    title: l10n("settings.about.credits.freefall"),
                    detail: l10n("settings.about.credits.freefall.detail", Brand.appName)
                ) {
                    EmptyView()
                }
                SettingsRow(
                    title: l10n("settings.about.notices"), detail: l10n("settings.about.notices.detail", Brand.appName),
                    showsDivider: false
                ) {
                    Button(l10n("settings.about.notices.view")) { showingNotices = true }
                        .buttonStyle(.zyPlain)
                }
            }
            SettingsSection(title: l10n("settings.about.diagnostics")) {
                SettingsRow(
                    title: l10n("settings.about.diagnostics.export"), detail: l10n("settings.about.diagnostics.detail"),
                    showsDivider: false
                ) {
                    Button(l10n("settings.about.diagnostics.button")) {
                        Task { diagnostics = DiagnosticsPreview(text: await services.diagnostics()) }
                    }
                    .buttonStyle(.zyPlain)
                }
            }
            SettingsSection(title: l10n("settings.about.data")) {
                SettingsRow(
                    title: l10n("settings.about.erase"), detail: l10n("settings.about.erase.detail"), showsDivider: false
                ) {
                    Button(l10n("settings.about.erase.button")) { confirmingErase = true }
                        .buttonStyle(.zyPlain)
                }
                if let eraseResult {
                    RowNote(
                        text: l10n(eraseResult ? "settings.about.erase.done" : "settings.about.erase.failed"),
                        kind: eraseResult ? .info : .problem)
                }
            }
        }
        .sheet(isPresented: $showingNotices) {
            TextPreviewSheet(title: l10n("settings.about.notices"), subtitle: nil, text: services.notices()) {
                showingNotices = false
            }
            .environment(l10n)
        }
        .sheet(item: $diagnostics) { preview in
            TextPreviewSheet(
                title: l10n("settings.about.diagnostics.title"), subtitle: l10n("settings.about.diagnostics.subtitle", Brand.appName),
                text: preview.text, save: { services.saveText(preview.text, Self.diagnosticsFileName) }
            ) {
                diagnostics = nil
            }
            .environment(l10n)
        }
        .confirmationDialog(l10n("settings.about.erase.title"), isPresented: $confirmingErase, titleVisibility: .visible) {
            Button(l10n("settings.about.erase.confirm"), role: .destructive) { eraseResult = services.eraseAll() }
            Button(l10n("settings.common.cancel"), role: .cancel) {}
        } message: {
            Text(l10n("settings.about.erase.message", Brand.appName))
        }
    }
}

extension AboutPage {
    /// The report shown before it is saved.
    struct DiagnosticsPreview: Identifiable {
        let id = UUID()
        let text: String
    }

    static var diagnosticsFileName: String { "\(Brand.appName)-diagnostics.txt" }
}

/// A long text shown in full (third-party notices, the diagnostics report
/// before it is saved), with an optional Save.
struct TextPreviewSheet: View {
    let title: String
    let subtitle: String?
    let text: String
    /// Saves the text; nil when cancelled, false when it failed.
    var save: (() -> Bool?)?
    let close: () -> Void
    @Environment(L10n.self) private var l10n
    @State private var saved: Bool?

    var body: some View {
        SettingsSheet(title: title, subtitle: subtitle) {
            ScrollView {
                Text(verbatim: text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(SurfaceColors.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 320)
            .background(SurfaceColors.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            if let saved {
                RowNote(
                    text: l10n(saved ? "settings.about.diagnostics.saved" : "settings.about.diagnostics.failed"),
                    kind: saved ? .info : .problem)
            }
        } buttons: {
            if let save {
                Button(l10n("settings.about.diagnostics.save")) {
                    if let result = save() { saved = result }
                }
                .buttonStyle(.zyPlain)
            }
            Button(l10n("settings.common.done"), action: close)
                .buttonStyle(.zyPrimary)
                .keyboardShortcut(.defaultAction)
        }
    }
}
