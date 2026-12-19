import AppCore
import Foundation
import Providers

/// What a live conversation takes from the agent, under the settings of the
/// moment it starts.
struct LivePieces: Sendable {
    /// Finds targets on the screen when the element table has none.
    let grounder: (any LiveGrounder)?
    /// Answers the model's yes/no questions about the screen.
    let checker: (any LiveChecker)?
    /// The safety gate's quick check for the conversation's steps.
    let judge: (any Judge)?
    /// The request a task the model hands over starts with.
    let request: @Sendable (String) -> AgentRequest
}

/// The vendors with a realtime backend (OpenAI, Gemini), their keys in the
/// keychain and the user's consent to send to them. Keys are never read
/// here: only whether one is saved; the transport reads it when connecting.
struct LiveVendors {
    let catalog: VendorCatalog?
    let consents: ConsentStore
    private let keys: KeychainStore
    private let transport: ProviderTransport

    init(settings: SettingsStore) {
        catalog = try? VendorCatalog.bundled()
        consents = ConsentStore(settings: settings)
        keys = KeychainStore()
        transport = ProviderTransport(consents: consents, credentials: keys, wire: URLSessionWire())
    }

    /// Each vendor's realtime model when the user has not chosen one.
    static var defaultModels: [String: String] { LiveModels.defaults }

    func plan(_ settings: AppSettings) -> LivePlan? {
        let saved = Set(((try? keys.savedKeys()) ?? [:]).keys)
        return LivePlan.choose(setting: settings.liveModel, savedKeys: saved, defaults: Self.defaultModels)
    }

    /// A backend for `plan`, not yet connected, with what the user agrees to
    /// by starting it and the vendor's name as the island shows it.
    struct Prepared {
        let backend: any LiveBackend
        let scope: ConsentScope
        let recipient: String
    }

    func prepare(_ plan: LivePlan, language: AppLanguage) -> Prepared? {
        guard let vendor = catalog?[plan.vendor] else { return nil }
        let recipient = vendor.names.name(for: language)
        switch plan.vendor {
        case "openai":
            guard let base = vendor.baseURL else { return nil }
            let options = OpenAIRealtimeOptions(model: plan.model)
            return Prepared(
                backend: OpenAIRealtimeBackend(vendor: vendor, transport: transport, options: options),
                scope: ConsentScope(vendor: vendor.id, address: base, categories: options.carries), recipient: recipient)
        case "gemini":
            guard
                let backend = try? GeminiLiveBackend(
                    vendor: vendor, transport: transport, options: GeminiLiveOptions(model: plan.model))
            else { return nil }
            return Prepared(backend: backend, scope: backend.consentScope, recipient: recipient)
        default:
            return nil
        }
    }
}
