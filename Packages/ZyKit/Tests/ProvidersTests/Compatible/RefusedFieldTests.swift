import AppCore
import Foundation
import Testing
import TestSupport

@testable import Providers

/// A 400 that names an optional field: the field is dropped, the request is
/// sent once more, and the field is remembered on this Mac so later requests
/// leave it out from the start.
@Suite struct RefusedFieldTests {
    @Test func aFieldNamedInParamIsDroppedRetriedOnceAndRemembered() async throws {
        let backend = MemorySettingsBackend()
        let memory = StoredRefusedFields(backend: backend)
        let sleeper = RecordingSleeper()
        let wire = ScriptedWire([try compatibleError(400, "error-400-param"), try compatibleSSE("completed")])
        let planner = compatiblePlanner(wire, memory: memory, sleeper: sleeper)
        let result = await Collected.of(planner.stream(planRequest()))
        #expect(result.error == nil)
        #expect(result.finished)
        #expect(result.text.hasSuffix("done"))
        #expect(wire.requests.count == 2)
        #expect(try wire.body(0)["temperature"] as? Double == 0.2)
        let second = try wire.body(1)
        #expect(second["temperature"] == nil)
        #expect(second["max_tokens"] as? Int == 2048, "only the refused field goes")
        #expect(second["reasoning_effort"] as? String == "low")
        #expect(sleeper.recorded.isEmpty, "a refused field is not a transient failure: no wait")

        let key = RefusedFieldKey(vendor: vendor("mistral"), model: "mistral-large-4-0")
        #expect(memory.refusedFields(for: key) == ["temperature"])

        // The next request, even from a new planner and a reloaded memory,
        // leaves it out from the start: one request, no 400.
        let later = ScriptedWire([try compatibleSSE("completed")])
        let reloaded = StoredRefusedFields(backend: backend)
        let again = await Collected.of(compatiblePlanner(later, memory: reloaded).stream(planRequest()))
        #expect(again.finished)
        #expect(later.requests.count == 1)
        #expect(try later.body()["temperature"] == nil)
    }

    @Test(arguments: [
        ("mistral", "mistral-large-4-0", 400, "error-400-nested-param", "stream_options"),
        ("qwen-cn", "qwen3.7-plus", 400, "error-400-message", "enable_thinking"),
        ("doubao", "doubao-seed-2-2-turbo-261215", 400, "error-400-dashscope", "thinking"),
        ("mistral", "mistral-large-4-0", 422, "error-400-param", "temperature"),
    ])
    func theRefusedFieldIsFoundInParamOrMessage(_ id: String, _ model: String, _ status: Int, _ sample: String, _ field: String)
        async throws
    {
        let memory = StoredRefusedFields(backend: MemorySettingsBackend())
        let wire = ScriptedWire([try compatibleError(status, sample), try compatibleSSE("completed")])
        let result = await Collected.of(compatiblePlanner(wire, vendor: id, model: model, memory: memory).stream(planRequest()))
        #expect(result.finished)
        #expect(wire.requests.count == 2)
        #expect(try wire.body(0)[field] != nil)
        let second = try wire.body(1)
        #expect(second[field] == nil)
        let before = Set(try wire.body(0).keys)
        #expect(Set(second.keys) == before.subtracting([field]), "nothing else is dropped")
        #expect(memory.refusedFields(for: RefusedFieldKey(vendor: vendor(id), model: model)) == [field])
    }

    @Test func aBadRequestThatNamesNoOptionalFieldIsNotRetried() async throws {
        let memory = StoredRefusedFields(backend: MemorySettingsBackend())
        let wire = ScriptedWire([try compatibleError(400, "error-400-unrelated"), try compatibleSSE("completed")])
        let result = await Collected.of(compatiblePlanner(wire, memory: memory).stream(planRequest()))
        #expect(result.providerError?.kind == .unsupported(param: "messages"))
        #expect(wire.requests.count == 1)
        #expect(memory.refusedFields(for: RefusedFieldKey(vendor: vendor("mistral"), model: "mistral-large-4-0")).isEmpty)
    }

