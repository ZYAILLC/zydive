import AppCore
import Foundation
import Testing

@testable import Providers

/// The international and local vendor entries say what the vendors'
/// documentation said on the day they were checked: addresses, keys, model
/// lists, thinking fields and their allowed values. None of them has been
/// called with a key, so every entry stays unverified.
@Suite struct VendorDocsTests {
    /// Entries checked against the vendors' documentation together.
    static let checked = ["openai", "anthropic", "gemini", "openrouter", "xai", "mistral", "ollama", "lmstudio", "custom"]
    static let checkedOn = "2026-12-18"

    /// True for a real calendar day written `yyyy-MM-dd`.
    static func isDay(_ text: String) -> Bool {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd"
        format.isLenient = false
        guard text.utf8.count == 10, let day = format.date(from: text) else { return false }
        return format.string(from: day) == text
    }

    // MARK: Every file

    /// Keys each part of a file may have. The decoder skips unknown keys,
    /// so a misspelt one would silently fall back to a default.
    static let keys: [String: (required: Set<String>, optional: Set<String>)] = [
        "": (
            [
                "id", "names", "region", "protocol", "baseURL", "auth", "modelsEndpoint", "visionHint", "coordinates",
                "thinking", "limits", "docsURL", "verified", "checkedOn",
            ], ["alternativeProtocols"]
        ),
        "names": (["en", "zh-Hans"], []),
        "auth": (["scheme", "required"], []),
        "visionHint": (["source", "field", "models"], []),
        "coordinates": (["space", "byModelPrefix", "measured"], []),
        "thinking": (["minimum", "byModelPrefix", "canDisable", "note"], []),
        "limits": (["imageURLs", "dataURIPrefix", "maxImageTokens", "tools"], []),
    ]

