import AVFoundation
import AppCore
import AppKit
import ApplicationServices
import MacBridge
import Providers

/// The real connections of the first step: Sign in with ChatGPT, API keys
/// checked against the vendor and saved to the keychain, local servers.
/// Every request goes through the provider transport (consent gate,
/// address check, no redirects). Nothing is installed; no other tool's
/// sign-in is read.
@MainActor
final class LiveOnboardingConnector: OnboardingConnecting {
    let l10n: L10n
    let consents: ConsentStore
    let catalog: VendorCatalog?
    let keychain = KeychainStore()
    let wire: any NetworkWire
    let session: ChatGPTSession
    let check: ConnectionCheck

    /// The vendors the key form offers first, in this order; the rest follow by id.
    static let keyVendorOrder = [
        "openai", "anthropic", "gemini", "openrouter", "xai", "mistral", "deepseek", "qwen-intl", "qwen-cn", "doubao",
        "zhipu-intl", "zhipu-cn", "kimi-intl", "kimi-cn", "minimax-intl", "minimax-cn",
    ]

    init(settings: SettingsStore, l10n: L10n, log: AppLog? = nil) {
        self.l10n = l10n
        let consents = ConsentStore(settings: settings)
        self.consents = consents
        catalog = try? VendorCatalog.bundled()
        let wire = URLSessionWire()
        self.wire = wire
        let lock = try? DataDirectory.standard().file("chatgpt-refresh.lock")
        if lock != nil { try? DataDirectory.standard().prepare() }
        session = ChatGPTSession(consents: consents, wire: wire, log: log, refreshLockFile: lock)
        check = ConnectionCheck(consents: consents, wire: wire, log: log)
    }

    // MARK: ChatGPT

    func signInWithChatGPT(enablePlanUsage: Bool) async throws -> ConnectedAI {
        let endpoints = session.endpoints
        // The user's click on "Continue with ChatGPT": contact the sign-in
        // server and list the models, without any of their content.
        for scope in endpoints.consentScopes(task: []) where !consents.check(scope).isGranted {
            consents.grant(scope)
        }
        let text = OnboardingText.callbackPage(l10n)
        let page = CallbackPage(
            successTitle: text.success, successBody: text.successBody, failureTitle: text.failure,
            failureBody: text.failureBody, language: l10n.language.rawValue)
        do {
            let outcome = try await session.login(enablePlanUsage ? .enablePlanUsage : .automatic, page: page) { url in
                await MainActor.run { _ = NSWorkspace.shared.open(url) }
            }
            guard outcome.planUsageEnabled else { throw ConnectFailure.planUsageNotEnabled }
            guard let model = try await session.models().first else { throw ConnectFailure.noModels }
            return ConnectedAI(
                kind: .chatGPT, model: ModelChoice(vendor: ChatGPTEndpoints.apiVendorID, model: model.slug),
                recipient: RecipientName(en: "OpenAI", zhHans: "OpenAI"), onThisMac: false,
                taskConsents: endpoints.consentScopes().map(ConsentTarget.init))
        } catch {
            throw Self.failure(error)
        }
    }

    func cancelSignIn() {
        let session = session
        Task { await session.cancelLogin() }
    }

    static func failure(_ error: any Error) -> ConnectFailure {
        if let f = error as? ConnectFailure { return f }
        if error is CancellationError { return .cancelled }
        if let e = error as? ChatGPTError {
            switch e.reason {
            case .loginCancelled: return .cancelled
            case .loginTimedOut: return .timedOut
            case .planUsageNotEnabled: return .planUsageNotEnabled
            case .network, .discoveryFailed: return .network
            case .keychain: return .keychain
            default: return .other
            }
        }
        if let p = error as? ProviderError, p.kind == .network { return .network }
        return .other
    }

    // MARK: API keys

    func keyVendors() -> [KeyVendor] {
        guard let catalog else { return [] }
        let order = Dictionary(uniqueKeysWithValues: Self.keyVendorOrder.enumerated().map { ($1, $0) })
        return catalog.builtIn
            .filter { $0.auth.required && !$0.isOnThisMac && $0.modelsEndpoint != nil }
            .sorted { (order[$0.id] ?? Int.max, $0.id) < (order[$1.id] ?? Int.max, $1.id) }
            .map { v in
                let region: KeyRegion? =
                    switch v.region {
                    case .cn: .china
                    case .intl: .international
                    default: nil
                    }
                return KeyVendor(
                    id: v.id, name: RecipientName(en: v.names.en, zhHans: v.names.zhHans), region: region,
                    docsURL: v.docsURL)
            }
    }

