import AppCore
import Foundation

/// One model as Anthropic's models endpoint (or the built-in list) describes it.
public struct AnthropicModel: Hashable, Sendable {
    public let id: String
    public let displayName: String
    /// From `capabilities.image_input`; nil when the entry does not say.
    public let seesImages: Bool?
    /// The `effort` levels the entry marks as supported; nil when it does
    /// not say (then the vendor table decides).
    public let effortLevels: Set<String>?

    public init(id: String, displayName: String, seesImages: Bool?, effortLevels: Set<String>?) {
        self.id = id
        self.displayName = displayName
        self.seesImages = seesImages
        self.effortLevels = effortLevels
    }

    /// False only when the entry says the model takes no `low` effort.
    public var supportsLowEffort: Bool { effortLevels?.contains("low") ?? true }

    /// The model as the planner and the settings use it. A model the entry
    /// does not describe sees images when the vendor table lists it.
    public func info(vendor: VendorDescriptor) -> ModelInfo {
        let sees = seesImages ?? vendor.visionHint.models.contains(id)
        let space: CoordinateSpace = vendor.coordinates.space(for: id) == .normalized1000 ? .norm1000 : .pixels
        return ModelInfo(vendor: vendor.id, model: id, displayName: displayName, seesImages: sees, coordinates: space)
    }
}

/// The models an Anthropic Messages vendor offers.
///
/// The models endpoint is asked first (`GET <base>/models`, every page);
/// the vendor table's built-in names are only the fallback when it cannot
/// be read. Listing sends no user content.
public enum AnthropicModels {
    public struct Listing: Sendable {
        public let models: [AnthropicModel]
        /// True when the models endpoint gave the list.
        public let fromEndpoint: Bool
        /// Why the endpoint was not used, when it was not.
        public let failure: (any Error)?
    }

    /// Pages read at most (each up to 1000 models).
    static let pageLimit = 5
    /// The most of one page that is read.
    static let bodyLimit = 4 * 1024 * 1024

    /// The endpoint's models, or the built-in names when it cannot be read.
    public static func listOrBuiltIn(
        transport: ProviderTransport, vendor: VendorDescriptor, apiVersion: String? = nil
    ) async -> Listing {
        do {
            let models = try await list(transport: transport, vendor: vendor, apiVersion: apiVersion)
            if !models.isEmpty { return Listing(models: models, fromEndpoint: true, failure: nil) }
            return Listing(models: builtIn(vendor), fromEndpoint: false, failure: ProviderError(.badReply, code: "empty_list"))
        } catch {
            return Listing(models: builtIn(vendor), fromEndpoint: false, failure: error)
        }
    }

    /// Every model the endpoint lists, in its order. Throws `ProviderError`
    /// or `TransportRefusal`.
    public static func list(
        transport: ProviderTransport, vendor: VendorDescriptor, apiVersion: String? = nil
    ) async throws -> [AnthropicModel] {
        let version =
            apiVersion
            ?? (AnthropicOptions.isAnthropic(vendor)
                ? AnthropicOptions.currentAPIVersion : AnthropicOptions.compatibleAPIVersion)
        let base = vendor.modelsEndpoint ?? "/models"
        var models: [AnthropicModel] = []
        var seen: Set<String> = []
        var after: String?
        for _ in 0..<pageLimit {
            var path = base + (base.contains("?") ? "&" : "?") + "limit=1000"
            if let after { path += "&after_id=" + escape(after) }
            let request = ProviderRequest(
                method: .get, path: path, headers: ["anthropic-version": version, "Accept": "application/json"],
                carries: [], timeout: 20)
            let page = try await fetch(request, transport: transport, vendor: vendor)
            for model in page.models where seen.insert(model.id).inserted { models.append(model) }
            guard page.hasMore, let last = page.lastID, last != after else { break }
            after = last
        }
        return models
    }

    /// The vendor table's built-in names.
    public static func builtIn(_ vendor: VendorDescriptor) -> [AnthropicModel] {
        vendor.visionHint.models.map {
            AnthropicModel(id: $0, displayName: displayName(for: $0), seesImages: true, effortLevels: nil)
        }
    }

    /// A readable name made from a model id: `claude-opus-5-5` becomes
    /// "Claude Opus 5.5". Only for ids the endpoint did not name.
    static func displayName(for id: String) -> String {
        var words: [String] = []
        var number: [String] = []
        for part in id.split(separator: "-").map(String.init) {
            if !part.isEmpty, part.allSatisfy(\.isNumber), part.count <= 2 {
                number.append(part)
                continue
            }
            if !number.isEmpty {
                words.append(number.joined(separator: "."))
                number = []
            }
            words.append(part.prefix(1).uppercased() + part.dropFirst())
        }
        if !number.isEmpty { words.append(number.joined(separator: ".")) }
        return words.joined(separator: " ")
    }

    struct Page {
        var models: [AnthropicModel]
        var hasMore: Bool
        var lastID: String?
    }

    private static func fetch(_ request: ProviderRequest, transport: ProviderTransport, vendor: VendorDescriptor)
        async throws -> Page
    {
        let response: WireResponse
        let body: Data
        do {
            response = try await transport.send(request, to: vendor)
            body = try await StreamingCall<AnthropicEventDecoder>.collect(response.body, limit: bodyLimit)
        } catch {
            throw ProviderError.wrap(error)
        }
        guard (200..<300).contains(response.status) else {
            throw ProviderError.http(status: response.status, headers: response.headers, body: body)
        }
        guard let page = parse(body) else {
            throw ProviderError(
                .badReply, status: response.status, code: "models_not_json",
                requestID: ProviderError.requestID(in: response.headers))
        }
        return page
    }

    /// One page: `{"data":[...],"has_more":bool,"last_id":"..."}`.
    static func parse(_ body: Data) -> Page? {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
            let data = object["data"] as? [[String: Any]]
        else { return nil }
        let models = data.compactMap(model)
        return Page(models: models, hasMore: object["has_more"] as? Bool ?? false, lastID: object["last_id"] as? String)
    }

    static func model(_ entry: [String: Any]) -> AnthropicModel? {
        guard let id = entry["id"] as? String, !id.isEmpty, RequestPath.isAllowed("/" + id) else { return nil }
        let name = (entry["display_name"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
        let capabilities = entry["capabilities"] as? [String: Any]
        let sees = supported(capabilities?["image_input"])
        var effort: Set<String>?
        if let tree = capabilities?["effort"] as? [String: Any] {
            if supported(tree) == false {
                effort = []
            } else {
                effort = Set(tree.compactMap { key, value in supported(value) == true ? key : nil })
            }
        }
        return AnthropicModel(id: id, displayName: name ?? displayName(for: id), seesImages: sees, effortLevels: effort)
    }

    private static func supported(_ node: Any?) -> Bool? {
        (node as? [String: Any])?["supported"] as? Bool
    }

    private static func escape(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? id
    }
}
