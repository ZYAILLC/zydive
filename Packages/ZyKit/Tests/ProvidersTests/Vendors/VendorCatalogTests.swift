import AppCore
import Foundation
import Testing

@testable import Providers

/// The vendor table ships one file per vendor, covers every vendor the app
/// offers, and every entry starts unverified.
@Suite struct VendorCatalogTests {
    /// id: (protocol, base address)
    static let expected: [String: (WireProtocol, String)] = [
        "openai": (.responses, "https://api.openai.com/v1"),
        "anthropic": (.anthropicMessages, "https://api.anthropic.com/v1"),
        "gemini": (.geminiGenerateContent, "https://generativelanguage.googleapis.com/v1beta"),
        "openrouter": (.chatCompletions, "https://openrouter.ai/api/v1"),
        "xai": (.responses, "https://api.grok.com/v1"),
        "mistral": (.chatCompletions, "https://api.mistral.ai/v1"),
        "qwen-cn": (.chatCompletions, "https://dashscope.aliyuncs.com/compatible-mode/v1"),
        "qwen-intl": (.chatCompletions, "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"),
        "doubao": (.chatCompletions, "https://ark.cn-beijing.volces.com/api/v3"),
        "zhipu-cn": (.chatCompletions, "https://open.bigmodel.cn/api/paas/v4"),
        "zhipu-intl": (.chatCompletions, "https://api.z.ai/api/paas/v4"),
        "kimi-cn": (.chatCompletions, "https://api.moonshot.cn/v1"),
        "kimi-intl": (.chatCompletions, "https://api.moonshot.ai/v1"),
        "deepseek": (.chatCompletions, "https://api.deepseek.com"),
        "minimax-cn": (.chatCompletions, "https://api.minimax.cn/v1"),
        "minimax-intl": (.chatCompletions, "https://api.minimax.io/v1"),
        "ollama": (.chatCompletions, "http://localhost:11434/v1"),
        "lmstudio": (.chatCompletions, "http://localhost:1234/v1"),
    ]

    @Test func everyVendorIsThereWithItsProtocolAndAddress() throws {
        let catalog = try VendorCatalog.bundled()
        #expect(Set(catalog.vendors.keys) == Set(Self.expected.keys).union(["custom"]))
        for (id, (wire, address)) in Self.expected {
            let v = try #require(catalog[id])
            #expect(v.wireProtocol == wire, "\(id)")
            #expect(v.baseURL?.normalized == address, "\(id)")
        }
    }

    @Test func everyEntryIsUnverifiedAndComplete() throws {
        for v in try VendorCatalog.bundled().vendors.values {
            #expect(v.verified == false, "\(v.id) has not passed the acceptance tasks")
            #expect(!v.names.en.isEmpty && !v.names.zhHans.isEmpty)
            #expect(VendorDocsTests.isDay(v.checkedOn) && v.checkedOn >= "2026-12-17", "\(v.id): \(v.checkedOn)")
            if !v.isTemplate { #expect(v.docsURL?.scheme == "https", "\(v.id)") }
        }
    }

    @Test func regionalVendorsComeInPairsAndKeysAreTiedToTheirRegion() throws {
        let catalog = try VendorCatalog.bundled()
        for family in ["qwen", "zhipu", "kimi", "minimax"] {
            #expect(catalog["\(family)-cn"]?.region == .cn)
            #expect(catalog["\(family)-intl"]?.region == .intl)
        }
        #expect(catalog["doubao"]?.region == .cn)
        #expect(catalog["ollama"]?.region == .local)
        #expect(catalog["ollama"]?.isOnThisMac == true)
        #expect(catalog["openai"]?.isOnThisMac == false)
    }

    @Test func authAndHintsFollowTheTable() throws {
        let catalog = try VendorCatalog.bundled()
        #expect(catalog["anthropic"]?.auth.scheme == .xAPIKey)
        #expect(catalog["gemini"]?.auth.scheme == .xGoogAPIKey)
        #expect(catalog["ollama"]?.auth == VendorAuth(scheme: .none, required: false))
        #expect(catalog["openai"]?.auth == VendorAuth(scheme: .bearer, required: true))
        #expect(catalog["doubao"]?.modelsEndpoint == nil)
        #expect(catalog["zhipu-cn"]?.modelsEndpoint == nil)
        #expect(catalog["openrouter"]?.modelsEndpoint == "/models?input_modalities=text,image")
        #expect(catalog["xai"]?.modelsEndpoint == "/language-models")
        #expect(catalog["gemini"]?.coordinates.space(for: "gemini-3-flash") == .normalized1000)
        #expect(catalog["qwen-cn"]?.coordinates.space(for: "qwen3-vl-plus") == .normalized999)
        #expect(catalog["qwen-cn"]?.coordinates.space(for: "qwen4-max") == .measure)
        #expect(catalog["doubao"]?.limits.tools == false)
        #expect(catalog["deepseek"]?.limits.maxImageTokens == 1024)
        #expect(catalog["kimi-cn"]?.limits.imageURLs == false)
        #expect(catalog["zhipu-cn"]?.limits.dataURIPrefix == nil)
        #expect(catalog["qwen-intl"]?.thinking.minimum(for: "qwen4-max") == .object(["enable_thinking": .bool(false)]))
        let gemini = try #require(catalog["gemini"]?.thinking)
        #expect(gemini.minimum(for: "gemini-2.5-flash") == .object(["generationConfig": .object(["thinkingConfig": .object(["thinkingBudget": .number(0)])])]))
        #expect(gemini.minimum(for: "gemini-3.8-flash") == .object(["generationConfig": .object(["thinkingConfig": .object(["thinkingLevel": .string("low")])])]))
        #expect(gemini.minimum(for: "gemini-3-flash") == .object(["generationConfig": .object(["thinkingConfig": .object(["thinkingLevel": .string("minimal")])])]))
    }

    @Test func aDescriptorSurvivesAnEncodeDecodeRoundTrip() throws {
        for v in try VendorCatalog.bundled().vendors.values {
            let again = try JSONDecoder().decode(VendorDescriptor.self, from: JSONEncoder().encode(v))
            #expect(again == v, "\(v.id)")
        }
    }

    // MARK: Custom addresses

    @Test(arguments: [
        "https://llm.example.com/v1", "http://localhost:8080/v1", "http://127.0.0.1:8000/v1", "http://[::1]:9000/v1",
    ])
    func customAddressesMayBeHTTPSOrThisMac(address: String) throws {
        let v = try bundledCatalog.custom(address: address, protocol: .chatCompletions, name: "My server")
        #expect(v.id.hasPrefix(VendorCatalog.customPrefix))
        #expect(v.region == .custom)
        #expect(v.names.en == "My server")
        #expect(v.auth == VendorAuth(scheme: .bearer, required: false))
        #expect(v.verified == false)
        #expect(v.coordinates.space == .calibrate)
    }

    @Test(arguments: [
        ("http://llm.example.com/v1", ServiceAddress.Problem.plainHTTPNotLocal),
        ("http://192.168.0.10:11434/v1", .plainHTTPNotLocal),
        ("http://10.0.0.1/v1", .plainHTTPNotLocal),
        ("http://127.0.0.2/v1", .plainHTTPNotLocal),
        ("http://localhost.evil.example/v1", .plainHTTPNotLocal),
        ("http://localhost:pass@evil.example/v1", .hasCredentials),
        ("https://llm.example.com/v1?api_key=1", .hasQueryOrFragment),
        ("ftp://llm.example.com", .unsupportedScheme),
        ("llm.example.com", .notAnAddress),
    ])
    func customAddressesBreakingTheHTTPSRuleAreRefused(address: String, problem: ServiceAddress.Problem) {
        #expect(throws: VendorCatalog.CustomProblem.address(problem)) {
            try bundledCatalog.custom(address: address, protocol: .chatCompletions)
        }
    }

