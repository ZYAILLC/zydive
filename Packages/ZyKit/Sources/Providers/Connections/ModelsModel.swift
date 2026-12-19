import AppCore
import Foundation

/// Where API keys are kept. `KeychainStore` in the app; an in-memory one in tests.
public protocol KeyVault: CredentialSource {
    func save(_ secret: Secret, for vendor: String) throws(KeychainError)
    func savedKeys() throws(KeychainError) -> [String: KeyHint]
    func remove(vendor: String) throws(KeychainError)
}

extension KeychainStore: KeyVault {}

/// The ChatGPT plan as the settings use it. `ChatGPTSession` in the app.
public protocol ChatGPTAccess: Sendable {
    func status() async throws -> ChatGPTStatus
    func login(
        _ target: ChatGPTLoginTarget, page: CallbackPage, timeout: Duration,
        openBrowser: @Sendable (URL) async throws -> Void
    ) async throws -> ChatGPTLoginOutcome
    func cancelLogin() async
    func logout() async throws -> ChatGPTLogoutOutcome
    func models() async throws -> [ChatGPTModel]
    /// What the user agrees to before signing in.
    var consentScopes: [ConsentScope] { get }
    /// The model API as a vendor (its id, address, verified flag).
    var apiVendor: VendorDescriptor { get }
}

extension ChatGPTSession: ChatGPTAccess {
    public nonisolated var consentScopes: [ConsentScope] { endpoints.consentScopes() }
    public nonisolated var apiVendor: VendorDescriptor { endpoints.apiVendor }
}

/// The Models page: the ChatGPT plan, the API-key vendors with their keys,
/// and which model runs tasks and quick checks.
///
/// - A key is checked before it is saved (`APIKeyCheck`); only a key that
///   works goes to the keychain. Checking first records the user's
///   agreement to contacting that vendor (no content of theirs is sent).
/// - A model is used for tasks only after the user agreed to what tasks
///   send to its vendor ("What gets sent"); the page asks first.
/// - Models that cannot see the screen are listed but cannot be chosen.
/// - Removing a key or signing out withdraws the agreement and forgets the
///   models of that vendor.
@MainActor @Observable
public final class ModelsModel {
    /// A vendor as one card on the page. Vendors with a China and an
    /// international service share one card.
    public struct VendorCard: Hashable, Sendable, Identifiable {
        public enum Group: String, Hashable, Sendable, CaseIterable {
            case international, china, local
            /// OpenAI-compatible servers at addresses the user entered.
            case custom
        }

        public let id: String
        public let group: Group
        /// The services of the card: one, or the China and international ones.
        public let vendors: [VendorDescriptor]

        public var needsRegion: Bool { vendors.count > 1 }
        public var verified: Bool { vendors.contains(where: \.verified) }

        public func name(_ language: AppLanguage) -> String {
            guard let first = vendors.first else { return id }
            let full = first.names.name(for: language)
            guard needsRegion else { return full }
            // "Qwen (China)" names the family "Qwen".
            for open in [" (", "（"] {
                if let r = full.range(of: open) { return String(full[..<r.lowerBound]) }
            }
            return full
        }
    }

    /// What using a model needs first.
    public enum UseAnswer: Equatable, Sendable {
        case done
        /// Ask the user, showing `vendor`'s name and address, then call `agreeAndUse`.
        case needsConsent(ConsentScope)
        /// It cannot see the screen.
        case cannotSeeScreen
    }

    public enum Role: Hashable, Sendable {
        case task, judge
    }

