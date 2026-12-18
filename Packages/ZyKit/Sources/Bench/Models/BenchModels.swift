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
                        guard let about = t.element("about-text"), let text = about.value ?? about.title ?? about.label
                        else { return nil }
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

/// A model at a vendor that speaks OpenAI Responses, with the key the app
/// saved in the keychain. Requests go through the provider transport, so
/// the address, key and consent checks apply; consent is given for this
/// run only, by the person running the bench.
public struct ResponsesBenchModel: BenchModel {
    public let info: ModelInfo
    public let choice: ModelArgument
    let vendor: VendorDescriptor
    let transport: ProviderTransport

    /// Why the model cannot be used, in fixed English; nil when it can.
    public static func unavailable(_ id: String, catalog: VendorCatalog) -> String? {
        guard let vendor = catalog[id], !vendor.isTemplate else { return "unknown vendor" }
        guard vendor.wireProtocol == .responses else {
            return "the \(vendor.wireProtocol.rawValue) protocol has no planner in this build yet"
        }
        return nil
    }

    public init(vendor: VendorDescriptor, model: String, consents: any ConsentChecking) {
        self.vendor = vendor
        choice = .vendor(id: vendor.id, model: model)
        info = ModelInfo(
            vendor: vendor.id, model: model, displayName: "\(vendor.names.en) \(model)", seesImages: true,
            coordinates: .pixels)
        transport = ProviderTransport(consents: consents, credentials: KeychainStore(), wire: URLSessionWire())
    }

    public func calibrationPlanner() -> any Planner { planner(info) }

    public func taskPlanner(_ task: AcceptanceTask, _ language: TaskLanguage, coordinates: CoordinateSpace) -> any Planner {
        planner(
            ModelInfo(
                vendor: info.vendor, model: info.model, displayName: info.displayName, seesImages: true,
                coordinates: coordinates))
    }

    private func planner(_ info: ModelInfo) -> ResponsesPlanner {
        ResponsesPlanner(
            info: info, vendor: vendor, transport: transport, options: .apiKey(vendor: vendor, model: info.model))
    }
}

/// Consent the person running the bench gave at the terminal, for one
/// vendor at one address, for this process only. Nothing is stored.
public struct RunConsent: ConsentChecking {
    public let vendor: String
    public let address: ServiceAddress

    public init(vendor: String, address: ServiceAddress) {
        self.vendor = vendor
        self.address = address
    }

    public func check(_ scope: ConsentScope) -> ConsentCheck {
        guard scope.vendor == vendor, scope.address == address else {
            return .needed(ConsentNeed(reason: .never, missing: scope.categories))
        }
        return .granted
    }
}
