import AppCore
import Foundation
import Testing

@testable import Providers

/// An OpenAI-compatible server at an address the user enters: https only
/// (plain http on this Mac only), checked before it is kept, agreed to
/// before tasks go there, and usable for tasks.
@MainActor @Suite struct CustomEndpointTests {
    static let models = #"{"data":[{"id":"vision-1"},{"id":"vision-2"}]}"#
    static let address = "https://llm.example.org/v1"

    @Test func plainHTTPToAnotherMachineIsRefusedBeforeAnythingIsSent() async {
        let h = ModelsHarness()
        let problem = await h.model.addCustom(address: "http://llm.example.org/v1", name: "Lab", key: "")
        #expect(problem == .address(.plainHTTPNotLocal))
        #expect(await h.model.addCustom(address: "ftp://llm.example.org", name: "", key: "") == .address(.unsupportedScheme))
        #expect(await h.model.addCustom(address: "https://user:pw@llm.example.org", name: "", key: "") == .address(.hasCredentials))
        #expect(h.wire.requests.isEmpty)
        #expect(h.settings.settings.customEndpoints.isEmpty)
        #expect(h.consents.records.isEmpty)
    }

    @Test func aServerThatAnswersIsKeptWithItsKeyAndOffersItsModels() async throws {
        let h = ModelsHarness([.json(200, Self.models), .json(200, "{}")])
        let problem = await h.model.addCustom(address: Self.address, name: "Lab server", key: ModelsModelTests.key)
        #expect(problem == nil)
        #expect(h.settings.settings.customEndpoints == [CustomEndpoint(address: Self.address, name: "Lab server")])
        let card = try #require(h.model.customCards.first)
        #expect(card.group == .custom)
        #expect(card.name(.english) == "Lab server")
        let id = card.id
        #expect(id.hasPrefix(VendorCatalog.customPrefix))
        #expect(h.model.isConnected(id))
        #expect(h.model.keys[id]?.lastFour == "cdef", "the key went to the keychain")
        let sent = try #require(h.wire.requests.first?.urlRequest)
        #expect(sent.url?.absoluteString == "https://llm.example.org/v1/models")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer \(ModelsModelTests.key)")
        #expect(Set(h.model.options.filter { $0.vendor == id }.map(\.model)) == ["vision-1", "vision-2"])

        // Choosing one of its models asks what tasks send there first; the
        // choice keeps the address, so it is found again.
        let option = try #require(h.model.options.first { $0.vendor == id && $0.model == "vision-1" })
        guard case .needsConsent(let scope) = h.model.use(option, as: .task) else {
            Issue.record("must ask first")
            return
        }
        #expect(scope.address.host == "llm.example.org")
        h.model.agreeAndUse(option, as: .task, scope: scope)
        #expect(h.settings.settings.taskModel == ModelChoice(vendor: id, model: "vision-1", endpoint: Self.address))

        // The page opened again finds it.
        let again = ModelsModel(
            catalog: bundledCatalog, settings: h.settings, vault: h.vault, consents: h.consents, wire: h.wire,
            chatGPT: nil)
        #expect(again.isConnected(id))
        #expect(again.vendor(id)?.baseURL?.host == "llm.example.org")

        // Removing it forgets the address, the key, the agreement and the choice.
        h.model.removeKey(id)
        #expect(h.settings.settings.customEndpoints.isEmpty)
        #expect(h.settings.settings.taskModel == nil)
        #expect(h.model.keys[id] == nil)
        #expect(h.consents.records.allSatisfy { $0.vendor != id })
    }

    @Test func aServerOnThisMacMayUsePlainHTTPAndNoKey() async {
        let h = ModelsHarness([.json(200, Self.models), .json(200, "{}")])
        #expect(await h.model.addCustom(address: "http://127.0.0.1:8080/v1", name: "", key: "") == nil)
        #expect(h.wire.requests.first?.urlRequest.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(h.model.customCards.first?.name(.english) == "127.0.0.1")
    }

    @Test func aServerThatDoesNotAnswerIsNotKept() async {
        let h = ModelsHarness([.fail(URLError(.cannotConnectToHost))])
        let problem = await h.model.addCustom(address: Self.address, name: "", key: "")
        #expect(problem == .check(.network))
        #expect(h.settings.settings.customEndpoints.isEmpty)
        #expect(h.consents.records.isEmpty, "the agreement to contact it is withdrawn again")
    }

    @Test func modelsTheUserSaysCannotSeeImagesCannotBeChosen() async throws {
        let h = ModelsHarness([.json(200, Self.models), .json(200, "{}")])
        _ = await h.model.addCustom(address: Self.address, name: "", key: "", seesImages: false)
        let option = try #require(h.model.options.first { $0.model == "vision-1" })
        #expect(!option.seesImages)
        #expect(h.model.use(option, as: .task) == .cannotSeeScreen)
    }

    @Test func tasksUseTheServerOnlyWithAgreementAndItsOwnAddress() throws {
        let catalog = bundledCatalog
        let endpoint = CustomEndpoint(address: Self.address, name: "Lab")
        let vendor = try #require(catalog.custom(endpoint))
        let consents = settingsConsents()
        let models = TaskModels(
            catalog: catalog, consents: consents, credentials: FakeCredentials([:]), wire: ScriptedWire([]),
            chatGPT: nil, refusedFields: StoredRefusedFields(backend: MemorySettingsBackend()))
        let choice = ModelChoice(vendor: vendor.id, model: "vision-1", endpoint: Self.address)
        #expect(throws: ModelSetupProblem.consentNeeded) { try models.planner(choice) }
        agree(consents, vendor)
        let planner = try models.planner(choice)
        #expect(planner.info.vendor == vendor.id)
        // Without its address, or with another one, it is not the same server.
        #expect(throws: ModelSetupProblem.unknownVendor) {
            try models.planner(ModelChoice(vendor: vendor.id, model: "vision-1"))
        }
        #expect(throws: ModelSetupProblem.unknownVendor) {
            try models.planner(ModelChoice(vendor: vendor.id, model: "vision-1", endpoint: "https://other.example.org/v1"))
        }
        // The template itself is never a vendor.
        #expect(catalog.resolve(VendorCatalog.customTemplateID, endpoint: Self.address) == nil)
    }

    @Test func atMostEightServersAreKept() async {
        var replies: [ScriptedWire.Reply] = []
        for _ in 0..<9 { replies += [.json(200, Self.models), .json(200, "{}")] }
        let h = ModelsHarness(replies)
        for i in 0..<AppSettings.customEndpointLimit {
            #expect(await h.model.addCustom(address: "https://s\(i).example.org/v1", name: "", key: "") == nil)
        }
        #expect(await h.model.addCustom(address: "https://s9.example.org/v1", name: "", key: "") == .full)
        #expect(h.settings.settings.customEndpoints.count == AppSettings.customEndpointLimit)
    }
}