    static var files: [URL] {
        let folder = try! VendorCatalog.bundledFolder()
        return try! FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    @Test(arguments: files.map(\.lastPathComponent))
    func everyFileUsesExactlyTheSchemasKeys(_ name: String) throws {
        let url = try VendorCatalog.bundledFolder().appending(path: name)
        let top = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for (part, allowed) in Self.keys {
            let object = try #require((part.isEmpty ? top : top[part]) as? [String: Any], "\(name): \(part)")
            let present = Set(object.keys)
            #expect(allowed.required.isSubset(of: present), "\(name) \(part) misses \(allowed.required.subtracting(present))")
            let unknown = present.subtracting(allowed.required).subtracting(allowed.optional)
            #expect(unknown.isEmpty, "\(name) \(part) has unknown keys \(unknown)")
        }
        let vendor = try JSONDecoder().decode(VendorDescriptor.self, from: Data(contentsOf: url))
        #expect(Self.isDay(vendor.checkedOn), "\(name): \(vendor.checkedOn)")
        #expect(vendor.verified == false, "\(name): no key, no acceptance run")
        #expect(vendor.coordinates.measured == false, "\(name): no calibration run")
    }

    @Test(arguments: checked)
    func eachCheckedEntryRecordsTheDayItsDocsWereRead(_ id: String) throws {
        let v = try #require(bundledCatalog[id])
        #expect(v.checkedOn == Self.checkedOn)
        if !v.isTemplate {
            let note = try #require(v.thinking.note)
            #expect(note.contains("checked \(Self.checkedOn)"), "\(id): the note says when the docs were read")
            #expect(note.contains("not called"), "\(id): the note says it was not tried for real")
        }
    }

    @Test func docsLinksPointAtEachVendorsOwnSite() throws {
        let hosts = [
            "openai": "developers.openai.com", "anthropic": "platform.claude.com", "gemini": "aistudio.google.com",
            "openrouter": "openrouter.ai", "xai": "docs.grok.com", "mistral": "docs.mistral.ai",
            "ollama": "docs.ollama.com", "lmstudio": "lmstudio.ai",
        ]
        for (id, host) in hosts {
            let docs = try #require(bundledCatalog[id]?.docsURL, "\(id)")
            #expect(docs.scheme == "https" && docs.host == host, "\(id): \(docs)")
        }
    }

    // MARK: Thinking fields fit each protocol

    static let effortWords: Set<String> = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    /// Every thinking value of a vendor: the default, then each prefix's.
    static func thinkingValues(_ v: VendorDescriptor) -> [(String, JSONValue)] {
        var all: [(String, JSONValue)] = v.thinking.minimum.map { [("minimum", $0)] } ?? []
        all += v.thinking.byModelPrefix.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        return all
    }

    @Test(arguments: ["openai", "xai"])
    func responsesVendorsSendOnlyAReasoningEffort(_ id: String) throws {
        for (key, value) in Self.thinkingValues(vendor(id)) {
            guard case .object(let fields) = value else { Issue.record("\(id) \(key) is not an object"); continue }
            if fields.isEmpty { continue }
            #expect(Set(fields.keys) == ["reasoning"], "\(id) \(key)")
            guard case .object(let reasoning)? = fields["reasoning"], case .string(let effort)? = reasoning["effort"] else {
                Issue.record("\(id) \(key): reasoning.effort missing"); continue
            }
            #expect(reasoning.count == 1 && Self.effortWords.contains(effort), "\(id) \(key): \(effort)")
        }
    }

    @Test func anthropicSendsOnlyAnEffortAndNeverAThinkingField() throws {
        for (key, value) in Self.thinkingValues(vendor("anthropic")) {
            guard case .object(let fields) = value else { Issue.record("\(key) is not an object"); continue }
            if fields.isEmpty { continue }
            #expect(Set(fields.keys) == ["output_config"], "\(key)")
            #expect(fields["output_config"] == .object(["effort": .string("low")]), "\(key): low is the lowest effort")
        }
    }

    @Test func geminiSendsEitherALevelOrABudgetNeverBoth() throws {
        let levels: Set<String> = ["minimal", "low", "medium", "high", "xhigh"]
        for (key, value) in Self.thinkingValues(vendor("gemini")) {
            guard case .object(let fields) = value else { Issue.record("\(key) is not an object"); continue }
            if fields.isEmpty { continue }
            guard case .object(let generation)? = fields["generationConfig"],
                case .object(let config)? = generation["thinkingConfig"]
            else { Issue.record("\(key): generationConfig.thinkingConfig missing"); continue }
            #expect(fields.count == 1 && generation.count == 1 && config.count == 1, "\(key)")
            if case .string(let level)? = config["thinkingLevel"] {
                #expect(levels.contains(level), "\(key): \(level)")
                #expect(!key.hasPrefix("gemini-2"), "\(key): 2.x models take no thinkingLevel")
            } else if case .number(let budget)? = config["thinkingBudget"] {
                #expect(budget == 0 && key.hasPrefix("gemini-2.5-flash"), "\(key): only 2.5 Flash turns thinking off")
            } else {
                Issue.record("\(key): neither thinkingLevel nor thinkingBudget")
            }
        }
    }

    @Test func compatibleVendorsUseTheirOwnFieldNames() throws {
        let fieldsByVendor: [String: Set<String>] = [
            "openrouter": ["reasoning"], "mistral": ["reasoning_effort"], "ollama": ["reasoning_effort", "think"],
            "lmstudio": [],
        ]
        for (id, allowed) in fieldsByVendor {
            for (key, value) in Self.thinkingValues(vendor(id)) {
                guard case .object(let fields) = value else { Issue.record("\(id) \(key) is not an object"); continue }
                #expect(Set(fields.keys).isSubset(of: allowed), "\(id) \(key): \(fields.keys.sorted())")
                if case .object(let reasoning)? = fields["reasoning"], case .string(let effort)? = reasoning["effort"] {
                    #expect(reasoning.count == 1 && Self.effortWords.contains(effort), "\(id) \(key)")
                }
                if case .string(let effort)? = fields["reasoning_effort"] {
                    #expect(Self.effortWords.contains(effort), "\(id) \(key): \(effort)")
                }
            }
        }
    }

    // MARK: OpenAI

    /// The lowest `reasoning.effort` each model accepts per its model page
    /// and the reasoning guide; nil sends no field (unknown model).
    @Test(arguments: [
        ("gpt-6.3-astra", "low"), ("gpt-6.2-astra", "low"), ("gpt-6.2-sol", "low"), ("gpt-6.1-sol", "low"),
        ("gpt-6-astra", "low"), ("gpt-6.1-terra", "none"), ("gpt-6.1-terra-pro", "low"), ("gpt-6-luna", "none"),
        ("gpt-6-sol", "none"), ("gpt-5.5", "none"), ("gpt-5.5-pro", "medium"), ("gpt-4.1", nil),
    ] as [(String, String?)])
    func openAIModelsGetTheirLowestAcceptedEffort(_ model: String, _ effort: String?) {
        let options = ResponsesOptions.apiKey(vendor: vendor("openai"), model: model)
        let expected: JSONValue? = effort.map { .object(["effort": .string($0)]) }
        #expect(options.extraFields["reasoning"] == expected, "\(model)")
    }

    @Test func openAIListsItsCurrentModelsAndAnswersInPixels() {
        let v = vendor("openai")
        #expect(v.visionHint.source == .modelList, "all current models take image input")
        #expect(v.visionHint.models.contains("gpt-6.3-astra"))
        #expect(v.coordinates.space(for: "gpt-6.2-sol") == .pixels)
        #expect(v.baseURL?.normalized == "https://api.openai.com/v1")
    }

    // MARK: xAI

    @Test(arguments: [
        ("grok-4.7", "low"), ("grok-4.6", "low"), ("grok-4.5", "low"), ("grok-4.3", "none"),
        ("grok-4.20-multi-agent-0309", nil), ("grok-4.20-0309-non-reasoning", nil), ("grok-4.20-0309-reasoning", nil),
    ] as [(String, String?)])
    func grokModelsGetTheirLowestAcceptedEffort(_ model: String, _ effort: String?) {
        let options = ResponsesOptions.apiKey(vendor: vendor("xai"), model: model)
        let expected: JSONValue? = effort.map { .object(["effort": .string($0)]) }
        #expect(options.extraFields["reasoning"] == expected, "\(model)")
    }

    @Test func xAIsModelListMarksImageInputPerModel() {
        let body = Data(
            #"{"models":[{"id":"grok-4.7","aliases":[],"input_modalities":["text","image"],"output_modalities":["text"]},{"id":"grok-text","aliases":[],"input_modalities":["text"],"output_modalities":["text"]}]}"#
                .utf8)
        let models = ModelListReader.read(body, for: vendor("xai"))
        #expect(models.map(\.model) == ["grok-4.7", "grok-text"])
        #expect(models.map(\.seesImages) == [true, false])
        #expect(vendor("xai").modelsEndpoint == "/language-models")
    }

    // MARK: Mistral

    @Test(arguments: [
        ("mistral-large-4-0", "low"), ("mistral-large-4", "low"), ("mistral-small-2603", "none"),
        ("mistral-medium-3-5", "none"), ("ministral-14b-2512", nil), ("mistral-large-2512", nil),
        ("mistral-small-2506", nil), ("pixtral-large-2411", nil),
    ] as [(String, String?)])
    func mistralModelsGetTheirReasoningEffortOrNone(_ model: String, _ effort: String?) {
        let options = ChatCompletionsOptions.forVendor(vendor("mistral"), model: model)
        #expect(options.extraFields["reasoning_effort"] == effort.map { .string($0) }, "\(model)")
        #expect(options.extraFields.count == (effort == nil ? 0 : 1))
    }

    @Test func mistralsModelListMarksVision() {
        let body = Data(
            #"{"object":"list","data":[{"id":"mistral-large-4-0","capabilities":{"vision":true}},{"id":"codestral-2508","capabilities":{"vision":false}}]}"#
                .utf8)
        let models = ModelListReader.read(body, for: vendor("mistral"))
        #expect(models.map(\.model) == ["mistral-large-4-0", "codestral-2508"])
        #expect(models.map(\.seesImages) == [true, false])
    }

    // MARK: OpenRouter

    /// Models as OpenRouter's public model list described their reasoning
    /// on the day it was read: mandatory reasoning, and the efforts taken
    /// (nil when the model has no effort control).
    static let openRouterModels: [(id: String, mandatory: Bool, efforts: [String]?)] = [
        ("anthropic/claude-opus-5.5", true, ["max", "xhigh", "high", "medium", "low"]),
        ("anthropic/claude-sonnet-5.5", true, ["max", "xhigh", "high", "medium", "low"]),
        ("anthropic/claude-fable-5.2", true, ["max", "xhigh", "high", "medium", "low"]),
        ("anthropic/claude-opus-5", false, ["max", "xhigh", "high", "medium", "low", "none"]),
        ("anthropic/claude-haiku-5.5", false, ["max", "xhigh", "high", "medium", "low", "none"]),
        ("openai/gpt-6.3-astra", true, ["max", "xhigh", "high", "medium", "low"]),
        ("openai/gpt-6.3-astra:batch", true, ["max", "xhigh", "high", "medium", "low"]),
        ("openai/gpt-6.2-sol", true, ["max", "xhigh", "high", "medium", "low"]),
        ("openai/gpt-6.1-terra", false, ["max", "xhigh", "high", "medium", "low", "none"]),
        ("openai/gpt-6.1-terra-pro", true, ["max", "xhigh", "high", "medium", "low"]),
        ("openai/gpt-6-luna", false, ["max", "xhigh", "high", "medium", "low", "none"]),
        ("openai/gpt-5.5-pro", true, ["xhigh", "high", "medium"]),
        ("openai/gpt-5", true, ["high", "medium", "low", "minimal"]),
        ("openai/gpt-5.5", false, ["xhigh", "high", "medium", "low", "none"]),
        ("google/gemini-4-neon", true, ["xhigh", "high", "medium", "low"]),
        ("google/gemini-3.8-flash", true, ["high", "medium", "low"]),
        ("google/gemini-3.6-flash", true, ["high", "medium", "low", "minimal"]),
        ("google/gemini-3.5-flash-lite", true, ["high", "medium", "low", "minimal"]),
        ("google/gemini-3-flash-preview", false, ["high", "medium", "low", "minimal", "none"]),
        ("google/gemini-3-pro-image", true, nil),
        ("x-ai/grok-4.7", true, ["xhigh", "high", "medium", "low"]),
        ("x-ai/grok-4.3", false, ["high", "medium", "low", "none"]),
        ("mistralai/mistral-5-flash", true, ["max", "high", "low"]),
        ("mistralai/mistral-large-4-0", false, ["high", "none"]),
        ("moonshotai/kimi-k2.7-code", true, nil),
        ("moonshotai/kimi-k3", false, ["max", "high", "low", "none"]),
    ]

    static let effortOrder = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    @Test(arguments: openRouterModels.map { $0.id })
    func openRouterSendsEachModelItsLowestAcceptedEffort(_ id: String) throws {
        let model = try #require(Self.openRouterModels.first { $0.id == id })
        let options = ChatCompletionsOptions.forVendor(vendor("openrouter"), model: id)
        guard let efforts = model.efforts else {
            #expect(options.extraFields["reasoning"] == nil, "\(id): no effort control, nothing is sent")
            return
        }
        let lowest = try #require(Self.effortOrder.first { efforts.contains($0) })
        #expect(options.extraFields["reasoning"] == .object(["effort": .string(lowest)]), "\(id)")
        if model.mandatory { #expect(lowest != "none") }
    }

    @Test func anUnknownOpenRouterModelGetsReasoningTurnedOff() {
        let options = ChatCompletionsOptions.forVendor(vendor("openrouter"), model: "someone/new-model")
        #expect(options.extraFields["reasoning"] == .object(["effort": .string("none")]))
        #expect(vendor("openrouter").modelsEndpoint == "/models?input_modalities=text,image")
    }

    // MARK: Gemini

    /// The thinking levels each model takes per the thinking guide.
    static let geminiLevels: [String: [String]] = [
        "gemini-4-carbon": ["low", "medium", "high"],
        "gemini-4-neon": ["low", "medium", "high", "xhigh"],
        "gemini-4-hydrogen": ["low", "medium", "high", "xhigh"],
        "gemini-3.8-flash": ["low", "medium", "high"],
        "gemini-3.6-flash": ["minimal", "low", "medium", "high"],
        "gemini-3.5-flash-lite": ["minimal", "low", "medium", "high"],
        "gemini-3.1-flash-lite": ["minimal", "low", "medium", "high"],
        "gemini-3.1-pro-preview": ["low", "medium", "high"],
        "gemini-3-pro-preview": ["low", "high"],
        "gemini-3-flash-preview": ["minimal", "low", "medium", "high"],
    ]

    @Test(arguments: geminiLevels.keys.sorted())
    func theGeminiTableAndThePlannersRulesPickTheLowestDocumentedLevel(_ model: String) throws {
        let levels = try #require(Self.geminiLevels[model])
        let lowest = try #require(Self.effortOrder.first { levels.contains($0) })
        let expected: [String: JSONValue] = ["thinkingLevel": .string(lowest)]
        let table = vendor("gemini").thinking.minimum(for: model)
        #expect(table == .object(["generationConfig": .object(["thinkingConfig": .object(expected)])]), "\(model)")
        #expect(GeminiThinking.lowest(for: model).thinkingConfig == expected, "\(model)")
    }

    @Test func geminiTwoPointFiveFlashTurnsThinkingOffAndOtherTwoXModelsGetNothing() {
        let budget: JSONValue = .object(["generationConfig": .object(["thinkingConfig": .object(["thinkingBudget": .number(0)])])])
        let v = vendor("gemini")
        #expect(v.thinking.minimum(for: "gemini-2.5-flash") == budget)
        #expect(v.thinking.minimum(for: "gemini-2.5-flash-lite") == budget)
        #expect(v.thinking.minimum(for: "gemini-2.5-pro") == .object([:]))
        #expect(v.thinking.minimum(for: "gemini-2.0-flash") == .object([:]))
        #expect(v.coordinates.space(for: "gemini-4-neon") == .normalized1000)
    }

    // MARK: Anthropic

    @Test func anthropicsModelListMarksImageInputInItsCapabilities() {
        let body = Data(
            #"{"data":[{"id":"claude-opus-5-5","display_name":"Claude Opus 5.5","capabilities":{"image_input":{"supported":true}}},{"id":"claude-text-only","display_name":"Text","capabilities":{"image_input":{"supported":false}}}],"has_more":false}"#
                .utf8)
        let models = ModelListReader.read(body, for: vendor("anthropic"))
        #expect(models.map(\.model) == ["claude-opus-5-5", "claude-text-only"])
        #expect(models.map(\.seesImages) == [true, false])
        // Without a list, the built-in models are the current ones, all seeing.
        #expect(AnthropicModels.builtIn(vendor("anthropic")).map(\.id) == [
            "claude-fable-5-2", "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5",
        ])
    }