    @Test func aRequiredFieldIsNeverDropped() async throws {
        let wire = ScriptedWire([
            .json(400, #"{"error":{"message":"bad value for model","param":"model","code":"invalid_value"}}"#),
            try compatibleSSE("completed"),
        ])
        let result = await Collected.of(compatiblePlanner(wire).stream(planRequest()))
        #expect(result.providerError?.status == 400)
        #expect(wire.requests.count == 1)
    }

    @Test func otherStatusesNamingAFieldAreNotTreatedAsARefusedField() async throws {
        // A 403 or 500 that happens to mention a field is not about the field.
        for reply in [
            ScriptedWire.Reply.json(403, #"{"error":{"message":"temperature is not allowed in your region","code":"permission_error"}}"#),
            .json(500, #"{"error":{"message":"internal error while reading temperature"}}"#),
        ] {
            let memory = StoredRefusedFields(backend: MemorySettingsBackend())
            let wire = ScriptedWire([reply, .json(500, #"{"error":{"message":"again"}}"#), try compatibleSSE("completed")])
            let result = await Collected.of(compatiblePlanner(wire, memory: memory).stream(planRequest()))
            #expect(!result.finished)
            let sent = try wire.body(wire.requests.count - 1)
            #expect(sent["temperature"] != nil)
            #expect(memory.refusedFields(for: RefusedFieldKey(vendor: vendor("mistral"), model: "mistral-large-4-0")).isEmpty)
        }
    }

    @Test func onlyOneFieldDropRetryPerRequestButEveryRefusalIsRemembered() async throws {
        let memory = StoredRefusedFields(backend: MemorySettingsBackend())
        let wire = ScriptedWire([
            try compatibleError(400, "error-400-param"),
            .json(400, #"{"error":{"message":"max_tokens is not supported","param":"max_tokens","code":"unsupported_parameter"}}"#),
            try compatibleSSE("completed"),
        ])
        let result = await Collected.of(compatiblePlanner(wire, memory: memory).stream(planRequest()))
        #expect(result.providerError?.kind == .unsupported(param: "max_tokens"))
        #expect(wire.requests.count == 2)
        let key = RefusedFieldKey(vendor: vendor("mistral"), model: "mistral-large-4-0")
        #expect(memory.refusedFields(for: key) == ["temperature", "max_tokens"])

        let next = ScriptedWire([try compatibleSSE("completed")])
        let again = await Collected.of(compatiblePlanner(next, memory: memory).stream(planRequest()))
        #expect(again.finished)
        let body = try next.body()
        #expect(body["temperature"] == nil)
        #expect(body["max_tokens"] == nil)
        #expect(body["stream_options"] != nil)
    }

    @Test func whatIsRememberedBelongsToOneVendorAddressAndModel() async throws {
        let memory = StoredRefusedFields(backend: MemorySettingsBackend())
        let mistral = vendor("mistral")
        memory.remember(["temperature"], for: RefusedFieldKey(vendor: mistral, model: "mistral-large-4-0"))

        // Another model of the same vendor still gets the field.
        let otherModel = ScriptedWire([try compatibleSSE("completed")])
        _ = await Collected.of(compatiblePlanner(otherModel, model: "mistral-small-4-0", memory: memory).stream(planRequest()))
        #expect(try otherModel.body()["temperature"] as? Double == 0.2)

        // The same vendor id at another address is another server.
        var moved = mistral
        moved.baseURL = try ServiceAddress("https://eu.api.mistral.ai/v1")
        #expect(memory.refusedFields(for: RefusedFieldKey(vendor: moved, model: "mistral-large-4-0")).isEmpty)
        #expect(memory.refusedFields(for: RefusedFieldKey(vendor: mistral, model: "mistral-large-4-0")) == ["temperature"])
    }

    @Test func forgettingAVendorClearsOnlyItsEntriesAndIsSaved() {
        let backend = MemorySettingsBackend()
        let memory = StoredRefusedFields(backend: backend)
        let a = RefusedFieldKey(vendor: "custom-a", address: "https://a.example/v1", model: "m1")
        let a2 = RefusedFieldKey(vendor: "custom-a", address: "https://a.example/v1", model: "m2")
        let b = RefusedFieldKey(vendor: "custom-ab", address: "https://b.example/v1", model: "m1")
        memory.remember(["temperature"], for: a)
        memory.remember(["think"], for: a2)
        memory.remember(["max_tokens"], for: b)
        memory.forget(vendor: "custom-a")
        let reloaded = StoredRefusedFields(backend: backend)
        #expect(reloaded.refusedFields(for: a).isEmpty)
        #expect(reloaded.refusedFields(for: a2).isEmpty)
        #expect(reloaded.refusedFields(for: b) == ["max_tokens"], "a vendor whose id only starts the same is kept")
    }

    @Test func theTableKeepsAtMostItsLimitDroppingTheOldest() {
        let backend = MemorySettingsBackend()
        let memory = StoredRefusedFields(backend: backend)
        let keys = (0...StoredRefusedFields.limit).map { RefusedFieldKey(vendor: "v", address: "https://x.example", model: "m\($0)") }
        for key in keys { memory.remember(["temperature"], for: key) }
        // Remembering again moves an entry to the newest end.
        memory.remember(["max_tokens"], for: keys[1])
        memory.remember(["think"], for: RefusedFieldKey(vendor: "v", address: "https://x.example", model: "extra"))
        let reloaded = StoredRefusedFields(backend: backend)
        #expect(reloaded.refusedFields(for: keys[0]).isEmpty, "the oldest went first")
        #expect(reloaded.refusedFields(for: keys[2]).isEmpty, "then the next oldest")
        #expect(reloaded.refusedFields(for: keys[1]) == ["temperature", "max_tokens"])
        #expect(reloaded.refusedFields(for: keys.last!) == ["temperature"])
    }

    @Test func anUnreadableStoredTableStartsEmptyAndIsReplacedOnTheNextWrite() {
        let backend = MemorySettingsBackend()
        backend.set(Data("not json".utf8), forKey: StoredRefusedFields.defaultsKey)
        let memory = StoredRefusedFields(backend: backend)
        let key = RefusedFieldKey(vendor: "v", address: "a", model: "m")
        #expect(memory.refusedFields(for: key).isEmpty)
        memory.remember(["think"], for: key)
        #expect(StoredRefusedFields(backend: backend).refusedFields(for: key) == ["think"])
    }

    @Test func theLogNamesTheFieldButNoRequestContent() async throws {
        let sink = MemoryLogSink()
        let log = AppLog(sink: sink)
        let marker = "Task: rename the file QUOKKA-7731."
        let wire = ScriptedWire([try compatibleError(400, "error-400-param"), try compatibleSSE("completed")])
        let result = await Collected.of(compatiblePlanner(wire, log: log).stream(planRequest(context: marker)))
        #expect(result.finished)
        #expect(sink.lines.contains("provider_field_refused"))
        #expect(sink.lines.contains("temperature"))
        #expect(!sink.lines.contains("QUOKKA"))
        #expect(!sink.lines.contains("sk-test-planner"))
    }

    static let namedFields: [(String?, String?, String)] = [
        ("temperature", nil, "temperature"),
        ("stream_options.include_usage", nil, "stream_options"),
        ("body.thinking", nil, "thinking"),
        (nil, "Unrecognized request argument supplied: think", "think"),
        (nil, "Extra inputs are not permitted: 'reasoning_effort'", "reasoning_effort"),
    ]

    @Test(arguments: namedFields)
    func theFieldIsReadFromParamOrMessage(_ param: String?, _ message: String?, _ field: String) {
        let body: [String: Any] = [
            "model": "m", "messages": [], "stream": true, "temperature": 0.2, "stream_options": [:], "thinking": [:],
            "think": false, "reasoning_effort": "none", "max_tokens": 10,
        ]
        let error = ProviderError(.unsupported(param: param), status: 400, param: param, message: message)
        #expect(ChatCompletionsPlanner.refusedOptionalFields(error, in: body) == [field])
    }

    @Test func aWordThatOnlyContainsAFieldNameDoesNotMatch() {
        let body: [String: Any] = ["model": "m", "messages": [], "stream": true, "think": false, "temperature": 0.2]
        let error = ProviderError(.unsupported(param: nil), status: 400, message: "thinking is not supported; temperatures vary")
        #expect(ChatCompletionsPlanner.refusedOptionalFields(error, in: body).isEmpty)
    }
}
