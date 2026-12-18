import AppCore
import Foundation

/// Checks a key or a local server with the vendor's smallest request: its
/// model list (`modelsEndpoint`), which carries no user content.
///
/// The request goes through the provider transport like every other, so
/// the vendor and address must be agreed (with no content kinds) before;
/// `agreeToContact` records exactly that and is meant to be called from
/// the user's own button press. A key being checked is held in memory only
/// (`OneKey`) and saved by the caller after the check passed.
public struct ConnectionCheck: Sendable {
    public let consents: ConsentStore
    public let wire: any NetworkWire
    public let log: AppLog?
    /// Seconds before a check gives up.
    public let timeout: TimeInterval

    public init(consents: ConsentStore, wire: any NetworkWire, log: AppLog? = nil, timeout: TimeInterval = 15) {
        self.consents = consents
        self.wire = wire
        self.log = log
        self.timeout = timeout
    }

    /// Records that the user agreed to contact `vendor` without sending any
    /// of their content (checking a key, listing models).
    public func agreeToContact(_ vendor: VendorDescriptor) {
        guard let base = vendor.baseURL else { return }
        let scope = ConsentScope(vendor: vendor.id, address: base, categories: [])
        if !consents.check(scope).isGranted { consents.grant(scope) }
    }

    /// The models `key` may use at `vendor`, in the vendor's order. Throws
    /// `ConnectFailure`.
    public func models(vendor: VendorDescriptor, key: Secret?) async throws -> [String] {
        guard let path = vendor.modelsEndpoint else { throw ConnectFailure.other }
        let transport = ProviderTransport(
            consents: consents, credentials: OneKey(vendor: vendor.id, key: key), wire: wire, log: log)
        let request = ProviderRequest(
            method: .get, path: path, headers: ["Accept": "application/json"], carries: [], timeout: timeout)
        let response: WireResponse
        do {
            response = try await transport.send(request, to: vendor)
        } catch {
            throw Self.failure(error, local: vendor.isOnThisMac)
        }
        let body: Data
        do {
            body = try await Self.collect(response.body, limit: Self.bodyLimit)
        } catch {
            throw Self.failure(error, local: vendor.isOnThisMac)
        }
        guard (200..<300).contains(response.status) else {
            throw Self.failure(ProviderError.http(status: response.status, headers: response.headers, body: body), local: vendor.isOnThisMac)
        }
        let models = Self.modelIDs(in: body)
        guard !models.isEmpty else { throw ConnectFailure.noModels }
        return models
    }

    static let bodyLimit = 4 * 1024 * 1024

    /// Model ids from the list formats in use: `{"data":[{"id"}]}` (OpenAI,
    /// Anthropic and the compatible servers) and `{"models":[{"name"}]}`
    /// (Gemini, `models/` dropped). Duplicates are dropped, order kept.
    static func modelIDs(in body: Data) -> [String] {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return [] }
        var ids: [String] = []
        if let data = object["data"] as? [[String: Any]] {
            ids = data.compactMap { $0["id"] as? String }
        } else if let models = object["models"] as? [[String: Any]] {
            ids = models.compactMap { m in
                (m["name"] as? String).map { $0.hasPrefix("models/") ? String($0.dropFirst("models/".count)) : $0 }
            }
        }
        var seen = Set<String>()
        return ids.filter { !$0.isEmpty && $0.count <= 200 && seen.insert($0).inserted }
    }

    /// What went wrong, in the words the interface has.
    static func failure(_ error: any Error, local: Bool) -> ConnectFailure {
        if let f = error as? ConnectFailure { return f }
        if error is CancellationError { return .cancelled }
        if let refusal = error as? TransportRefusal {
            return refusal == .missingKey ? .badKey : .other
        }
        if let url = error as? URLError {
            if url.code == .cancelled { return .cancelled }
            if local, [.cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .timedOut].contains(url.code) {
                return .notRunning
            }
            return .network
        }
        guard let p = error as? ProviderError else { return .other }
        switch p.kind {
        case .unauthorized: return .badKey
        case .forbidden(let region): return region ? .regionUnsupported : .badKey
        case .quotaExceeded: return .noCredit
        case .network: return local ? .notRunning : .network
        case .overloaded, .rateLimited: return .network
        default: return .other
        }
    }

    static func collect(_ body: AsyncThrowingStream<Data, any Error>, limit: Int) async throws -> Data {
        var out = Data()
        for try await piece in body {
            out.append(piece)
            if out.count > limit { throw ConnectFailure.other }
        }
        return out
    }
}

/// One key for one vendor, in memory: the key being checked, before it is
/// saved anywhere.
struct OneKey: CredentialSource {
    let vendor: String
    let key: Secret?

    func credential(for vendor: String) async throws -> Secret? {
        vendor == self.vendor ? key : nil
    }
}
