import AppCore
import Foundation
import Testing
import TestSupport

@testable import Providers

/// The entries for Qwen, Doubao, Zhipu / Z.ai, Kimi, DeepSeek and MiniMax as
/// rechecked against the vendors' current documentation: what a request to
/// each model carries, which listed models count as seeing the screen, and
/// which coordinate space each model is taken to answer in. No network: a
/// scripted wire and recorded model lists.
@Suite struct ChinaVendorTableTests {
    static let ids = [
        "qwen-cn", "qwen-intl", "doubao", "zhipu-cn", "zhipu-intl", "kimi-cn", "kimi-intl", "deepseek", "minimax-cn",
        "minimax-intl",
    ]

    @Test func everyEntryWasRecheckedAndStaysUnverified() throws {
        for id in Self.ids {
            let v = vendor(id)
            #expect(v.checkedOn == "2026-12-18", "\(id)")
            #expect(v.verified == false, "\(id): no key has run the acceptance tasks")
            #expect(v.wireProtocol == .chatCompletions, "\(id)")
            #expect(v.auth == VendorAuth(scheme: .bearer, required: true), "\(id)")
            #expect(v.docsURL?.scheme == "https", "\(id)")
            #expect(v.thinking.note?.isEmpty == false, "\(id): what is still open is written down")
            #expect(!v.visionHint.models.isEmpty, "\(id)")
        }
    }

    // MARK: Thinking fields in the request

