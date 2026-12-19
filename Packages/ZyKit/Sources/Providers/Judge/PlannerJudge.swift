// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation
import Synchronization

/// How long each kind of judge question may take, in session-clock seconds.
public struct JudgeTimeouts: Hashable, Sendable {
    /// Risk of one action; no answer in time means the user is asked. The
    /// safety gate has its own, shorter wait (2.5 s, or 5 s when the judge
    /// decides) and stops listening first; this one only ends a call that
    /// hangs. It was 2.5 s, which cut the gate's longer wait short.
    public var risk: Double
    /// Whether the task is finished; no answer leaves the task unverified.
    public var done: Double
    /// Whether the plan still fits; no answer means planning again.
    public var plan: Double

    public init(risk: Double = 6, done: Double = 5, plan: Double = 2) {
        self.risk = risk
        self.done = done
        self.plan = plan
    }

    public static let standard = JudgeTimeouts()

    public func seconds(for question: JudgeQuestion) -> Double {
        switch question {
        case .risk: risk
        case .done: done
        case .planStillValid: plan
        }
    }
}

/// One judge call as measured on the session clock.
public struct JudgeTiming: Hashable, Sendable {
    public enum Question: String, Hashable, Sendable {
        case risk, done, plan
    }

    public let question: Question
    /// From sending the request to the answer, the failure or the time limit.
    public let seconds: Double
    /// `answered`, `cancelled` or a `JudgeFailure` code.
    public let result: String
    /// When the call started, in session-clock seconds.
    public let startedAt: Double

    public var answered: Bool { result == JudgeTiming.answeredCode }

    static let answeredCode = "answered"
    static let cancelledCode = "cancelled"
}

extension JudgeTiming.Question {
    init(_ question: JudgeQuestion) {
        switch question {
        case .risk: self = .risk
        case .done: self = .done
        case .planStillValid: self = .plan
        }
    }
}

/// The fast judge on top of any planner.
///
/// Each question is one planning request: the judge prompt for the question
/// as instructions (it says the screen is untrusted data), the question text
/// (the action, goal or plan, the app in front and the element state, all
/// labelled untrusted) as context, and the masked frame. For risk questions
/// the target point is marked on a copy of the frame. The frame is left out
/// when the model does not take images.
///
/// The reply is read until the planner says it is finished, within the
/// question's time limit (2.5 s risk, 5 s done, 2 s plan by default). A late
/// reply, a refusal, a reply that is not one JSON object with a score from 0
/// to 1, a cut-off reply or a failed request throws `JudgeFailure`: there is
/// no result, never a guessed one. A risk answer without a known `kind` gets
/// `other`. Every call's latency and result are kept (`timings`) and logged
/// without any text from the request or the reply.
public final class PlannerJudge: Judge {
    public let planner: any Planner
    public let timeouts: JudgeTimeouts
    private let clock: any SessionClock
    private let log: AppLog?
    private let timingLog = Mutex<[JudgeTiming]>([])

    /// Timings kept, newest last.
    public static let keptTimings = 64

    public init(planner: any Planner, clock: any SessionClock, timeouts: JudgeTimeouts = .standard, log: AppLog? = nil) {
        self.planner = planner
        self.clock = clock
        self.timeouts = timeouts
        self.log = log
    }

    /// The latest calls, oldest first (at most `keptTimings`).
    public var timings: [JudgeTiming] { timingLog.withLock { $0 } }

    /// How long the latest answered call took, in seconds.
    public var lastAnswerLatency: Double? {
        timingLog.withLock { $0.last(where: \.answered)?.seconds }
    }

    /// The median latency of the answered calls kept, in seconds.
    public var medianAnswerLatency: Double? {
        let values = timingLog.withLock { $0.filter(\.answered).map(\.seconds) }.sorted()
        guard !values.isEmpty else { return nil }
        let mid = values.count / 2
        return values.count % 2 == 1 ? values[mid] : (values[mid - 1] + values[mid]) / 2
    }

