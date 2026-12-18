import AppCore
import Foundation

/// A model the user can pick in settings.
public struct ModelOption: Hashable, Sendable, Identifiable {
    public var vendor: String
    /// Model id as sent to the API.
    public var model: String
    public var displayName: String
    /// False: it cannot take screenshots, so it cannot run tasks.
    public var seesImages: Bool
    /// The vendor's entry passed the acceptance tasks.
    public var verified: Bool

    public init(vendor: String, model: String, displayName: String, seesImages: Bool, verified: Bool) {
        self.vendor = vendor
        self.model = model
        self.displayName = displayName
        self.seesImages = seesImages
        self.verified = verified
    }

    public var id: String { vendor + "/" + model }

    public var choice: ModelChoice { ModelChoice(vendor: vendor, model: model) }
}

/// Why a key could not be added. The interface shows each one differently.
public enum KeyCheckFailure: Error, Hashable, Sendable {
    /// What was typed cannot be a key (empty, spaces inside, not plain text).
    case notAKey(Secret.Problem)
    /// The vendor does not accept the key.
    case wrongKey
    /// The key works but its account has no credit or quota left.
    case noQuota
    /// The vendor could not be reached.
    case network
    /// The vendor does not serve this country or region.
    case region
    /// The vendor refused access for another reason.
    case refused
    /// The key works but none of its models can be used.
    case noModels
    /// The user has not agreed to contacting this vendor.
    case consentNeeded
    /// Anything else; `detail` is a short code for the details line
    /// (kind and HTTP status), never the vendor's message.
    case other(detail: String)
}

/// The result of checking a key.
public enum KeyCheckResult: Hashable, Sendable {
    /// The key works. `models` are the vendor's models, the ones that can
    /// see images first; `probed` is the model the test request went to.
    case connected(models: [ModelOption], probed: String?)
    case failed(KeyCheckFailure)

    public var failure: KeyCheckFailure? {
        if case .failed(let f) = self { return f }
        return nil
    }
}

/// Checks an API key the way the add-key form does: lists the vendor's
/// models (a wrong key, a refused region or no network shows here), then
/// sends the smallest possible request to one model (an account without
/// credit shows here). Neither request carries anything of the user's: the
/// test request asks for one short word. Both go through the provider
/// transport, so the user must have agreed to contacting the vendor.
///
/// The key being checked is never saved here; the caller saves it once the
/// check passed.
public struct APIKeyCheck: Sendable {
    public let consents: any ConsentChecking
    public let wire: any NetworkWire
    public let log: AppLog?

    public init(consents: any ConsentChecking, wire: any NetworkWire, log: AppLog? = nil) {
        self.consents = consents
        self.wire = wire
        self.log = log
    }

    /// Checks `key` (nil: the key the vendor's `credentials` hold) against
    /// `vendor`. `preferred` names the model to send the test request to.
    public func check(
        _ vendor: VendorDescriptor, key: Secret?, credentials: (any CredentialSource)? = nil, preferred: String? = nil
    ) async -> KeyCheckResult {
        let source: any CredentialSource = key.map { OneKey(vendor: vendor.id, secret: $0) } ?? credentials ?? NoKey()
        let transport = ProviderTransport(consents: consents, credentials: source, wire: wire, log: log)
        let models: [ModelOption]
        switch await listModels(vendor, transport: transport) {
        case .success(let list): models = list
        case .failure(let failure): return .failed(failure)
        }
        let seeing = models.filter(\.seesImages)
        guard let probe = preferred.flatMap({ p in models.first { $0.model == p } }) ?? seeing.first ?? models.first else {
            return .failed(.noModels)
        }
        if let failure = await sendProbe(vendor, model: probe.model, transport: transport) { return .failed(failure) }
        return .connected(models: models, probed: probe.model)
    }

    /// The vendor's models, read with `credentials`. Falls back to the
    /// models the vendor table knows when the vendor has no model list.
    public func models(_ vendor: VendorDescriptor, credentials: any CredentialSource) async -> Result<[ModelOption], KeyCheckFailure> {
        let transport = ProviderTransport(consents: consents, credentials: credentials, wire: wire, log: log)
        return await listModels(vendor, transport: transport)
    }

    // MARK: - Requests

