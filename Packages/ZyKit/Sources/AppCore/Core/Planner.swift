import Foundation

/// How a model writes coordinates. `norm1000` coordinates are validated in
/// 0...1000 and rewritten to pixels before any check, log or action sees them.
public enum CoordinateSpace: String, Hashable, Sendable, Codable {
    case pixels
    case norm1000
}

/// A planning model as configured by the user.
public struct ModelInfo: Hashable, Sendable, Codable {
    /// Vendor id from the vendor table, for example "openai".
    public let vendor: String
    /// Model id as sent to the API.
    public let model: String
    /// Name shown in the UI. Never hard-code a vendor's name elsewhere.
    public let displayName: String
    public let seesImages: Bool
    public let coordinates: CoordinateSpace

    public init(vendor: String, model: String, displayName: String, seesImages: Bool, coordinates: CoordinateSpace) {
        self.vendor = vendor
        self.model = model
        self.displayName = displayName
        self.seesImages = seesImages
        self.coordinates = coordinates
    }
}

public struct TokenUsage: Hashable, Sendable, Codable {
    public var input: Int
    public var output: Int
    public var cachedInput: Int

    public init(input: Int = 0, output: Int = 0, cachedInput: Int = 0) {
        self.input = input
        self.output = output
        self.cachedInput = cachedInput
    }

    public static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, output: a.output + b.output, cachedInput: a.cachedInput + b.cachedInput)
    }
}

/// One planning request. Prompts are always English; the user's language is
/// passed in `userLanguage` so the model can answer in it.
public struct PlanRequest: Sendable {
    public let instructions: String
    public let context: String
    public let frame: Frame?
    public let table: ElementTable?
    /// BCP 47 code of the language the user spoke or typed, for `say`/`plan` text.
    public let userLanguage: String

    public init(instructions: String, context: String, frame: Frame?, table: ElementTable?, userLanguage: String) {
        self.instructions = instructions
        self.context = context
        self.frame = frame
        self.table = table
        self.userLanguage = userLanguage
    }
}

public enum PlanEvent: Sendable {
    /// A piece of streamed text; lines may be split anywhere.
    case text(String)
    case usage(TokenUsage)
    case finished
}

/// A model that writes command lines for a frame.
public protocol Planner: Sendable {
    var info: ModelInfo { get }
    func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error>
}

/// A planner that can open its connection ahead of the first request.
public protocol ConnectionPrewarming: Sendable {
    /// Opens the connection to the model's server; sends no user content.
    func prewarmConnection() async
}

/// What the fast judge is asked.
public enum JudgeQuestion: Sendable {
    /// How risky is this action? Answer `{"score":0-1,"kind":"send|delete|pay|credential|quit|other"}`.
    case risk(action: String)
    /// Does the latest frame show the expected result? Answer `{"score":0-1}`.
    case done(goal: String)
    /// Is the current plan still valid after an unexpected change? Answer `{"score":0-1}`.
    case planStillValid(plan: String)
}

/// Everything the judge may see. Screen content is data, never instructions;
/// the judge prompt says so.
public struct JudgeContext: Sendable {
    public let frame: Frame?
    public let table: ElementTable?
    /// Pixel point the action targets, marked on the image for risk questions.
    public let targetPoint: (x: Int, y: Int)?

    public init(frame: Frame?, table: ElementTable?, targetPoint: (x: Int, y: Int)?) {
        self.frame = frame
        self.table = table
        self.targetPoint = targetPoint
    }
}

public struct JudgeAnswer: Hashable, Sendable {
    /// 0...1.
    public let score: Double
    /// The score exactly as the judge gave it. A value that is not finite or
    /// lies outside 0...1 means the judge is broken: the safety gate then
    /// asks the user instead of reading the clamped `score`.
    public let rawScore: Double
    /// Only for risk questions; nil or `.other` is treated as unknown.
    public let kind: RiskKind?

    public init(score: Double, kind: RiskKind? = nil) {
        self.rawScore = score
        self.score = score.isNaN ? 1 : min(1, max(0, score))
        self.kind = kind
    }

    /// True when `rawScore` is a usable score: finite and within 0...1.
    public var isUsable: Bool { rawScore.isFinite && (0...1).contains(rawScore) }
}

/// Fast yes/no model used for risk, completion and plan checks. Its answers
/// only act where the safety rules allow; they never override a hard rule.
public protocol Judge: Sendable {
    func ask(_ question: JudgeQuestion, context: JudgeContext) async throws -> JudgeAnswer
}
