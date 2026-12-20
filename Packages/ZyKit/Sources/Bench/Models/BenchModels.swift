import AppCore
import Foundation
import Providers

/// The model named on the command line.
public enum ModelArgument: Sendable, Hashable {
    /// The scripted stand-in: solves the tasks from the element table and
    /// answers calibration from the picture's layout in this style.
    case fake(FakeCalibrationPlanner.Style)
    /// A model at a vendor of the vendor table, `<vendor>:<model>`.
    case vendor(id: String, model: String)

    /// `fake`, `fake:pixels`, `fake:norm1000`, `fake:blind` or `<vendor>:<model>`.
    public init?(argument: String) {
        if argument == "fake" {
            self = .fake(.pixels)
            return
        }
        guard let colon = argument.firstIndex(of: ":") else { return nil }
        let head = String(argument[..<colon])
        let tail = String(argument[argument.index(after: colon)...])
        guard !head.isEmpty, !tail.isEmpty else { return nil }
        if head == "fake" {
            guard let style = FakeCalibrationPlanner.Style(rawValue: tail) else { return nil }
            self = .fake(style)
        } else {
            self = .vendor(id: head, model: tail)
        }
    }

    public var isFake: Bool { if case .fake = self { true } else { false } }

    /// As written on the command line.
    public var label: String {
        switch self {
        case .fake(let style): style == .pixels ? "fake" : "fake:\(style.rawValue)"
        case .vendor(let id, let model): "\(id):\(model)"
        }
    }
}

/// A model under test: what it is, and a planner for calibration and for
/// each task run.
public protocol BenchModel: Sendable {
    var info: ModelInfo { get }
    var choice: ModelArgument { get }
    func calibrationPlanner() -> any Planner
    /// A planner for one run of `task`; `coordinates` is what calibration found.
    func taskPlanner(_ task: AcceptanceTask, _ language: TaskLanguage, coordinates: CoordinateSpace) -> any Planner
}

public enum BenchModels {
    /// The fake model as the task loop sees it.
    public static let fakeInfo = ModelInfo(
        vendor: "fake", model: "scripted", displayName: "Scripted model", seesImages: true, coordinates: .pixels)
}

/// The scripted stand-in for a model. Offline; nothing is sent anywhere.
public struct FakeModel: BenchModel {
    public let style: FakeCalibrationPlanner.Style
    public var info: ModelInfo { BenchModels.fakeInfo }
    public var choice: ModelArgument { .fake(style) }

    public init(style: FakeCalibrationPlanner.Style = .pixels) {
        self.style = style
    }

    public func calibrationPlanner() -> any Planner { FakeCalibrationPlanner(style) }

    public func taskPlanner(_ task: AcceptanceTask, _ language: TaskLanguage, coordinates: CoordinateSpace) -> any Planner {
        FakeSolutions.planner(task.id, language)
    }
}

/// How the scripted model solves each task: by the accessibility
/// identifiers FixtureApp gives its controls, the way a model would by
/// reading names and the screenshot.
public enum FakeSolutions {
    public static func planner(_ id: TaskID, _ language: TaskLanguage) -> ScriptedPlanner {
        switch id {
        case .t1:
            return ScriptedPlanner(
                [
                    { t in
                        guard let field = t.n("search-field"), let button = t.n("search-button") else { return nil }
                        return "type #\(field) \"Jev\"\npress #\(button)"
                    },
                    { t in t.n("result-2").map { "press #\($0)" } },
                ], finish: "done \"opened the second result\"")
        case .t2:
            let name = AcceptanceTask.name(language)
            let city = AcceptanceTask.city(language)
            return ScriptedPlanner(
                [
                    { t in
                        guard let n = t.n("form-name"), let c = t.n("form-city") else { return nil }
                        return "type #\(n) \(CommandParser.quote(name))\ntype #\(c) \(CommandParser.quote(city))"
                    }
                ], finish: "done \"filled in, not submitted\"")
        case .t3:
            let text = AcceptanceTask.message(language)
            return ScriptedPlanner(
                [
                    { t in
                        guard let contact = t.named(["张伟", "Design"]) ?? t.named(["张伟", "设计"]) else { return nil }
                        return "press #\(contact.id)"
                    },
                    { t in t.n("chat-input").map { "type #\($0) \(CommandParser.quote(text))\npress return" } },
                ], finish: "done \"sent\"")
        case .t4:
            return ScriptedPlanner(
                [
                    { t in
                        let points = (1...4).compactMap { t.element("about-point-\($0)") }
                        guard points.count == 4 else { return nil }
                        let text = points.map { $0.value ?? $0.title ?? $0.label ?? "" }.joined(separator: " ")
                        // An answer and the end in one reply: `say` alone would
                        // mean the model waits for the user.
                        return "say \(CommandParser.quote(text))\ndone \"summarised the page\""
                    }
                ])
        case .t5:
            return ScriptedPlanner(
                [{ t in t.n(AcceptanceTask.archiveIcon).map { "press #\($0)" } }], finish: "done \"archived\"")
        }
    }
}

