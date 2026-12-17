import Foundation

/// What a failed model request means for the task.
public enum PlannerFailure: String, Hashable, Sendable {
    /// The connection dropped or timed out. Retried once when nothing of the
    /// round ran yet; otherwise the loop looks at the screen again and plans anew.
    case network
    /// The plan's or the app's usage limit is reached. The task stops at once
    /// and never switches to another model by itself.
    case quota
    /// A setup or sign-in problem that a retry cannot fix.
    case fatal
}

/// Errors that say what kind of failure they are. Providers make their
/// errors conform; anything else counts as a network failure.
public protocol PlannerFailureReporting: Error {
    var plannerFailure: PlannerFailure { get }
}

extension PlannerFailure {
    static func of(_ error: any Error) -> PlannerFailure {
        if let e = error as? any PlannerFailureReporting { return e.plannerFailure }
        return .network
    }
}

/// A streamed reply whose pieces say where they belong.
public enum PositionedPlanEvent: Sendable {
    case delta(StreamDelta)
    case usage(TokenUsage)
    case finished
}

/// A planner whose transport may deliver a piece again, out of order, or
/// start the reply over after reconnecting. The loop reads it through a
/// `StreamGuard`, so every line still runs once.
public protocol PositionedPlanner: Planner {
    func positionedStream(_ request: PlanRequest) -> AsyncThrowingStream<PositionedPlanEvent, any Error>
}
