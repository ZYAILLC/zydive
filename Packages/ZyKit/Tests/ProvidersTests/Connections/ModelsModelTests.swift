import AppCore
import Foundation
import Synchronization
import Testing

@testable import Providers

/// Keys in memory.
final class MemoryVault: KeyVault {
    private let keys = Mutex<[String: Secret]>([:])
    let failSaving = Mutex(false)

    func save(_ secret: Secret, for vendor: String) throws(KeychainError) {
        if failSaving.withLock({ $0 }) { throw .status(-25308) }
        keys.withLock { $0[vendor] = secret }
    }

    func savedKeys() throws(KeychainError) -> [String: KeyHint] {
        keys.withLock { $0.mapValues(\.hint) }
    }

    func remove(vendor: String) throws(KeychainError) {
        _ = keys.withLock { $0.removeValue(forKey: vendor) }
    }

    func credential(for vendor: String) async throws -> Secret? {
        keys.withLock { $0[vendor] }
    }
}

/// The ChatGPT plan without a browser or a server.
final class FakeChatGPT: ChatGPTAccess {
    let state = Mutex<ChatGPTStatus>(.signedOut(remembered: nil))
    let loginResult = Mutex<Result<Bool, ChatGPTError>>(.success(true))
    let logins = Mutex(0)
    let logouts = Mutex(0)
    let endpoints = ChatGPTEndpoints.production

    static let account = ChatGPTAccountSummary(
        key: ChatGPTAccountKey(clientID: "oaiapp_test", subject: "user-1"), email: "someone@example.com",
        planUsageEnabled: true)

    func status() async throws -> ChatGPTStatus { state.withLock { $0 } }

    func login(
        _ target: ChatGPTLoginTarget, page: CallbackPage, timeout: Duration,
        openBrowser: @Sendable (URL) async throws -> Void
    ) async throws -> ChatGPTLoginOutcome {
        logins.withLock { $0 += 1 }
        switch loginResult.withLock({ $0 }) {
        case .failure(let e): throw e
        case .success(let enabled):
            let summary = ChatGPTAccountSummary(key: Self.account.key, email: Self.account.email, planUsageEnabled: enabled)
            state.withLock { $0 = enabled ? .ready(summary) : .planUsageNotEnabled(summary) }
            return ChatGPTLoginOutcome(account: summary, newRegistration: true)
        }
    }

    func cancelLogin() async {}

    func logout() async throws -> ChatGPTLogoutOutcome {
        logouts.withLock { $0 += 1 }
        state.withLock { $0 = .signedOut(remembered: Self.account) }
        return ChatGPTLogoutOutcome(hadSession: true, revocationConfirmed: false)
    }

    func models() async throws -> [ChatGPTModel] {
        [ChatGPTModel(slug: "gpt-6.1-terra", displayName: "GPT-6.1 Terra")]
    }

    var consentScopes: [ConsentScope] { endpoints.consentScopes() }
    var apiVendor: VendorDescriptor { endpoints.apiVendor }
}

/// Records nothing: the Models page tests look at the saved settings.
@MainActor
final class SilentEffects: SettingsEffectSink {
    func apply(_ effect: SettingsEffect) -> [ShortcutNotice] { [] }
}

@MainActor
final class NoSystem: SettingsSystem {
    var opensAtLogin = false
    func setOpensAtLogin(_ on: Bool) -> Bool { on }
    func shortcutState() -> SystemShortcutState { SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 1) }
}

@MainActor
struct ModelsHarness {
    let store = SettingsStore(backend: MemorySettingsBackend())
    let settings: SettingsModel
    let consents: ConsentStore
    let vault = MemoryVault()
    let chatGPT = FakeChatGPT()
    let wire: ScriptedWire
    let model: ModelsModel

    init(_ replies: [ScriptedWire.Reply] = []) {
        settings = SettingsModel(store: store, reactor: SettingsReactor(sink: SilentEffects()), system: NoSystem())
        consents = ConsentStore(settings: store)
        wire = ScriptedWire(replies)
        model = ModelsModel(
            catalog: bundledCatalog, settings: settings, vault: vault, consents: consents, wire: wire, chatGPT: chatGPT)
    }

