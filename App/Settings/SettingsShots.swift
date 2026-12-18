import AppCore
import AppKit
import MacBridge
import Providers
import SwiftUI

/// Renders every settings page, and the add-key and consent sheets, to PNG
/// files in English and Chinese, light and dark, without showing a window,
/// touching the keychain or the network: each scene is drawn into an
/// off-screen bitmap with stand-in services. Used by
/// `scripts/settings-shots.sh`:
///
///     ZyDive --settings-shots OUTPUT_DIR
///
/// Writes `<page>-<language>-<light|dark>.png` and `accessibility.json`
/// (every control's role and label per shot).
@MainActor
enum SettingsShots {
    struct Shot {
        let name: String
        let height: CGFloat
        var width: CGFloat = ZyMetrics.settingsMinimumSize.width
        let scene: (SettingsServices) -> AnyView
    }

    static func run(arguments: [String]) -> Int32 {
        guard let i = arguments.firstIndex(of: "--settings-shots"), i + 1 < arguments.count else {
            FileHandle.standardError.write(Data("usage: \(Brand.appName) --settings-shots OUTPUT_DIR\n".utf8))
            return 2
        }
        let out = URL(filePath: arguments[i + 1], directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            var report: [[String: Any]] = []
            for language in AppLanguage.allCases {
                let code = language.rawValue
                let suite = "\(Brand.slug)-settings-shots-\(code)"
                let defaults = UserDefaults(suiteName: suite) ?? .standard
                defer { defaults.removePersistentDomain(forName: suite) }
                let l10n = L10n(defaults: defaults)
                l10n.setLanguage(language)
                for shot in shots {
                    for dark in [false, true] {
                        let services = Stand.services(l10n: l10n)
                        let file = "\(shot.name)-\(code)-\(dark ? "dark" : "light").png"
                        let elements = try render(shot, services: services, dark: dark, to: out.appending(path: file))
                        report.append(["shot": file, "elements": elements])
                    }
                }
            }
            let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: out.appending(path: "accessibility.json"))
            print("wrote \(report.count) shots to \(out.path)")
            return 0
        } catch {
            FileHandle.standardError.write(Data("settings shots failed: \(error)\n".utf8))
            return 1
        }
    }

    static func page(_ p: SettingsPage, height: CGFloat, setup: @escaping (SettingsServices) -> Void = { _ in }) -> Shot {
        Shot(name: p.rawValue, height: height) { services in
            setup(services)
            services.settings.page = p
            return AnyView(SettingsRootView(services: services))
        }
    }

    static let shots: [Shot] = [
        page(.general, height: 1180) { s in
            s.settings.update { $0.customInstructions = "Reply in a friendly, short tone.\nUse Chrome for websites." }
            Sample.memory(s.personal)
        },
        page(.models, height: 940),
        page(.voice, height: 900) { s in
            s.settings.setReadAnswersAloud(true)
            s.personal.addWords("Lin Yue, GitHub, Xcode, Figma, Notion")
        },
        page(.safety, height: 820) { s in
            s.settings.setAllowTakeover(true)
        },
        page(.shortcuts, height: 700) { s in
            s.settings.record(Shortcut("cmd+space")!, for: .openBox)
        },
        page(.appNotes, height: 760) { s in
            Sample.notes(s.personal)
        },
        Shot(name: "appNotes-empty", height: 700) { s in
            s.settings.page = .appNotes
            return AnyView(SettingsRootView(services: s))
        },
        page(.about, height: 700),
        Shot(name: "add-key", height: 420, width: 480) { s in
            guard let models = s.models, let card = models.cards.first(where: \.needsRegion) else { return AnyView(EmptyView()) }
            return AnyView(AddKeySheet(models: models, card: card, openURL: { _ in }, close: {}, shownFailure: .noQuota))
        },
        Shot(name: "consent", height: 460, width: 480) { s in
            AnyView(ConsentSheet(recipient: "Google Gemini", host: "generativelanguage.googleapis.com") { _ in })
        },
        Shot(name: "ask-first-off", height: 300, width: 480) { s in
            AnyView(AskMeFirstOffSheet(lines: AskMeFirst.offNotice) { _ in })
        },
    ]

    static func render(_ shot: Shot, services: SettingsServices, dark: Bool, to url: URL) throws -> [[String: String]] {
        let size = CGSize(width: shot.width, height: shot.height)
        let scene = shot.scene(services)
            .interfaceLanguage(services.l10n)
            .frame(width: size.width, height: size.height)
            .background(SurfaceColors.background)
        let host = NSHostingView(rootView: scene)
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // Never shown: the window only gives the view a backing store.
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        // Let the pages' tasks (model lists, voices) settle.
        for _ in 0..<6 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let scale: CGFloat = 2
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)
        else { throw CocoaError(.fileWriteUnknown) }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
        let elements = IslandShots.accessibility(of: host)
        window.contentView = nil
        return elements
    }

    /// Stand-in services: settings in memory, a Gemini key that exists only
    /// here, model lists from canned answers, ChatGPT signed out.
    @MainActor enum Stand {
        static func services(l10n: L10n) -> SettingsServices {
            let store = SettingsStore(backend: MemorySettingsBackend())
            store.update { $0.language = l10n.language }
            let settings = SettingsModel(store: store, reactor: SettingsReactor(sink: NoEffects()), system: StandSystem())
            let consents = ConsentStore(settings: store)
            var models: ModelsModel?
            if let catalog = try? VendorCatalog.bundled(), let gemini = catalog["gemini"], let base = gemini.baseURL {
                let chatGPT = StandChatGPT()
                for scope in chatGPT.consentScopes { consents.grant(scope) }
                consents.grant(ConsentScope(vendor: gemini.id, address: base, categories: ConsentCategory.task))
                let m = ModelsModel(
                    catalog: catalog, settings: settings, vault: StandVault(), consents: consents, wire: StandWire(),
                    chatGPT: chatGPT)
                models = m
                settings.setTaskModel(ModelChoice(vendor: gemini.id, model: "gemini-3.5-flash"))
            }
            let voices = [
                SpeechVoice(identifier: "stand.en-US.Samantha", name: "Samantha", language: "en-US"),
                SpeechVoice(identifier: "stand.zh-CN.Tingting", name: "Tingting", language: "zh-CN"),
            ]
            return SettingsServices(
                l10n: l10n, settings: settings, models: models, speechModels: nil, voices: { voices },
                runningApps: { [AppChoice(bundleID: "com.apple.Notes", name: "Notes")] },
                appName: { id in id == "com.apple.Passwords" ? "Passwords" : id },
                defaultNeverLook: { ["com.apple.Passwords"] }, chooseApp: { nil }, openURL: { _ in },
                openBrowser: { _ in }, version: "0.1.0 (1)",
                personal: PersonalDataModel(data: PersonalData(directory: nil)))
        }
    }

    /// Made-up memory and notes for the pictures, in this process only.
    @MainActor enum Sample {
        static func memory(_ p: PersonalDataModel) {
            let at = Date(timeIntervalSince1970: 1_797_000_000)
            for request in [
                "Open the Q4 report in Numbers", "Remember that I use Arc for work",
                "Reply to Lin Yue that Friday works", "Always write dates as 18 Dec 2026",
            ] {
                _ = try? p.data.memory.record(request, origin: .user, mode: .background, enabled: true, onboarding: false, at: at)
            }
            p.refresh()
        }

        static func notes(_ p: PersonalDataModel) {
            p.addApp(bundleID: "com.apple.Notes", name: "Notes")
            p.addNote("Put new notes in the Work folder")
            p.addApp(bundleID: "com.apple.mail", name: "Mail")
            p.addNote("Sign emails with \"Best, Sam\"")
            p.addNote("Keep replies under five sentences")
        }
    }

    @MainActor final class NoEffects: SettingsEffectSink {
        func apply(_ effect: SettingsEffect) -> [ShortcutNotice] { [] }
    }

    @MainActor final class StandSystem: SettingsSystem {
        var opensAtLogin = true
        func setOpensAtLogin(_ on: Bool) -> Bool { on }
        func shortcutState() -> SystemShortcutState { SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 1) }
    }

    /// One Gemini key, in memory only.
    final class StandVault: KeyVault {
        func save(_ secret: Secret, for vendor: String) throws(KeychainError) {}
        func savedKeys() throws(KeychainError) -> [String: KeyHint] {
            (try? Secret("stand-in-key-for-pictures-0000")).map { ["gemini": $0.hint] } ?? [:]
        }
        func remove(vendor: String) throws(KeychainError) {}
        func credential(for vendor: String) async throws -> Secret? { try? Secret("stand-in-key-for-pictures-0000") }
    }

    /// Answers the model list with two Gemini models; nothing leaves the Mac.
    final class StandWire: NetworkWire {
        func open(_ request: ClearedRequest) async throws -> WireResponse {
            let body = Data(
                #"{"models":[{"name":"models/gemini-3.5-flash","displayName":"Gemini 3.5 Flash","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-3.5-pro","displayName":"Gemini 3.5 Pro","supportedGenerationMethods":["generateContent"]}]}"#
                    .utf8)
            return WireResponse(
                status: 200, headers: [:],
                body: AsyncThrowingStream { c in
                    c.yield(body)
                    c.finish()
                })
        }
    }

    final class StandChatGPT: ChatGPTAccess {
        static let model = ChatGPTModel(slug: "gpt-6.1-terra", displayName: "gpt-6.1-terra")
        let endpoints = ChatGPTEndpoints.production

        func status() async throws -> ChatGPTStatus { .signedOut(remembered: nil) }
        func login(
            _ target: ChatGPTLoginTarget, page: CallbackPage, timeout: Duration,
            openBrowser: @Sendable (URL) async throws -> Void
        ) async throws -> ChatGPTLoginOutcome { throw CancellationError() }
        func cancelLogin() async {}
        func logout() async throws -> ChatGPTLogoutOutcome { throw CancellationError() }
        func models() async throws -> [ChatGPTModel] { [Self.model] }
        var consentScopes: [ConsentScope] { endpoints.consentScopes() }
        var apiVendor: VendorDescriptor { endpoints.apiVendor }
    }
}