    static let probeText = "Reply with the word OK."
    static let bodyLimit = 512 * 1024

    private func listModels(_ vendor: VendorDescriptor, transport: ProviderTransport) async
        -> Result<[ModelOption], KeyCheckFailure>
    {
        guard let path = vendor.modelsEndpoint else {
            let known = vendor.visionHint.models.map {
                ModelOption(vendor: vendor.id, model: $0, displayName: $0, seesImages: true, verified: vendor.verified)
            }
            return .success(known)
        }
        let listPath = vendor.wireProtocol == .geminiGenerateContent && !path.contains("?") ? path + "?pageSize=1000" : path
        var headers = ["Accept": "application/json"]
        if vendor.wireProtocol == .anthropicMessages { headers["anthropic-version"] = Self.anthropicVersion }
        let request = ProviderRequest(method: .get, path: listPath, headers: headers, carries: [], timeout: 20)
        switch await send(request, to: vendor, transport: transport) {
        case .failure(let f):
            return .failure(f)
        case .success(let body):
            let list = ModelListReader.read(body, for: vendor)
            return list.isEmpty ? .failure(.noModels) : .success(list)
        }
    }

    static let anthropicVersion = "2023-06-01"

    /// The smallest request the protocol has; nil when it went through.
    private func sendProbe(_ vendor: VendorDescriptor, model: String, transport: ProviderTransport) async -> KeyCheckFailure? {
        guard let request = Self.probeRequest(vendor, model: model) else { return nil }
        switch await send(request, to: vendor, transport: transport) {
        case .success:
            return nil
        case .failure(let f):
            // The model list already showed the key works; only an empty
            // account, a refused region or a lost connection matter here.
            switch f {
            case .noQuota, .region, .network, .wrongKey, .consentNeeded: return f
            default: return nil
            }
        }
    }

    static func probeRequest(_ vendor: VendorDescriptor, model: String) -> ProviderRequest? {
        let json: [String: Any]
        var headers = ["Content-Type": "application/json", "Accept": "application/json"]
        let path: String
        switch vendor.wireProtocol {
        case .responses:
            path = "/responses"
            json = ["model": model, "input": probeText, "max_output_tokens": 16, "store": false]
        case .chatCompletions:
            path = "/chat/completions"
            var o: [String: Any] = [
                "model": model, "messages": [["role": "user", "content": probeText]], "max_tokens": 1,
            ]
            if case .object(let extra)? = vendor.thinking.minimum(for: model),
                let fields = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(JSONValue.object(extra))) as? [String: Any]
            {
                o.merge(fields) { current, _ in current }
            }
            json = o
        case .anthropicMessages:
            path = "/messages"
            headers["anthropic-version"] = anthropicVersion
            json = ["model": model, "max_tokens": 1, "messages": [["role": "user", "content": probeText]]]
        case .geminiGenerateContent:
            guard let escaped = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/", "?", "#"]))
            else { return nil }
            path = "/models/\(escaped):generateContent"
            json = ["contents": [["parts": [["text": probeText]]]], "generationConfig": ["maxOutputTokens": 1]]
        }
        guard let body = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return nil }
        return ProviderRequest(method: .post, path: path, headers: headers, body: body, carries: [], timeout: 30)
    }

    private func send(_ request: ProviderRequest, to vendor: VendorDescriptor, transport: ProviderTransport) async
        -> Result<Data, KeyCheckFailure>
    {
        do {
            let response = try await transport.send(request, to: vendor)
            var body = Data()
            for try await piece in response.body {
                body.append(piece.prefix(Self.bodyLimit - body.count))
                if body.count >= Self.bodyLimit { break }
            }
            guard (200..<300).contains(response.status) else {
                return .failure(
                    Self.classify(ProviderError.http(status: response.status, headers: response.headers, body: body), body: body))
            }
            return .success(body)
        } catch let refusal as TransportRefusal {
            switch refusal {
            case .consentNeeded: return .failure(.consentNeeded)
            case .missingKey: return .failure(.wrongKey)
            default: return .failure(.other(detail: "refused"))
            }
        } catch {
            let wrapped = ProviderError.wrap(error)
            if wrapped is CancellationError { return .failure(.network) }
            if let p = wrapped as? ProviderError { return .failure(Self.classify(p, body: Data())) }
            return .failure(.network)
        }
    }

    /// What a failed request means for the person adding the key.
    static func classify(_ error: ProviderError, body: Data) -> KeyCheckFailure {
        let text = (String(decoding: body.prefix(4096), as: UTF8.self) + " " + (error.message ?? "")).lowercased()
        // Gemini says a wrong key with HTTP 400 and API_KEY_INVALID.
        if text.contains("api_key_invalid") || text.contains("api key not valid") || text.contains("invalid api key")
            || text.contains("incorrect api key")
        {
            return .wrongKey
        }
        if ["user location is not supported", "unsupported_country", "country, region, or territory not supported",
            "not available in your country", "region is not supported"].contains(where: text.contains)
        {
            return .region
        }
        switch error.kind {
        case .unauthorized: return .wrongKey
        case .forbidden(let region): return region ? .region : .refused
        case .quotaExceeded: return .noQuota
        case .network, .truncated: return .network
        default: break
        }
        if ["credit balance", "insufficient_quota", "insufficient balance", "billing", "quota", "arrearage",
            "account balance"].contains(where: text.contains)
        {
            return .noQuota
        }
        var detail = error.kindCode
        if let status = error.status { detail += " \(status)" }
        return .other(detail: detail)
    }
}