    @Test(arguments: [
        ("claude-opus-4-5", true), ("claude-opus-5", true), ("claude-mythos-5-2", true), ("claude-fable-5-1", true),
        ("claude-haiku-4-5", false), ("claude-sonnet-4-5", false),
    ])
    func olderClaudeModelsGetEffortOnlyWhereItIsAccepted(_ model: String, _ lowEffort: Bool) {
        let options = AnthropicOptions.apiKey(vendor: vendor("anthropic"), model: model)
        #expect((options.extraFields["output_config"] == .object(["effort": .string("low")])) == lowEffort, "\(model)")
        #expect(options.extraFields["thinking"] == nil)
    }

    // MARK: Local servers

    @Test func ollamaTurnsThinkingOffAndTakesBase64Only() {
        let v = vendor("ollama")
        let options = ChatCompletionsOptions.forVendor(v, model: "qwen3-vl:8b")
        #expect(options.extraFields == ["reasoning_effort": .string("none"), "think": .bool(false)])
        #expect(options.imageEncoding == .dataURI)
        #expect(v.limits.imageURLs == false)
        #expect(v.auth == VendorAuth(scheme: .none, required: false))
    }

    @Test func lmStudioSendsAKeyOnlyWhenTheUserSavedOne() async throws {
        let v = vendor("lmstudio")
        #expect(v.auth == VendorAuth(scheme: .bearer, required: false))
        #expect(ChatCompletionsOptions.forVendor(v, model: "local-vlm").extraFields.isEmpty, "no documented values")
        let consents = settingsConsents()
        agree(consents, v)
        let request = ProviderRequest(method: .get, path: "/models", carries: [])

        let open = RecordingWire()
        _ = try await ProviderTransport(consents: consents, credentials: FakeCredentials(), wire: open).send(request, to: v)
        #expect(open.requests.first?.urlRequest.value(forHTTPHeaderField: "Authorization") == nil)

        let locked = RecordingWire()
        let token = FakeCredentials(["lmstudio": "test-token-lmstudio-0123456789"])
        _ = try await ProviderTransport(consents: consents, credentials: token, wire: locked).send(request, to: v)
        let sent = try #require(locked.requests.first?.urlRequest)
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer test-token-lmstudio-0123456789")
        #expect(sent.url?.absoluteString == "http://localhost:1234/v1/models")
    }
}
