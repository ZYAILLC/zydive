import AppCore
import Foundation
import Observation

/// Antigravity as a choice for running tasks: the Models page row and what
/// a task needs before it goes to agy.
///
/// agy runs the whole task itself (`AgyHost`); this app only gives it its
/// tools. It is chosen like a model, under its own vendor id, and is never
/// a quick-check model. Using it needs agy installed and signed in, and the
/// user's agreement to what its tools send to agy (the screen, element
/// names and the request), like any vendor.
public enum AgyPlan {
    /// The vendor id of the choice (`ModelChoice.vendor`).
    public static let vendorID = "antigravity"
    /// agy picks its own model.
    public static let defaultModel = "default"
    public static let choice = ModelChoice(vendor: vendorID, model: defaultModel)
    /// Where agy's own service is; named in the "What gets sent" notice.
    public static let serviceHost = "antigravity.google"
    /// Instructions for installing agy (the app never installs it).
    public static let installURL = URL(string: "https://antigravity.google/docs/cli")!

    /// What tasks send through agy: the request, what its looks return,
    /// and element names. Custom instructions and memory are not sent.
    public static var consentScope: ConsentScope {
        // The host is fixed and valid; the force is checked by a test.
        ConsentScope(
            vendor: vendorID, address: try! ServiceAddress("https://\(serviceHost)"),
            categories: [.requestText, .screenshots, .appText])
    }

    public static func isChosen(_ choice: ModelChoice?) -> Bool { choice?.vendor == vendorID }
}

/// Whether agy can run tasks now.
public enum AgyAvailability: Hashable, Sendable {
    case unknown
    case checking
    case notInstalled
    /// Installed at this path, not signed in.
    case signedOut(String)
    /// Installed; `agy login --status` did not answer.
    case noAnswer(String)
    case ready(String)

    public var path: String? {
        switch self {
        case .signedOut(let p), .noAnswer(let p), .ready(let p): p
        case .unknown, .checking, .notInstalled: nil
        }
    }
}

/// The Antigravity row of the Models page.
@MainActor @Observable
public final class AgyPlanModel {
    public enum UseAnswer: Equatable, Sendable {
        case done
        /// Show "What gets sent" for `scope`, then call `agreeAndUse`.
        case needsConsent(ConsentScope)
        /// agy is not installed or not signed in.
        case notReady
    }

    public private(set) var availability: AgyAvailability = .unknown

    @ObservationIgnored public let settings: SettingsModel
    @ObservationIgnored let consents: ConsentStore
    @ObservationIgnored let probe: @Sendable () async -> AgyAvailability

    /// - Parameter probe: finds agy and asks whether the user is signed in
    ///   (`AgyPlanModel.probe(locator:environment:)` in the app).
    public init(
        settings: SettingsModel, consents: ConsentStore, probe: @escaping @Sendable () async -> AgyAvailability
    ) {
        self.settings = settings
        self.consents = consents
        self.probe = probe
    }

    /// Antigravity runs tasks now.
    public var inUse: Bool { AgyPlan.isChosen(settings.settings.taskModel) }

    /// Looks for agy and its sign-in again.
    public func refresh() async {
        availability = .checking
        availability = await probe()
    }

    /// Runs tasks with agy, or says what is needed first.
    public func use() -> UseAnswer {
        guard case .ready = availability else { return .notReady }
        guard consents.check(AgyPlan.consentScope).isGranted else { return .needsConsent(AgyPlan.consentScope) }
        settings.setTaskModel(AgyPlan.choice)
        return .done
    }

    /// The user agreed in "What gets sent".
    public func agreeAndUse() {
        guard case .ready = availability else { return }
        consents.grant(AgyPlan.consentScope)
        settings.setTaskModel(AgyPlan.choice)
    }

    /// Stops using agy and withdraws the agreement.
    public func stopUsing() {
        consents.revoke(vendor: AgyPlan.vendorID)
        settings.forgetModels(of: AgyPlan.vendorID)
    }

    /// The real check: `AgyLocator` and `agy login --status`.
    public nonisolated static func probe(locator: AgyLocator, environment: [String: String]) async -> AgyAvailability {
        guard let agy = await locator.locate() else { return .notInstalled }
        switch await AgyLocator.loginStatus(agy: agy, environment: environment) {
        case .signedIn: return .ready(agy)
        case .signedOut: return .signedOut(agy)
        case .unknown: return .noAnswer(agy)
        }
    }
}

/// What the island shows of an agy run, as task events.
///
/// agy decides every step; the island's step list and confirmations come
/// from this app's tools (`ComputerBridge`). From agy itself the island
/// gets the start, notes about slow steps, silence and refused tools, and
/// the end.
public enum AgyTaskEvents {
    /// Something to tell the user that is not a step.
    public enum Note: Hashable, Sendable {
        /// A step took longer than the slow limit.
        case slow(seconds: Int)
        /// Nothing came from agy for this long; Stop is offered.
        case quiet(seconds: Int)
        /// The agent tried a tool that is not this app's; agy refused it.
        case refusedTool(String)
    }

    /// The events and the note for one run event.
    public static func map(_ event: AgyRunEvent) -> (events: [EngineEvent], note: Note?) {
        switch event {
        case .ready:
            return ([.state(.working)], nil)
        case .tool, .text:
            return ([], nil)
        case .slow(_, let seconds):
            return ([], .slow(seconds: Int(seconds.rounded())))
        case .quiet(let seconds):
            return ([], .quiet(seconds: Int(seconds.rounded())))
        case .refusedOtherTool(let name):
            return ([], .refusedTool(name))
        case .finished(let report):
            return ([.finished(outcome(report))], nil)
        }
    }

    /// The end of the task. Done only when agy reported success and the
    /// agent called `zydive_done`; agy's answer is its model's words.
    public static func outcome(_ report: AgyReport) -> TaskOutcome {
        let answer = report.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = answer.isEmpty ? nil : answer
        let acted = report.calls.filter { $0.tool == MCPTools.act && !$0.failed && $0.state == "DONE" }.count
        switch report.outcome {
        case .completed:
            return TaskOutcome(state: .done, summary: summary, failure: nil, actionsDone: acted)
        case .unconfirmed:
            return TaskOutcome(state: .unverified, summary: summary, failure: nil, actionsDone: acted)
        case .stopped:
            return TaskOutcome(state: .stopped, summary: nil, failure: .cancelled, actionsDone: acted)
        case .failed(let failure):
            return TaskOutcome(state: .failed, summary: nil, failure: failureCode(failure), actionsDone: acted)
        }
    }

    static func failureCode(_ f: AgyFailure) -> FailureCode? {
        switch f {
        case .notInstalled, .signedOut, .loginUnknown: .permissionMissing
        case .foreignTool: .denied
        case .workspace, .access, .launch, .exited, .agentError: nil
        }
    }
}