    public private(set) var cards: [VendorCard]
    /// Saved keys by vendor id (what may be shown of them).
    public private(set) var keys: [String: KeyHint] = [:]
    /// Vendors connected without a key: local servers that need none
    /// (`VendorAuth.required` false), checked once and agreed to.
    public private(set) var keyless: Set<String> = []
    /// Models by vendor id, read from each connected vendor.
    public private(set) var models: [String: [ModelOption]] = [:]
    /// Vendors being checked right now.
    public private(set) var checking: Set<String> = []
    /// The last check of each vendor.
    public private(set) var lastCheck: [String: KeyCheckResult] = [:]
    public private(set) var chatGPT: ChatGPTStatus?
    /// Why the last ChatGPT action failed, as a string-table key.
    public private(set) var chatGPTProblem: String?
    /// The revocation was not confirmed after signing out: tell the user
    /// they can disconnect the app in ChatGPT's settings.
    public private(set) var chatGPTRevocationUnconfirmed = false
    /// The keychain could not be read or written.
    public private(set) var keychainFailed = false

    @ObservationIgnored public let catalog: VendorCatalog
    @ObservationIgnored public let settings: SettingsModel
    @ObservationIgnored let vault: any KeyVault
    @ObservationIgnored let consents: ConsentStore
    @ObservationIgnored let checker: APIKeyCheck
    @ObservationIgnored public let chatGPTAccess: (any ChatGPTAccess)?

    /// Every vendor of the table with a fixed address, by card. A vendor
    /// with a China and an international service is one card. Servers at
    /// addresses the user entered are listed apart (`customCards`).
    public static let shownCards: [(id: String, group: VendorCard.Group, vendors: [String])] = [
        ("openai", .international, ["openai"]),
        ("anthropic", .international, ["anthropic"]),
        ("gemini", .international, ["gemini"]),
        ("openrouter", .international, ["openrouter"]),
        ("xai", .international, ["xai"]),
        ("mistral", .international, ["mistral"]),
        ("qwen", .china, ["qwen-cn", "qwen-intl"]),
        ("doubao", .china, ["doubao"]),
        ("zhipu", .china, ["zhipu-cn", "zhipu-intl"]),
        ("kimi", .china, ["kimi-cn", "kimi-intl"]),
        ("deepseek", .china, ["deepseek"]),
        ("minimax", .china, ["minimax-cn", "minimax-intl"]),
        ("ollama", .local, ["ollama"]),
        ("lmstudio", .local, ["lmstudio"]),
    ]

    public init(
        catalog: VendorCatalog, settings: SettingsModel, vault: any KeyVault, consents: ConsentStore,
        wire: any NetworkWire, chatGPT: (any ChatGPTAccess)?, log: AppLog? = nil
    ) {
        self.catalog = catalog
        self.settings = settings
        self.vault = vault
        self.consents = consents
        checker = APIKeyCheck(consents: consents, wire: wire, log: log)
        chatGPTAccess = chatGPT
        cards = Self.shownCards.compactMap { c in
            let vendors = c.vendors.compactMap { catalog[$0] }
            return vendors.isEmpty ? nil : VendorCard(id: c.id, group: c.group, vendors: vendors)
        }
        reloadKeys()
    }

    // MARK: - Custom servers

    /// The servers at addresses the user entered, one card each.
    public var customCards: [VendorCard] {
        settings.settings.customEndpoints.compactMap { e in
            catalog.custom(e).map { VendorCard(id: $0.id, group: .custom, vendors: [$0]) }
        }
    }

    /// The vendor table's cards and the user's own servers.
    public var allCards: [VendorCard] { cards + customCards }

    /// Why a server at an address the user entered was not added.
    public enum CustomProblem: Hashable, Sendable {
        /// The address breaks the address rules (https unless on this Mac, ...).
        case address(ServiceAddress.Problem)
        /// `AppSettings.customEndpointLimit` servers are kept already.
        case full
        /// The server did not answer as an OpenAI-compatible one.
        case check(KeyCheckFailure)
    }