    func checkKey(_ key: String, vendor id: String) async throws -> [String] {
        guard let vendor = catalog?[id] else { throw ConnectFailure.other }
        let secret: Secret
        do { secret = try Secret(key) } catch { throw ConnectFailure.badKey }
        check.agreeToContact(vendor)
        return try await check.models(vendor: vendor, key: secret)
    }

    func saveKey(_ key: String, vendor id: String, model: String) throws -> ConnectedAI {
        guard let vendor = catalog?[id], let base = vendor.baseURL else { throw ConnectFailure.other }
        do {
            try keychain.save(try Secret(key), for: id)
        } catch is Secret.Problem {
            throw ConnectFailure.badKey
        } catch {
            throw ConnectFailure.keychain
        }
        return ConnectedAI(
            kind: .apiKey, model: ModelChoice(vendor: id, model: model),
            recipient: RecipientName(en: vendor.names.en, zhHans: vendor.names.zhHans), onThisMac: false,
            taskConsents: [ConsentTarget(vendor: id, address: base.normalized, categories: ConsentCategory.task)])
    }

    // MARK: Local servers

    func localServers() -> [LocalServer] {
        (catalog?.builtIn ?? []).filter(\.isOnThisMac).map {
            LocalServer(id: $0.id, name: RecipientName(en: $0.names.en, zhHans: $0.names.zhHans))
        }
    }

    func localModels(server: String) async throws -> [String] {
        guard let vendor = catalog?[server] else { throw ConnectFailure.other }
        check.agreeToContact(vendor)
        return try await check.models(vendor: vendor, key: nil)
    }

    func useLocal(server: String, model: String) -> ConnectedAI {
        let vendor = catalog?[server]
        let address = vendor?.baseURL?.normalized ?? ""
        return ConnectedAI(
            kind: .local, model: ModelChoice(vendor: server, model: model),
            recipient: RecipientName(en: vendor?.names.en ?? server, zhHans: vendor?.names.zhHans ?? server),
            onThisMac: true,
            taskConsents: [ConsentTarget(vendor: server, address: address, categories: ConsentCategory.task)])
    }

    // MARK: agy

    /// Looks for an executable named `agy` on the usual paths. Never runs it
    /// and never reads its settings or sign-in.
    func agyInstalled() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var folders = ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/bin"]
        folders += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return folders.contains { FileManager.default.isExecutableFile(atPath: $0 + "/agy") }
    }
}

/// The system permissions: the official checks and requests, and the
/// panes of System Settings. Nothing here clicks a system dialog.
@MainActor
final class SystemPermissions: PermissionAccess {
    private let microphone = MicrophoneCapture()

    func status(_ kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .screenRecording: CGPreflightScreenCaptureAccess() ? .granted : .notGranted
        case .accessibility: AXIsProcessTrusted() ? .granted : .notGranted
        case .inputMonitoring: CGPreflightListenEventAccess() ? .granted : .notGranted
        case .microphone:
            switch microphone.authorization {
            case .authorized: .granted
            case .notDetermined: .notDetermined
            case .denied: .notGranted
            }
        }
    }

    func request(_ kind: PermissionKind) async {
        switch kind {
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .accessibility:
            // The documented key of kAXTrustedCheckOptionPrompt.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .inputMonitoring:
            ListenAccess.request()
        case .microphone:
            _ = await microphone.requestAccess()
        }
    }

    func openSettings(_ kind: PermissionKind) {
        let pane =
            switch kind {
            case .screenRecording: "Privacy_ScreenCapture"
            case .accessibility: "Privacy_Accessibility"
            case .inputMonitoring: "Privacy_ListenEvent"
            case .microphone: "Privacy_Microphone"
            }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Apps the user can share instead of the whole screen: the running apps
/// with a Dock icon, this app left out.
@MainActor
func runningShareableApps() -> [ShareableApp] {
    var seen = Set<String>()
    return NSWorkspace.shared.runningApplications
        .filter { $0.activationPolicy == .regular }
        .compactMap { app -> ShareableApp? in
            guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier, seen.insert(id).inserted else {
                return nil
            }
            return ShareableApp(bundleID: id, name: app.localizedName ?? id)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}
