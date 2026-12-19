import AppCore
import Foundation

/// The planner and the fast judge for a task, built from the user's model
/// choices.
///
/// Every request goes through the provider transport, so the consent gate,
/// the address rules and the key lookup apply to each one; `check` refuses
/// up front when the task's content categories are not agreed, so a task
/// never starts toward a vendor the user did not agree to.
public struct TaskModels: Sendable {
    public let catalog: VendorCatalog
    public let consents: any ConsentChecking
    public let credentials: any CredentialSource
    public let wire: any NetworkWire
    /// The ChatGPT sign-in, for models of the ChatGPT plan; nil when the
    /// plan is not available in this process.
    public let chatGPT: ChatGPTSession?
    /// Fields servers refused before (chat completions), kept between tasks.
    public let refusedFields: any RefusedFieldMemory
    public let log: AppLog?
    /// Read for each planner: OpenAI's Fast mode is on (Settings > Models).
    public let fastReplies: @Sendable () -> Bool
    /// The `detail` sent with frames to OpenAI Responses models; nil: none.
    public let imageDetail: String?
    /// Vendors whose Responses API takes `service_tier` for Fast mode.
    static let fastModeVendors: Set<String> = ["openai"]
    static let openAIVendorID = "openai"

    public init(
        catalog: VendorCatalog, consents: any ConsentChecking, credentials: any CredentialSource,
        wire: any NetworkWire, chatGPT: ChatGPTSession?, refusedFields: any RefusedFieldMemory, log: AppLog? = nil,
        fastReplies: @escaping @Sendable () -> Bool = { false }, imageDetail: String? = nil
    ) {
        self.fastReplies = fastReplies
        self.imageDetail = imageDetail
        self.catalog = catalog
        self.consents = consents
        self.credentials = credentials
        self.wire = wire
        self.chatGPT = chatGPT
        self.refusedFields = refusedFields
        self.log = log
    }

    /// The planner for `choice`. Throws when it cannot be used now.
    /// `coordinates` replaces the vendor table's coordinate space (a
    /// calibration run found another).
    public func planner(_ choice: ModelChoice?, coordinates: CoordinateSpace? = nil) throws(ModelSetupProblem)
        -> any Planner
    {
        guard let choice else { throw .noModel }
        if choice.vendor == ChatGPTEndpoints.apiVendorID {
            guard let chatGPT else { throw .notSignedIn }
            for scope in chatGPT.endpoints.consentScopes() where !consents.check(scope).isGranted {
                throw .consentNeeded
            }
            let plan = ChatGPTModel(slug: choice.model, displayName: choice.model).modelInfo
            // The model's lowest thinking setting, as with an API key: without
            // it the model thinks at its default before the first text. The
            // route may refuse it; the planner then leaves it out.
            var extra: [String: JSONValue] = [:]
            if case .object(let fields)? = catalog[Self.openAIVendorID]?.thinking.minimum(for: choice.model) { extra = fields }
            return ChatGPTPlanner(
                info: ModelInfo(
                    vendor: plan.vendor, model: plan.model, displayName: plan.displayName, seesImages: true,
                    coordinates: coordinates ?? plan.coordinates),
                session: chatGPT, extraFields: extra, imageDetail: imageDetail,
                sleep: { try await Task.sleep(for: .seconds($0)) })
        }
        let vendor = try self.vendor(choice)
        let transport = ProviderTransport(consents: consents, credentials: credentials, wire: wire, log: log)
        let info = ModelInfo(
            vendor: vendor.id, model: choice.model, displayName: "\(vendor.names.en) \(choice.model)",
            seesImages: true, coordinates: coordinates ?? Self.coordinates(vendor, model: choice.model))
        switch vendor.wireProtocol {
        case .responses:
            var options = ResponsesOptions.apiKey(vendor: vendor, model: choice.model)
            // Measured on GPT-6.1 Terra: the first text in about 1.1 s on
            // every request, against 1.2 to 2.5 s without.
            if Self.fastModeVendors.contains(vendor.id), fastReplies() { options.extraFields["service_tier"] = .string("priority") }
            if vendor.id == Self.openAIVendorID { options.imageDetail = imageDetail }
            return ResponsesPlanner(info: info, vendor: vendor, transport: transport, options: options, log: log)
        case .chatCompletions:
            return ChatCompletionsPlanner(
                info: info, vendor: vendor, transport: transport,
                options: .forVendor(vendor, model: choice.model), memory: refusedFields, log: log)
        case .anthropicMessages:
            return AnthropicPlanner(
                info: info, vendor: vendor, transport: transport,
                options: .apiKey(vendor: vendor, model: choice.model), log: log)
        case .geminiGenerateContent:
            return GeminiPlanner(
                info: info, vendor: vendor, transport: transport,
                options: .apiKey(vendor: vendor, model: choice.model), log: log)
        }
    }

    /// The planner of `task` and the judge of `judge` (the task model when
    /// no judge is chosen), as one choice for the task loop. `single`:
    /// single-model mode, no judge at all: no completion, plan or risk
    /// calls; the safety gate works from its fixed rules and the user.
    public func planning(task: ModelChoice?, judge: ModelChoice?, single: Bool = false, clock: any SessionClock)
        throws(ModelSetupProblem) -> PlanningModels
    {
        let planner = try planner(task)
        if single {
            let key = (task.map { "\($0.vendor)/\($0.model)" } ?? "-") + "|single"
            return PlanningModels(planner: planner, judge: nil, key: key, trustsDone: true)
        }
        let judgeChoice = judge ?? task
        let key = [task, judgeChoice].map { c in c.map { "\($0.vendor)/\($0.model)" } ?? "-" }.joined(separator: "|")
        return PlanningModels(planner: planner, judge: self.judge(judgeChoice, clock: clock), key: key)
    }

    /// The fast judge on `choice`, or nil when none is chosen or it cannot
    /// be used now (the safety gate then asks the user where it would have
    /// asked the judge, or uses its offline word check).
    public func judge(_ choice: ModelChoice?, clock: any SessionClock) -> (any Judge)? {
        guard let planner = try? planner(choice) else { return nil }
        return PlannerJudge(planner: planner, clock: clock, log: log)
    }

    /// The vendor of `choice`, after the consent check for task content.
    func vendor(_ choice: ModelChoice) throws(ModelSetupProblem) -> VendorDescriptor {
        // A custom server is found by the address the choice was made with;
        // the address must still give the chosen id.
        guard let vendor = catalog.resolve(choice.vendor, endpoint: choice.endpoint), let base = vendor.baseURL else {
            throw .unknownVendor
        }
        let scope = ConsentScope(vendor: vendor.id, address: base, categories: ConsentCategory.task)
        guard consents.check(scope).isGranted else { throw .consentNeeded }
        return vendor
    }

    /// How the vendor's models write coordinates. Unknown spaces (to be
    /// measured, or whatever a router's model does) start as pixels, the
    /// space the prompt describes.
    static func coordinates(_ vendor: VendorDescriptor, model: String) -> CoordinateSpace {
        switch vendor.coordinates.space(for: model) {
        case .normalized1000, .normalized999: .norm1000
        case .pixels, .measure, .followsModel, .calibrate: .pixels
        }
    }
}