    /// Adds an OpenAI-compatible server at `address`: the address must be
    /// https (plain http only on this Mac), and the server must list its
    /// models before anything is kept. Checking records the user's
    /// agreement to contacting that address, as for a key (the form says
    /// so); sending task content to it is asked separately when one of its
    /// models is chosen. A key, when typed, goes to the keychain.
    @discardableResult
    public func addCustom(address: String, name: String, key typed: String, seesImages: Bool = true) async
        -> CustomProblem?
    {
        let endpoint = CustomEndpoint(
            address: address.trimmingCharacters(in: .whitespacesAndNewlines),
            name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64)), seesImages: seesImages)
        do {
            _ = try catalog.custom(address: endpoint.address, protocol: .chatCompletions, name: endpoint.name)
        } catch {
            switch error {
            case .address(let p): return .address(p)
            case .unsupportedProtocol: return .address(.unsupportedScheme)
            }
        }
        guard let vendor = catalog.custom(endpoint) else { return .address(.notAnAddress) }
        let known = settings.settings.customEndpoints.contains { catalog.custom($0)?.id == vendor.id }
        if !known, settings.settings.customEndpoints.count >= AppSettings.customEndpointLimit { return .full }
        let result = await connect(vendor, typed: typed)
        if let f = result.failure { return .check(f) }
        // The same server under another spelling of its address is kept once.
        settings.removeCustomEndpoint(address: endpoint.address)
        for e in settings.settings.customEndpoints where catalog.custom(e)?.id == vendor.id {
            settings.removeCustomEndpoint(address: e.address)
        }
        settings.addCustomEndpoint(endpoint)
        reloadKeys()
        return nil
    }

    /// The address a custom vendor was added with.
    private func customEndpoint(of vendorID: String) -> CustomEndpoint? {
        settings.settings.customEndpoints.first { catalog.custom($0)?.id == vendorID }
    }

    // MARK: - Keys

    /// Reads which vendors have a saved key, and which local servers are
    /// connected without one.
    public func reloadKeys() {
        do {
            keys = try vault.savedKeys()
            keychainFailed = false
        } catch {
            keys = [:]
            keychainFailed = true
        }
        var connected: Set<String> = []
        for card in allCards {
            for v in card.vendors where !v.auth.required && keys[v.id] == nil {
                if let scope = contactScope(v), consents.check(scope).isGranted { connected.insert(v.id) }
            }
        }
        keyless = connected
    }

    /// Whether `vendor` works without a key (a local server).
    public nonisolated static func keyOptional(_ vendor: VendorDescriptor) -> Bool {
        !vendor.auth.required
    }

    /// Contacting a vendor at all (checking a key, listing models): no
    /// content of the user's.
    private func contactScope(_ v: VendorDescriptor) -> ConsentScope? {
        v.baseURL.map { ConsentScope(vendor: v.id, address: $0, categories: []) }
    }

    /// Connected: a saved key, or a local server connected without one.
    public func isConnected(_ vendorID: String) -> Bool {
        keys[vendorID] != nil || keyless.contains(vendorID)
    }

    public func vendor(_ id: String) -> VendorDescriptor? {
        if id == chatGPTAccess?.apiVendor.id { return chatGPTAccess?.apiVendor }
        if let v = catalog[id] { return v.isTemplate ? nil : v }
        return customEndpoint(of: id).flatMap(catalog.custom)
    }

    /// The connected service of a card, if any.
    public func connectedVendor(of card: VendorCard) -> VendorDescriptor? {
        card.vendors.first { isConnected($0.id) }
    }

    /// Checks `typed` for `vendorID` and saves it when it works. Checking
    /// records the user's agreement to contacting the vendor (the form says
    /// so next to the button that starts it). A local server that needs no
    /// key connects with nothing typed; a token typed for it is checked
    /// and kept like a key.
    @discardableResult
    public func addKey(_ typed: String, for vendorID: String) async -> KeyCheckResult {
        guard let vendor = vendor(vendorID) else { return .failed(.other(detail: "vendor")) }
        return await connect(vendor, typed: typed)
    }

    /// Checks `vendor` with `typed` (nothing typed for a server that needs
    /// no key) and keeps the key when it works.
    private func connect(_ vendor: VendorDescriptor, typed: String) async -> KeyCheckResult {
        let vendorID = vendor.id
        guard vendor.baseURL != nil, let contact = contactScope(vendor) else {
            return .failed(.other(detail: "vendor"))
        }
        let secret: Secret?
        if Self.keyOptional(vendor), typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            secret = nil
        } else {
            do {
                secret = try Secret(typed)
            } catch {
                let result = KeyCheckResult.failed(.notAKey(error))
                lastCheck[vendorID] = result
                return result
            }
        }
        let agreedBefore = consents.check(contact).isGranted
        consents.grant(contact)
        checking.insert(vendorID)
        defer { checking.remove(vendorID) }
        let result = await checker.check(vendor, key: secret)
        lastCheck[vendorID] = result
        guard case .connected(let list, let probed) = result else {
            // A server that did not answer is not left looking connected.
            if secret == nil, !agreedBefore, keys[vendorID] == nil { consents.revoke(vendor: vendorID) }
            return result
        }
        if let secret {
            do {
                try vault.save(secret, for: vendorID)
            } catch {
                keychainFailed = true
                let failed = KeyCheckResult.failed(.other(detail: "keychain"))
                lastCheck[vendorID] = failed
                return failed
            }
        }
        // The other service of the same vendor (China / international) keeps
        // its own key; nothing else changes.
        models[vendorID] = list
        reloadKeys()
        _ = probed
        return result
    }

    /// Checks the saved key again.
    @discardableResult
    public func recheck(_ vendorID: String) async -> KeyCheckResult {
        guard let vendor = vendor(vendorID) else { return .failed(.other(detail: "vendor")) }
        checking.insert(vendorID)
        defer { checking.remove(vendorID) }
        let current = [settings.settings.taskModel, settings.settings.judgeModel].compactMap { $0 }
            .first { $0.vendor == vendorID }?.model
        let result = await checker.check(vendor, key: nil, credentials: vault, preferred: current)
        lastCheck[vendorID] = result
        if case .connected(let list, _) = result { models[vendorID] = list }
        return result
    }

    /// Deletes the key, withdraws the agreement to the vendor and stops
    /// using its models.
    public func removeKey(_ vendorID: String) {
        if keys[vendorID] != nil {
            do {
                try vault.remove(vendor: vendorID)
            } catch {
                keychainFailed = true
                return
            }
        }
        consents.revoke(vendor: vendorID)
        settings.forgetModels(of: vendorID)
        if let custom = customEndpoint(of: vendorID) { settings.removeCustomEndpoint(address: custom.address) }
        models[vendorID] = nil
        lastCheck[vendorID] = nil
        reloadKeys()
    }

    /// Reads the model lists of connected vendors not read yet.
    public func loadModels() async {
        for vendorID in Set(keys.keys).union(keyless) where models[vendorID] == nil {
            guard let vendor = vendor(vendorID) else { continue }
            if case .success(let list) = await checker.models(vendor, credentials: vault) {
                models[vendorID] = list
            }
        }
        await refreshChatGPT()
    }

    // MARK: - Models in use

    /// Every model that can be picked, the ChatGPT plan first, then by card.
    public var options: [ModelOption] {
        var out: [ModelOption] = []
        if let access = chatGPTAccess { out += models[access.apiVendor.id] ?? [] }
        for card in allCards {
            for v in card.vendors where isConnected(v.id) {
                out += models[v.id] ?? fallbackOptions(v)
            }
        }
        return out
    }

    /// Until the list is read: the model in use and the ones the table knows.
    private func fallbackOptions(_ v: VendorDescriptor) -> [ModelOption] {
        var ids = v.visionHint.models
        for c in [settings.settings.taskModel, settings.settings.judgeModel].compactMap({ $0 }) where c.vendor == v.id {
            if !ids.contains(c.model) { ids.insert(c.model, at: 0) }
        }
        return ids.map {
            ModelOption(
                vendor: v.id, model: $0, displayName: $0,
                seesImages: ModelListReader.seesImages($0, raw: [:], hint: v.visionHint), verified: v.verified)
        }
    }

    /// The option for a saved choice, if it is still offered.
    public func option(for choice: ModelChoice?) -> ModelOption? {
        guard let choice else { return nil }
        return options.first { $0.vendor == choice.vendor && $0.model == choice.model }
    }

    /// Uses `option` for `role`, or says what is needed first.
    public func use(_ option: ModelOption, as role: Role) -> UseAnswer {
        guard option.seesImages else { return .cannotSeeScreen }
        if let scope = taskScope(for: option.vendor), !consents.check(scope).isGranted {
            return .needsConsent(scope)
        }
        apply(option.choice, as: role)
        return .done
    }

    /// The user agreed to `scope` in the "What gets sent" notice: records it
    /// and uses `option`.
    public func agreeAndUse(_ option: ModelOption, as role: Role, scope: ConsentScope) {
        guard option.seesImages, scope.vendor == option.vendor else { return }
        consents.grant(scope)
        apply(option.choice, as: role)
    }

    /// Quick checks back to "Same as Run tasks".
    public func useTaskModelForChecks() {
        settings.setJudgeModel(nil)
    }

    private func apply(_ choice: ModelChoice, as role: Role) {
        var choice = choice
        // A server the user entered is found again by its address.
        if let custom = customEndpoint(of: choice.vendor) { choice.endpoint = custom.address }
        switch role {
        case .task: settings.setTaskModel(choice)
        case .judge: settings.setJudgeModel(choice == settings.settings.taskModel ? nil : choice)
        }
    }

    // MARK: - Voice recognition

    /// What OpenAI recognition sends, as a consent scope; nil when the table
    /// has no OpenAI.
    public var openAIVoiceScope: ConsentScope? {
        vendor(OpenAITranscription.vendorID).flatMap(OpenAITranscription.scope(for:))
    }

    /// An OpenAI key is saved.
    public var hasOpenAIKey: Bool { keys[OpenAITranscription.vendorID] != nil }

    /// The user agreed to send recordings to OpenAI.
    public var openAIVoiceAgreed: Bool { openAIVoiceScope.map { consents.check($0).isGranted } ?? false }

    /// The user agreed in the "Send your recordings to OpenAI?" notice.
    public func agreeToOpenAIVoice() {
        if let scope = openAIVoiceScope { consents.grant(scope) }
    }

    // MARK: - Live conversations

    /// The realtime models a live conversation can use: those of vendors
    /// with a live backend whose key is saved. None has passed a real
    /// conversation yet, so each is marked unverified. What a conversation
    /// sends is agreed to when it starts, not here.
    public var liveOptions: [ModelOption] {
        LivePlan.vendors.flatMap { id -> [ModelOption] in
            guard keys[id] != nil, vendor(id) != nil else { return [] }
            return (LiveModels.known[id] ?? []).map {
                ModelOption(vendor: id, model: $0, displayName: $0, seesImages: true, verified: false)
            }
        }
    }

    /// The live model the user chose, if it is still offered; nil means
    /// automatic (the first vendor with a key, its default model).
    public var liveChoice: ModelOption? {
        guard let c = settings.settings.liveModel else { return nil }
        return liveOptions.first { $0.vendor == c.vendor && $0.model == c.model }
    }

    /// Uses `option` for live conversations; nil goes back to automatic.
    public func useForLive(_ option: ModelOption?) {
        if let option, !liveOptions.contains(option) { return }
        settings.setLiveModel(option?.choice)
    }

    /// What tasks send to `vendorID`, as a consent scope.
    public func taskScope(for vendorID: String) -> ConsentScope? {
        if let access = chatGPTAccess, vendorID == access.apiVendor.id {
            return access.consentScopes.first { $0.vendor == vendorID }
        }
        guard let v = vendor(vendorID), let base = v.baseURL else { return nil }
        return ConsentScope(vendor: v.id, address: base, categories: ConsentCategory.task)
    }

    // MARK: - ChatGPT plan

    public func refreshChatGPT() async {
        guard let access = chatGPTAccess else { return }
        do {
            chatGPT = try await access.status()
        } catch {
            chatGPT = nil
            chatGPTProblem = Self.problemKey(error)
            return
        }
        if case .ready = chatGPT, models[access.apiVendor.id] == nil {
            if let list = try? await access.models() {
                let verified = access.apiVendor.verified
                models[access.apiVendor.id] = list.map {
                    ModelOption(
                        vendor: access.apiVendor.id, model: $0.slug, displayName: $0.displayName, seesImages: true,
                        verified: verified)
                }
            }
        }
    }

    /// Whether signing in first needs the user's agreement (the sign-in
    /// server and the plan's model API).
    public var chatGPTNeedsConsent: Bool {
        guard let access = chatGPTAccess else { return false }
        return access.consentScopes.contains { !consents.check($0).isGranted }
    }

    /// Signs in through the browser. Call only after the user agreed to
    /// `consentScopes` (`agreeToChatGPT`).
    public func signInToChatGPT(
        _ target: ChatGPTLoginTarget = .automatic, page: CallbackPage,
        openBrowser: @escaping @Sendable (URL) async throws -> Void
    ) async {
        guard let access = chatGPTAccess, !chatGPTNeedsConsent else { return }
        chatGPTProblem = nil
        chatGPTRevocationUnconfirmed = false
        chatGPT = .signingIn
        do {
            let outcome = try await access.login(target, page: page, timeout: .seconds(300), openBrowser: openBrowser)
            models[access.apiVendor.id] = nil
            await refreshChatGPT()
            if outcome.planUsageEnabled, settings.settings.taskModel == nil,
                let first = models[access.apiVendor.id]?.first
            {
                settings.setTaskModel(first.choice)
            }
        } catch {
            if !(error is CancellationError) { chatGPTProblem = Self.problemKey(error) }
            await refreshChatGPT()
        }
    }

    /// The user agreed to what the ChatGPT plan sends.
    public func agreeToChatGPT() {
        for scope in chatGPTAccess?.consentScopes ?? [] { consents.grant(scope) }
    }

    public func cancelChatGPTSignIn() async {
        await chatGPTAccess?.cancelLogin()
    }

    /// Signs out, withdraws the agreement and stops using the plan's models.
    public func signOutOfChatGPT() async {
        guard let access = chatGPTAccess else { return }
        do {
            let outcome = try await access.logout()
            chatGPTRevocationUnconfirmed = outcome.hadSession && !outcome.revocationConfirmed
        } catch {
            chatGPTProblem = Self.problemKey(error)
        }
        for scope in access.consentScopes { consents.revoke(vendor: scope.vendor) }
        settings.forgetModels(of: access.apiVendor.id)
        models[access.apiVendor.id] = nil
        await refreshChatGPT()
    }

    /// A string-table key for what went wrong, never the error's own text.
    nonisolated static func problemKey(_ error: any Error) -> String {
        if let e = error as? ChatGPTError {
            switch e.reason {
            case .network: return "settings.models.chatgpt.problem.network"
            case .loginInProgress: return "settings.models.chatgpt.problem.inProgress"
            case .loginTimedOut: return "settings.models.chatgpt.problem.timedOut"
            case .authorizationDenied, .loginCancelled: return "settings.models.chatgpt.problem.denied"
            case .browserFailed, .listenerFailed: return "settings.models.chatgpt.problem.browser"
            case .userNotEligible: return "settings.models.chatgpt.problem.notEligible"
            default: return "settings.models.chatgpt.problem.other"
            }
        }
        if error is TransportRefusal { return "settings.models.chatgpt.problem.consent" }
        if let p = error as? ProviderError, p.kind == .network { return "settings.models.chatgpt.problem.network" }
        return "settings.models.chatgpt.problem.other"
    }
}
