import AgentHost
import AppCore
import AppKit
import MacBridge
import Providers
import ServiceManagement

/// An app the user can pick (shared area, never-look apps).
struct AppChoice: Hashable, Identifiable {
    let bundleID: String
    let name: String
    var id: String { bundleID }
}

/// What the settings pages need from the rest of the app. The app builds
/// it with the real keychain, network and system; the offscreen shots
/// build it with stand-ins (no network, no keychain).
@MainActor
final class SettingsServices {
    let l10n: L10n
    let settings: SettingsModel
    /// Nil when the vendor table could not be read.
    let models: ModelsModel?
    let speechModels: SpeechModelStore?
    /// Installed voices for reading aloud.
    let voices: () -> [SpeechVoice]
    /// The apps running now, for the shared area.
    let runningApps: () -> [AppChoice]
    /// An app's display name from its bundle id.
    let appName: (String) -> String
    /// The installed password managers (the never-look list never edited).
    let defaultNeverLook: () -> [String]
    /// Lets the user pick an app in an open panel; nil when cancelled.
    let chooseApp: () -> String?
    let openURL: (URL) -> Void
    let openBrowser: @Sendable (URL) async throws -> Void
    let version: String
    /// Memory, app notes and common words.
    let personal: PersonalDataModel
    /// "Other AI tools" (the MCP service); nil where it does not run (shots).
    let otherTools: OtherToolsModel?
    /// Antigravity on the Models page; nil where it does not run.
    let agyPlan: AgyPlanModel?
    /// "Delete all local data"; true when everything went.
    let eraseAll: () -> Bool
    /// Opens Terminal (for `agy login`).
    let openTerminal: () -> Void

    init(
        l10n: L10n, settings: SettingsModel, models: ModelsModel?, speechModels: SpeechModelStore?,
        voices: @escaping () -> [SpeechVoice], runningApps: @escaping () -> [AppChoice],
        appName: @escaping (String) -> String, defaultNeverLook: @escaping () -> [String],
        chooseApp: @escaping () -> String?, openURL: @escaping (URL) -> Void,
        openBrowser: @escaping @Sendable (URL) async throws -> Void, version: String, personal: PersonalDataModel,
        otherTools: OtherToolsModel? = nil, agyPlan: AgyPlanModel? = nil, eraseAll: @escaping () -> Bool = { false },
        openTerminal: @escaping () -> Void = {}
    ) {
        self.l10n = l10n
        self.settings = settings
        self.models = models
        self.speechModels = speechModels
        self.voices = voices
        self.runningApps = runningApps
        self.appName = appName
        self.defaultNeverLook = defaultNeverLook
        self.chooseApp = chooseApp
        self.openURL = openURL
        self.openBrowser = openBrowser
        self.version = version
        self.personal = personal
        self.otherTools = otherTools
        self.agyPlan = agyPlan
        self.eraseAll = eraseAll
        self.openTerminal = openTerminal
    }

    /// The real services.
    static func live(
        l10n: L10n, settings: SettingsModel, store: SettingsStore, personal: PersonalData, tools: AgentTools?,
        eraseAll: @escaping () -> Bool
    ) -> SettingsServices {
        let consents = ConsentStore(settings: store)
        let wire = URLSessionWire()
        var models: ModelsModel?
        if let catalog = try? VendorCatalog.bundled() {
            let session = ChatGPTSession.shared(consents: consents, wire: wire)
            models = ModelsModel(
                catalog: catalog, settings: settings, vault: KeychainStore(), consents: consents, wire: wire,
                chatGPT: session)
        }
        let output = SystemSpeechOutput()
        return SettingsServices(
            l10n: l10n, settings: settings, models: models, speechModels: SpeechModelStore(),
            voices: { output.voices() },
            runningApps: {
                NSWorkspace.shared.runningApplications
                    .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
                    .compactMap { app in
                        app.bundleIdentifier.map { AppChoice(bundleID: $0, name: app.localizedName ?? $0) }
                    }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            },
            appName: Self.appName(of:),
            defaultNeverLook: { NeverLookList.defaults().bundleIDs.sorted() },
            chooseApp: Self.pickApp,
            openURL: { NSWorkspace.shared.open($0) },
            openBrowser: { url in
                _ = await MainActor.run { NSWorkspace.shared.open(url) }
            },
            version: Self.bundleVersion, personal: PersonalDataModel(data: personal), otherTools: tools?.otherTools,
            agyPlan: tools?.agyPlan, eraseAll: eraseAll,
            openTerminal: {
                if let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                    NSWorkspace.shared.openApplication(at: terminal, configuration: NSWorkspace.OpenConfiguration())
                }
            })
    }

    static var bundleVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    static func appName(of bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    static func pickApp() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }
}

/// The login item and the macOS shortcuts, for the settings model.
@MainActor
final class MacSettingsSystem: SettingsSystem {
    var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setOpensAtLogin(_ on: Bool) -> Bool {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // The state below says what happened.
        }
        return opensAtLogin
    }

    func shortcutState() -> SystemShortcutState { SystemShortcutReader.current() }
}