    /// (vendor, model, fields the body must carry, fields it must not carry)
    static let thinkingCases: [(String, String, String, [String])] = [
        ("qwen-cn", "qwen4-max", #"{"enable_thinking":false}"#, ["thinking", "reasoning_effort"]),
        ("qwen-intl", "qwen3-vl-plus", #"{"enable_thinking":false}"#, ["thinking", "reasoning_effort"]),
        ("doubao", "doubao-seed-2-1-lite-260915", #"{"thinking":{"type":"disabled"}}"#, ["reasoning_effort"]),
        // Models other vendors make, hosted on Ark, that always think.
        ("doubao", "glm-5-4-261123", #"{"reasoning_effort":"low"}"#, ["thinking"]),
        ("doubao", "glm-5-3-flash-260828", #"{"reasoning_effort":"low"}"#, ["thinking"]),
        ("doubao", "kimi-k3-1-pro-261024", #"{"reasoning_effort":"low"}"#, ["thinking"]),
        ("doubao", "deepseek-v4-1-flash-261214", #"{"thinking":{"type":"disabled"}}"#, ["reasoning_effort"]),
        ("zhipu-cn", "glm-5.3-flashx", #"{"reasoning_effort":"low"}"#, ["thinking"]),
        ("zhipu-cn", "glm-5v-turbo", #"{"thinking":{"type":"disabled"}}"#, ["reasoning_effort"]),
        ("zhipu-intl", "glm-5.3-flash", #"{"reasoning_effort":"low"}"#, ["thinking"]),
        ("kimi-cn", "kimi-k3.1-pro-highspeed", #"{"reasoning_effort":"low"}"#, ["thinking"]),
        ("kimi-intl", "kimi-k2.6", #"{"thinking":{"type":"disabled"}}"#, ["reasoning_effort"]),
        ("deepseek", "deepseek-flash", #"{"thinking":{"type":"disabled"}}"#, ["reasoning_effort"]),
        ("minimax-cn", "MiniMax-M4-Highspeed", #"{"reasoning_effort":"low"}"#, ["thinking"]),
        ("minimax-cn", "MiniMax-M3.1-Flash", #"{"reasoning_effort":"low"}"#, ["thinking"]),
        ("minimax-intl", "MiniMax-M3", #"{"thinking":{"type":"disabled"}}"#, ["reasoning_effort"]),
        ("minimax-intl", "DeepSeek-Flash", #"{"thinking":{"type":"disabled"}}"#, ["reasoning_effort"]),
    ]

    @Test(arguments: thinkingCases)
    func eachModelGetsItsLowestThinkingSetting(_ id: String, _ model: String, _ fields: String, _ absent: [String])
        async throws
    {
        let wire = ScriptedWire([try compatibleSSE("completed")])
        let result = await Collected.of(compatiblePlanner(wire, vendor: id, model: model).stream(planRequest()))
        #expect(result.finished)
        let body = try wire.body()
        #expect(body["model"] as? String == model)
        let expected = try #require(try JSONSerialization.jsonObject(with: Data(fields.utf8)) as? [String: Any])
        for (name, value) in expected {
            #expect(body[name] as? NSObject == value as? NSObject, "\(id) \(model) \(name)")
        }
        for name in absent {
            #expect(body[name] == nil, "\(id) \(model) must not send \(name)")
        }
    }

    @Test func theKeyCheckProbeCarriesTheSameThinkingSetting() throws {
        let cases: [(String, String, String, Any)] = [
            ("kimi-cn", "kimi-k3.1-pro", "reasoning_effort", "low"),
            ("zhipu-intl", "glm-5.4", "reasoning_effort", "low"),
            ("minimax-cn", "MiniMax-M3", "thinking", ["type": "disabled"]),
            ("qwen-cn", "qwen3.8-flash", "enable_thinking", false),
        ]
        for (id, model, field, value) in cases {
            let request = try #require(APIKeyCheck.probeRequest(vendor(id), model: model))
            #expect(request.path == "/chat/completions")
            let body = try #require(try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])
            #expect(body[field] as? NSObject == value as? NSObject, "\(id) \(model)")
            #expect(body["max_tokens"] as? Int == 1, "the probe stays the smallest request")
        }
    }

    // MARK: Images

    @Test func imagesAlwaysGoAsDataURIs() throws {
        for id in Self.ids {
            let v = vendor(id)
            for model in v.visionHint.models {
                let options = ChatCompletionsOptions.forVendor(v, model: model)
                #expect(options.imageEncoding == .dataURI, "\(id) \(model)")
                let body = ChatCompletionsPlanner.body(for: planRequest(), model: model, options: options)
                let content = try #require((body["messages"] as? [[String: Any]])?.last?["content"] as? [[String: Any]])
                let url = try #require((content[0]["image_url"] as? [String: Any])?["url"] as? String)
                #expect(url.hasPrefix("data:image/jpeg;base64,"), "\(id) \(model)")
            }
        }
        // Kimi takes no image web addresses; Doubao's GUI guide asks for no tools.
        #expect(vendor("kimi-cn").limits.imageURLs == false)
        #expect(vendor("kimi-intl").limits.imageURLs == false)
        #expect(vendor("doubao").limits.tools == false)
        #expect(vendor("deepseek").limits.maxImageTokens == 1024)
        #expect(vendor("doubao").limits.maxImageTokens == 1280)
        #expect(vendor("qwen-cn").limits.maxImageTokens == 2562)
    }

    // MARK: Which models see the screen

    @Test func kimiReadsTheImageFlagFromItsModelList() {
        let list = """
            {"object":"list","data":[
              {"id":"kimi-k3.1-pro","supports_image_in":true,"supports_reasoning":true},
              {"id":"kimi-k2.7-code","supports_image_in":false},
              {"id":"kimi-k3","supports_image_in":true}
            ]}
            """
        for id in ["kimi-cn", "kimi-intl"] {
            let options = ModelListReader.read(Data(list.utf8), for: vendor(id))
            #expect(options.map(\.model) == ["kimi-k3.1-pro", "kimi-k3", "kimi-k2.7-code"], "\(id)")
            #expect(options.map(\.seesImages) == [true, true, false], "\(id)")
        }
    }

    static let listCases: [(String, [String], [String])] = [
        ("qwen-intl", ["qwen4-max", "qwen3.8-flash", "qwen3-vl-plus-2025-12-19"], ["qwen-turbo", "qwen3-coder-plus"]),
        ("deepseek", ["deepseek-flash"], ["deepseek-v4-pro"]),
        ("minimax-cn", ["MiniMax-M4", "MiniMax-M4-Highspeed", "MiniMax-M3.1-Flash", "MiniMax-M3"], ["MiniMax-M2.7"]),
        ("minimax-intl", ["MiniMax-M4-Highspeed"], ["MiniMax-M2.5"]),
    ]

    @Test(arguments: listCases)
    func listedModelsSeeTheScreenOnlyWhenTheTableKnowsThem(_ id: String, _ seeing: [String], _ blind: [String]) {
        let data = (seeing + blind).map { #"{"id":"\#($0)","object":"model"}"# }.joined(separator: ",")
        let options = ModelListReader.read(Data(#"{"object":"list","data":[\#(data)]}"#.utf8), for: vendor(id))
        #expect(options.filter(\.seesImages).map(\.model) == seeing, "\(id)")
        #expect(options.filter { !$0.seesImages }.map(\.model) == blind, "\(id)")
    }

    @Test func vendorsWithoutAModelListOfferTheirBuiltInVisionModels() {
        for id in ["doubao", "zhipu-cn", "zhipu-intl"] {
            let v = vendor(id)
            #expect(v.modelsEndpoint == nil, "\(id)")
            for model in v.visionHint.models {
                #expect(ModelListReader.seesImages(model, raw: [:], hint: v.visionHint), "\(id) \(model)")
            }
        }
        #expect(vendor("doubao").visionHint.models.first == "doubao-seed-2-2-turbo-261215")
        #expect(vendor("zhipu-cn").visionHint.models.contains("glm-5.3-flashx"))
    }

    // MARK: Coordinates

    static let coordinateCases: [(String, String, CoordinateHint.Space)] = [
        // Qwen3-VL and Qwen3.5-3.8 answer [0, 999]; Qwen2.5-VL answers pixels; Qwen4 is not documented.
        ("qwen-cn", "qwen3-vl-plus", .normalized999),
        ("qwen-intl", "qwen3.7-plus", .normalized999),
        ("qwen-cn", "qwen3.8-flash", .normalized999),
        ("qwen-cn", "qwen2.5-vl-72b-instruct", .pixels),
        ("qwen-intl", "qwen4-max", .measure),
        // Doubao-Seed answers [0, 999] of a 1000 grid; other vendors' models on Ark are not documented.
        ("doubao", "doubao-seed-2-2-turbo-261215", .normalized999),
        ("doubao", "glm-5-4-261123", .measure),
        ("doubao", "deepseek-v4-1-flash-261214", .measure),
        ("doubao", "kimi-k3-1-pro-261024", .measure),
        ("zhipu-cn", "glm-5.4", .measure),
        ("kimi-intl", "kimi-k3.1-pro", .measure),
        ("deepseek", "deepseek-flash", .measure),
        ("minimax-cn", "MiniMax-M4", .measure),
    ]

    @Test(arguments: coordinateCases)
    func eachModelHasItsCoordinateSpace(_ id: String, _ model: String, _ space: CoordinateHint.Space) {
        let v = vendor(id)
        #expect(v.coordinates.space(for: model) == space, "\(id) \(model)")
        #expect(v.coordinates.measured == false, "\(id): nothing calibrated yet")
        // Until calibrated, the planner reads 0-999 answers on the 0-1000 scale and the rest as pixels.
        let expected: CoordinateSpace = space == .normalized999 ? .norm1000 : .pixels
        #expect(TaskModels.coordinates(v, model: model) == expected, "\(id) \(model)")
    }
}