    func card(_ id: String) -> ModelsModel.VendorCard? { model.cards.first { $0.id == id } }

    static let page = CallbackPage(successTitle: "ok", successBody: "ok", failureTitle: "no", failureBody: "no", language: "en")
}

@MainActor @Suite struct ModelsModelTests {
    static let key = "sk-test-0123456789abcdef"

    @Test func everyVendorWithAnAddressIsShownGroupedByWhereItRuns() throws {
        let h = ModelsHarness()
        #expect(
            h.model.cards.map(\.id) == [
                "openai", "anthropic", "gemini", "openrouter", "xai", "mistral", "qwen", "doubao", "zhipu", "kimi",
                "deepseek", "minimax", "ollama", "lmstudio",
            ])
        // Every vendor file but the custom template is on a card, once.
        let listed = h.model.cards.flatMap(\.vendors).map(\.id)
        #expect(Set(listed).count == listed.count)
        let all = Set(bundledCatalog.vendors.values.filter { !$0.isTemplate }.map(\.id))
        #expect(Set(listed) == all)
        #expect(h.model.cards.filter { $0.group == .local }.map(\.id) == ["ollama", "lmstudio"])
        let protocols = Set(h.model.cards.flatMap(\.vendors).map(\.wireProtocol))
        #expect(protocols == [.responses, .anthropicMessages, .geminiGenerateContent, .chatCompletions])
        let qwen = try #require(h.card("qwen"))
        #expect(qwen.needsRegion)
        #expect(qwen.name(.english) == "Qwen")
        #expect(qwen.name(.simplifiedChinese) == "通义千问")
        for family in ["zhipu", "kimi", "minimax"] {
            #expect(h.card(family)?.needsRegion == true, "\(family) has a China and an international service")
        }
        #expect(h.model.cards.allSatisfy { !$0.verified }, "nothing is verified yet: every card says so")
    }

    @Test func aLocalServerConnectsWithoutAKeyAndIsForgottenWhenRemoved() async throws {
        let h = ModelsHarness([.json(200, #"{"data":[{"id":"qwen3-vl:8b"}]}"#), .json(200, "{}")])
        let result = await h.model.addKey("  ", for: "ollama")
        guard case .connected = result else {
            Issue.record("\(result)")
            return
        }
        #expect(h.model.keys["ollama"] == nil, "nothing goes to the keychain")
        #expect(h.model.isConnected("ollama"))
        #expect(h.model.connectedVendor(of: try #require(h.card("ollama")))?.id == "ollama")
        #expect(h.model.options.map(\.id) == ["ollama/qwen3-vl:8b"])
        let sent = h.wire.requests.map(\.urlRequest)
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil }, "no key, no header")
        #expect(sent.first?.url?.absoluteString == "http://localhost:11434/v1/models")
        // Still connected after the page is opened again.
        let again = ModelsModel(
            catalog: bundledCatalog, settings: h.settings, vault: h.vault, consents: h.consents, wire: h.wire,
            chatGPT: nil)
        #expect(again.isConnected("ollama"))
        h.model.removeKey("ollama")
        #expect(!h.model.isConnected("ollama"))
        #expect(!h.model.keychainFailed)
        #expect(h.consents.records.allSatisfy { $0.vendor != "ollama" })
    }

    @Test func aLocalServerThatDoesNotAnswerIsNotLeftConnected() async throws {
        let h = ModelsHarness([.fail(URLError(.cannotConnectToHost))])
        let result = await h.model.addKey("", for: "ollama")
        #expect(result.failure == .network)
        #expect(!h.model.isConnected("ollama"))
        #expect(h.consents.records.allSatisfy { $0.vendor != "ollama" })
    }

    @Test func aTokenTypedForALocalServerIsCheckedAndKept() async throws {
        let h = ModelsHarness([.json(200, #"{"data":[{"id":"qwen3-vl-8b"}]}"#), .json(200, "{}")])
        let result = await h.model.addKey(Self.key, for: "lmstudio")
        guard case .connected = result else {
            Issue.record("\(result)")
            return
        }
        #expect(h.model.keys["lmstudio"]?.lastFour == "cdef")
        #expect(h.wire.requests.first?.urlRequest.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.key)")
    }

    @Test func aVendorThatNeedsAKeyStillRefusesAnEmptyOne() async {
        let h = ModelsHarness()
        let result = await h.model.addKey("", for: "deepseek")
        guard case .failed(.notAKey) = result else {
            Issue.record("\(result)")
            return
        }
        #expect(h.wire.requests.isEmpty)
    }

    @Test func aKeyThatWorksIsSavedAndItsModelsOffered() async {
        let h = ModelsHarness([.json(200, APIKeyCheckTests.qwenModels), .json(200, "{}")])
        let result = await h.model.addKey("  \(Self.key)\n", for: "qwen-intl")
        guard case .connected = result else {
            Issue.record("\(result)")
            return
        }
        #expect(h.model.keys["qwen-intl"]?.lastFour == "cdef")
        #expect(h.model.keys["qwen-cn"] == nil, "the China service keeps its own key")
        #expect(h.model.connectedVendor(of: h.card("qwen")!)?.id == "qwen-intl")
        #expect(h.model.options.map(\.model) == ["qwen3-vl-plus", "qwen4-max", "qwen-turbo"])
        // Checking recorded the agreement to contacting the vendor, nothing more.
        let base = vendor("qwen-intl").baseURL!
        #expect(h.consents.check(ConsentScope(vendor: "qwen-intl", address: base, categories: [])).isGranted)
        #expect(!h.consents.check(ConsentScope(vendor: "qwen-intl", address: base, categories: ConsentCategory.task)).isGranted)
    }

    @Test func aKeyThatFailsIsNotSaved() async {
        let h = ModelsHarness([.json(401, #"{"error":{"code":"invalid_api_key"}}"#)])
        let result = await h.model.addKey(Self.key, for: "openai")
        #expect(result == .failed(.wrongKey))
        #expect(h.model.keys.isEmpty)
        #expect(h.model.lastCheck["openai"] == .failed(.wrongKey))
        // Typing a sentence instead of a key fails before anything is sent.
        let typed = await h.model.addKey("my key is abc", for: "openai")
        #expect(typed == .failed(.notAKey(.whiteSpaceInside)))
        #expect(h.wire.requests.count == 1)
    }

    @Test func aModelIsUsedOnlyAfterTheUserAgreesToWhatTasksSend() async throws {
        let h = ModelsHarness([.json(200, APIKeyCheckTests.qwenModels), .json(200, "{}")])
        await h.model.addKey(Self.key, for: "qwen-cn")
        let vl = try #require(h.model.options.first { $0.model == "qwen3-vl-plus" })
        guard case .needsConsent(let scope) = h.model.use(vl, as: .task) else {
            Issue.record("must ask first")
            return
        }
        #expect(scope.categories == ConsentCategory.task)
        #expect(h.settings.settings.taskModel == nil)

        h.model.agreeAndUse(vl, as: .task, scope: scope)
        #expect(h.settings.settings.taskModel == ModelChoice(vendor: "qwen-cn", model: "qwen3-vl-plus"))
        // Agreed once: the next model of the same vendor needs no question.
        let max = try #require(h.model.options.first { $0.model == "qwen4-max" })
        #expect(h.model.use(max, as: .judge) == .done)
        #expect(h.settings.settings.judgeModel == ModelChoice(vendor: "qwen-cn", model: "qwen4-max"))
        // Same as the task model is stored as "same".
        #expect(h.model.use(vl, as: .judge) == .done)
        #expect(h.settings.settings.judgeModel == nil)
    }

    @Test func aModelThatCannotSeeTheScreenCannotBeUsed() async throws {
        let h = ModelsHarness([.json(200, APIKeyCheckTests.qwenModels), .json(200, "{}")])
        await h.model.addKey(Self.key, for: "qwen-cn")
        let turbo = try #require(h.model.options.first { $0.model == "qwen-turbo" })
        #expect(!turbo.seesImages)
        #expect(h.model.use(turbo, as: .task) == .cannotSeeScreen)
        h.model.agreeAndUse(turbo, as: .task, scope: h.model.taskScope(for: "qwen-cn")!)
        #expect(h.settings.settings.taskModel == nil)
    }

    @Test func removingAKeyWithdrawsTheAgreementAndTheModels() async throws {
        let h = ModelsHarness([.json(200, APIKeyCheckTests.openAIModelsWithVision), .json(200, "{}")])
        await h.model.addKey(Self.key, for: "openai")
        let option = try #require(h.model.options.first)
        h.model.agreeAndUse(option, as: .task, scope: h.model.taskScope(for: "openai")!)
        #expect(h.settings.settings.taskModel?.vendor == "openai")

        h.model.removeKey("openai")
        #expect(h.model.keys["openai"] == nil)
        #expect(h.settings.settings.taskModel == nil)
        #expect(h.consents.records.allSatisfy { $0.vendor != "openai" })
        #expect(h.model.options.isEmpty)
    }

    @Test func chatGPTSignInAsksFirstThenUsesThePlan() async {
        let h = ModelsHarness()
        await h.model.refreshChatGPT()
        #expect(h.model.chatGPT == .signedOut(remembered: nil))
        #expect(h.model.chatGPTNeedsConsent)

        // Without the agreement nothing starts.
        await h.model.signInToChatGPT(page: ModelsHarness.page) { _ in }
        #expect(h.chatGPT.logins.withLock { $0 } == 0)

        h.model.agreeToChatGPT()
        #expect(!h.model.chatGPTNeedsConsent)
        await h.model.signInToChatGPT(page: ModelsHarness.page) { _ in }
        #expect(h.model.chatGPT == .ready(FakeChatGPT.account))
        #expect(h.settings.settings.taskModel == ModelChoice(vendor: "chatgpt", model: "gpt-6.1-terra"))
        #expect(h.model.options.first?.displayName == "GPT-6.1 Terra")
    }

    @Test func chatGPTWithoutPlanUsageIsKeptButNotUsed() async {
        let h = ModelsHarness()
        h.chatGPT.loginResult.withLock { $0 = .success(false) }
        h.model.agreeToChatGPT()
        await h.model.signInToChatGPT(page: ModelsHarness.page) { _ in }
        guard case .planUsageNotEnabled = h.model.chatGPT else {
            Issue.record("\(String(describing: h.model.chatGPT))")
            return
        }
        #expect(h.settings.settings.taskModel == nil)
    }

    @Test func chatGPTSignInProblemsAreNamedNotQuoted() async {
        let h = ModelsHarness()
        h.chatGPT.loginResult.withLock { $0 = .failure(ChatGPTError(.loginTimedOut)) }
        h.model.agreeToChatGPT()
        await h.model.signInToChatGPT(page: ModelsHarness.page) { _ in }
        #expect(h.model.chatGPTProblem == "settings.models.chatgpt.problem.timedOut")
    }

    @Test func signingOutForgetsThePlan() async {
        let h = ModelsHarness()
        h.model.agreeToChatGPT()
        await h.model.signInToChatGPT(page: ModelsHarness.page) { _ in }
        await h.model.signOutOfChatGPT()
        #expect(h.chatGPT.logouts.withLock { $0 } == 1)
        #expect(h.settings.settings.taskModel == nil)
        #expect(h.model.chatGPTNeedsConsent, "the agreement is withdrawn with the sign-in")
        #expect(h.model.chatGPTRevocationUnconfirmed)
        #expect(h.model.options.isEmpty)
    }
}

extension APIKeyCheckTests {
    static let openAIModelsWithVision = #"{"data":[{"id":"gpt-6.1"}]}"#
}

/// The ChatGPT problem keys the Models page shows exist in the settings table.
@Suite struct ModelsProblemKeyTests {
    @Test func everyProblemKeyIsInTheSettingsTable() throws {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "App/Resources/Strings/Settings.xcstrings")
        let doc = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(doc["strings"] as? [String: Any])
        var keys = Set<String>()
        for reason in ChatGPTError.Reason.allCases { keys.insert(ModelsModel.problemKey(ChatGPTError(reason))) }
        keys.insert(ModelsModel.problemKey(TransportRefusal.missingKey))
        keys.insert(ModelsModel.problemKey(ProviderError(.network)))
        keys.insert(ModelsModel.problemKey(CancellationError()))
        for key in keys { #expect(strings[key] != nil, "\(key) is missing") }
        #expect(keys.count >= 6)
    }
}