    @Test func aCustomVendorSpeaksOnlyTheProtocolsTheTemplateOffers() throws {
        let anthropic = try bundledCatalog.custom(address: "https://proxy.example.com/anthropic", protocol: .anthropicMessages)
        #expect(anthropic.auth.scheme == .xAPIKey)
        #expect(throws: VendorCatalog.CustomProblem.unsupportedProtocol(.geminiGenerateContent)) {
            try bundledCatalog.custom(address: "https://proxy.example.com", protocol: .geminiGenerateContent)
        }
    }

    @Test func theCustomIDFollowsTheAddressInNormalForm() throws {
        let a = try bundledCatalog.custom(address: "https://LLM.example.com:443/v1/", protocol: .chatCompletions)
        let b = try bundledCatalog.custom(address: "https://llm.example.com/v1", protocol: .chatCompletions)
        let c = try bundledCatalog.custom(address: "https://llm.example.com/v1", protocol: .anthropicMessages)
        #expect(a.id == b.id)
        #expect(a.id != c.id)
        #expect(a.id.count == VendorCatalog.customPrefix.count + 8)
        #expect(KeychainStore.isValidVendor(a.id))
    }

    // MARK: Broken tables

    func catalog(with files: [String: String]) throws -> VendorCatalog {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let bundled = try VendorCatalog.bundledFolder()
        for name in try FileManager.default.contentsOfDirectory(atPath: bundled.path) where name.hasSuffix(".json") {
            try FileManager.default.copyItem(at: bundled.appending(path: name), to: folder.url.appending(path: name))
        }
        for (name, text) in files {
            try Data(text.utf8).write(to: folder.url.appending(path: name))
        }
        return try VendorCatalog.load(folder: folder.url)
    }

    func bundledText(_ name: String) throws -> String {
        try String(contentsOf: VendorCatalog.bundledFolder().appending(path: name), encoding: .utf8)
    }

    @Test func aFileWithPlainHTTPToARemoteHostIsRefused() throws {
        var openai = try bundledText("openai.json")
        openai = openai.replacingOccurrences(of: "https://api.openai.com/v1", with: "http://api.openai.com/v1")
        #expect(throws: VendorCatalog.Problem.self) { try catalog(with: ["openai.json": openai]) }
    }

    @Test func aFileWhoseIDDiffersFromItsNameIsRefused() throws {
        let openai = try bundledText("openai.json")
        #expect(throws: VendorCatalog.Problem.self) { try catalog(with: ["openai-copy.json": openai]) }
    }

    @Test func theUnchangedTableLoadsFromACopy() throws {
        #expect(try catalog(with: [:]).vendors.count == 19)
    }
}