/// The one key being checked, for one vendor.
struct OneKey: CredentialSource {
    let vendor: String
    let secret: Secret

    func credential(for vendor: String) async throws -> Secret? {
        vendor == self.vendor ? secret : nil
    }
}

struct NoKey: CredentialSource {
    func credential(for vendor: String) async throws -> Secret? { nil }
}

/// Reads a vendor's model list into options.
public enum ModelListReader {
    /// Model ids that are never chat models (embeddings, speech, images).
    static let notChat = [
        "embed", "tts", "whisper", "dall-e", "moderation", "transcribe", "realtime", "audio", "image", "imagen",
        "veo", "aqa", "davinci", "babbage", "search", "computer-use", "rerank", "speech",
    ]

    public static func read(_ body: Data, for vendor: VendorDescriptor) -> [ModelOption] {
        guard let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return [] }
        var entries: [(id: String, name: String, fields: [String: Any])] = []
        if vendor.wireProtocol == .geminiGenerateContent {
            for m in o["models"] as? [[String: Any]] ?? [] {
                guard let full = m["name"] as? String else { continue }
                let methods = m["supportedGenerationMethods"] as? [String] ?? ["generateContent"]
                guard methods.contains("generateContent") || methods.contains("streamGenerateContent") else { continue }
                let id = full.hasPrefix("models/") ? String(full.dropFirst("models/".count)) : full
                entries.append((id, (m["displayName"] as? String) ?? id, m))
            }
        } else {
            for m in o["data"] as? [[String: Any]] ?? o["models"] as? [[String: Any]] ?? [] {
                guard let id = (m["id"] as? String) ?? (m["name"] as? String), !id.isEmpty else { continue }
                let name = (m["display_name"] as? String) ?? (m["name"] as? String) ?? id
                entries.append((id, name.isEmpty ? id : name, m))
            }
        }
        var seen = Set<String>()
        let options = entries.compactMap { e -> ModelOption? in
            let lower = e.id.lowercased()
            guard seen.insert(e.id).inserted, !notChat.contains(where: lower.contains) else { return nil }
            return ModelOption(
                vendor: vendor.id, model: e.id, displayName: e.name, seesImages: seesImages(e.id, raw: e.fields, hint: vendor.visionHint),
                verified: vendor.verified)
        }
        // Models that can see the screen first, the vendor's own order kept.
        return options.filter(\.seesImages) + options.filter { !$0.seesImages }
    }

    static func seesImages(_ id: String, raw: [String: Any], hint: VisionHint) -> Bool {
        switch hint.source {
        case .modelList, .installed:
            return true
        case .knownModels:
            return hint.models.contains { id == $0 || id.hasPrefix($0 + "-") }
        case .modelField:
            guard let path = hint.field else { return false }
            var value: Any? = raw
            for part in path.split(separator: ".") { value = (value as? [String: Any])?[String(part)] }
            if let b = value as? Bool { return b }
            if let list = value as? [String] { return list.contains("image") }
            return false
        case .user:
            return false
        }
    }
}