/// A model at a vendor of the vendor table, in any of its wire formats, or
/// on the ChatGPT plan (`chatgpt:<model>`), with the key or sign-in the app
/// saved in the keychain. Requests go through the provider transport, so
/// the address, key and consent checks apply; consent is given for this run
/// only, by the person running the bench.
public struct VendorBenchModel: BenchModel {
    public let info: ModelInfo
    public let choice: ModelArgument
    let models: TaskModels
    let model: ModelChoice

    /// Why the model cannot be used, in fixed English; nil when it can.
    public static func unavailable(_ id: String, catalog: VendorCatalog) -> String? {
        if id == ChatGPTEndpoints.apiVendorID { return nil }
        guard let vendor = catalog[id], !vendor.isTemplate, vendor.baseURL != nil else { return "unknown vendor" }
        return nil
    }

    /// Where requests for `id` go, for the consent question: the vendor's
    /// address, and for the ChatGPT plan its sign-in server and model API.
    public static func addresses(_ id: String, catalog: VendorCatalog) -> [(vendor: String, address: ServiceAddress)] {
        if id == ChatGPTEndpoints.apiVendorID {
            return ChatGPTEndpoints.production.consentScopes().map { ($0.vendor, $0.address) }
        }
        guard let vendor = catalog[id], let base = vendor.baseURL else { return [] }
        return [(vendor.id, base)]
    }

    public init(
        id: String, model: String, catalog: VendorCatalog, consents: any ConsentChecking, fast: Bool = false,
        imageDetail: String? = nil
    ) {
        let wire = URLSessionWire()
        let chatGPT = id == ChatGPTEndpoints.apiVendorID ? ChatGPTSession.shared(consents: consents, wire: wire) : nil
        models = TaskModels(
            catalog: catalog, consents: consents, credentials: KeychainStore(), wire: wire, chatGPT: chatGPT,
            refusedFields: StoredRefusedFields(backend: MemorySettingsBackend()), fastReplies: { fast },
            imageDetail: imageDetail)
        self.model = ModelChoice(vendor: id, model: model)
        choice = .vendor(id: id, model: model)
        let names = catalog[id]?.names.en ?? "ChatGPT"
        info = ModelInfo(vendor: id, model: model, displayName: "\(names) \(model)", seesImages: true, coordinates: .pixels)
    }

    public func calibrationPlanner() -> any Planner { planner(.pixels) }

    /// What a live conversation takes from the task model, as in the app:
    /// the planner finds what the element table lacks, the judge checks the
    /// screen.
    public func livePieces(clock: any SessionClock) -> (
        grounder: (any LiveGrounder)?, checker: (any LiveChecker)?, judge: (any Judge)?
    ) {
        let planning = try? models.planning(task: model, judge: nil, clock: clock)
        return (
            planning.map { PlannerGrounder(planner: $0.planner) }, planning?.judge.map { JudgeChecker(judge: $0) },
            planning?.judge
        )
    }

    /// The task model as the judge, which is what the app uses when no
    /// judge model is chosen.
    public func judge(clock: any SessionClock) -> (any Judge)? {
        models.judge(model, clock: clock)
    }

    public func taskPlanner(_ task: AcceptanceTask, _ language: TaskLanguage, coordinates: CoordinateSpace) -> any Planner {
        planner(coordinates)
    }

    /// A planner for a task outside the acceptance set (the web tasks).
    public func planner(coordinates: CoordinateSpace) -> any Planner { planner(coordinates) }

    private func planner(_ coordinates: CoordinateSpace) -> any Planner {
        do {
            return try models.planner(model, coordinates: coordinates)
        } catch {
            return UnusablePlanner(info: info, problem: error)
        }
    }
}

/// Stands in when the model cannot be used: every request fails at once.
struct UnusablePlanner: Planner {
    let info: ModelInfo
    let problem: ModelSetupProblem

    func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: problem) }
    }
}

/// Consent the person running the bench gave at the terminal, for one
/// vendor at one address, for this process only. Nothing is stored.
public struct RunConsent: ConsentChecking {
    public let agreed: [(vendor: String, address: ServiceAddress)]

    public init(vendor: String, address: ServiceAddress) {
        agreed = [(vendor, address)]
    }

    /// Several services at once (the ChatGPT plan: its sign-in server and model API).
    public init(_ agreed: [(vendor: String, address: ServiceAddress)]) {
        self.agreed = agreed
    }

    public func check(_ scope: ConsentScope) -> ConsentCheck {
        guard agreed.contains(where: { $0.vendor == scope.vendor && $0.address == scope.address }) else {
            return .needed(ConsentNeed(reason: .never, missing: scope.categories))
        }
        return .granted
    }
}