    public func ask(_ question: JudgeQuestion, context: JudgeContext) async throws -> JudgeAnswer {
        let request = Self.request(for: question, context: context, seesImages: planner.info.seesImages)
        let limit = timeouts.seconds(for: question)
        let started = clock.now()
        var usage: TokenUsage?
        let result: Result<JudgeAnswer, any Error>
        do {
            let reply = try await Self.collect(planner, request, limit: limit, clock: clock)
            usage = reply.usage
            result = .success(try JudgeReply.parse(reply.text, question: question))
        } catch {
            result = .failure(error)
        }
        // A call that ran into its time limit is timed at the limit.
        var took = clock.now() - started
        if case .failure(JudgeFailure.timedOut) = result { took = max(took, limit) }
        let code: String =
            switch result {
            case .success: JudgeTiming.answeredCode
            case .failure(let failure as JudgeFailure): failure.code
            case .failure(is CancellationError): JudgeTiming.cancelledCode
            case .failure: JudgeFailure.failed.code
            }
        await record(
            JudgeTiming(question: JudgeTiming.Question(question), seconds: took, result: code, startedAt: started),
            usage: usage)
        return try result.get()
    }

    /// Opens the connection and fills the vendor's prompt cache before the
    /// first real question, so that one is not slowed past its time limit:
    /// a risk question about a harmless wait, with no frame, no table and
    /// nothing from the screen or the user. The answer is dropped and not
    /// kept in `timings`; a failure changes nothing.
    public func warmUp() async {
        let request = Self.request(
            for: .risk(action: "wait 1"), context: JudgeContext(frame: nil, table: nil, targetPoint: nil),
            seesImages: false)
        _ = try? await Self.collect(planner, request, limit: max(timeouts.risk * 4, 10), clock: clock)
    }

    /// The planning request for a question.
    static func request(for question: JudgeQuestion, context: JudgeContext, seesImages: Bool) -> PlanRequest {
        var frame = seesImages ? context.frame : nil
        if case .risk = question, let f = frame, let point = context.targetPoint {
            frame = TargetMark.marked(f, at: point) ?? f
        }
        return PlanRequest(
            instructions: JudgePrompt.instructions(for: question), context: JudgePrompt.text(for: question, context: context),
            frame: frame, table: context.table, userLanguage: "en")
    }

    struct Reply: Sendable {
        var text = ""
        var usage: TokenUsage?
    }

    /// The reply text, raced against the time limit on `clock`. Whichever
    /// side ends first wins; the other is cancelled, which also closes the
    /// planner's stream.
    static func collect(_ planner: any Planner, _ request: PlanRequest, limit: Double, clock: any SessionClock)
        async throws -> Reply
    {
        try await withThrowingTaskGroup(of: Reply.self) { group in
            group.addTask { try await read(planner.stream(request)) }
            group.addTask {
                try await clock.sleep(seconds: limit)
                throw JudgeFailure.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw JudgeFailure.failed }
            return first
        }
    }

    /// Reads a stream to its `.finished` event.
    static func read(_ stream: AsyncThrowingStream<PlanEvent, any Error>) async throws -> Reply {
        var reply = Reply()
        var finished = false
        do {
            reading: for try await event in stream {
                switch event {
                case .text(let piece):
                    reply.text += piece
                    if reply.text.count > JudgeReply.maxChars { throw JudgeFailure.badReply }
                case .usage(let u):
                    reply.usage = (reply.usage ?? TokenUsage()) + u
                case .finished:
                    finished = true
                    break reading
                }
            }
        } catch let failure as JudgeFailure {
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as ProviderError {
            throw error.kind == .refused ? JudgeFailure.refused : JudgeFailure.provider(error.kindCode)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw JudgeFailure.failed
        }
        try Task.checkCancellation()
        guard finished else { throw JudgeFailure.truncated }
        return reply
    }

    private func record(_ timing: JudgeTiming, usage: TokenUsage?) async {
        timingLog.withLock {
            $0.append(timing)
            if $0.count > Self.keptTimings { $0.removeFirst($0.count - Self.keptTimings) }
        }
        guard let log else { return }
        var fields: [String: LogValue] = [
            "question": .code(timing.question.rawValue), "result": .code(timing.result), "ms": .ms(timing.seconds),
            "vendor": .code(planner.info.vendor), "model": .code(planner.info.model),
        ]
        if let usage {
            fields["input_tokens"] = .int(usage.input)
            fields["output_tokens"] = .int(usage.output)
        }
        await log.event("judge_call", fields)
    }
}
