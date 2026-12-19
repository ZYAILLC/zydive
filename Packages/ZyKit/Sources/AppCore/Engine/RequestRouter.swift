import Foundation

/// Where a request goes before any model is asked.
public enum RequestRoute: Hashable, Sendable {
    /// Stop the task that runs (no model, no line).
    case stop
    /// An instant command: ordinary lines, run through the command runner
    /// like a model's, without a model.
    case instant(InstantIntent)
    /// Everything else: the task loop and the model.
    case model
}

/// Matches a request against the instant commands first.
///
/// Instant commands act, so they only apply in the modes that act
/// (background, takeover). In a dry run or explain mode the request goes to
/// the model, which lists or explains the steps; nothing acts. "Stop" stops
/// in every mode.
public enum RequestRouter {
    public static func route(_ text: String, mode: RunMode, context: InstantContext = InstantContext()) -> RequestRoute {
        guard let intent = Instant.match(text, context: context) else { return .model }
        if intent == .stop { return .stop }
        return mode.performsInput ? .instant(intent) : .model
    }
}

/// Why a task cannot start with the chosen model. Nothing was sent.
public enum ModelSetupProblem: Error, Hashable, Sendable {
    /// No task model is set up.
    case noModel
    /// The vendor id is not in the vendor table.
    case unknownVendor
    /// The user has not agreed to send task content to this vendor and
    /// address (or the notice changed since): ask again before any request.
    case consentNeeded
    /// The ChatGPT plan is chosen but there is no usable sign-in.
    case notSignedIn
}

/// The models a task uses.
public struct PlanningModels: Sendable {
    public var planner: any Planner
    /// The fast judge; nil when none is set up.
    public var judge: (any Judge)?
    /// Identifies the choice (vendor and model of both): a task loop is
    /// kept while it stays the same.
    public var key: String
    /// Single-model mode: no judge by choice, the planner's `done` is trusted.
    public var trustsDone: Bool

    public init(planner: any Planner, judge: (any Judge)?, key: String, trustsDone: Bool = false) {
        self.trustsDone = trustsDone
        self.planner = planner
        self.judge = judge
        self.key = key
    }
}
