import AppCore
import Foundation
import Synchronization

/// A planner on the ChatGPT plan: OpenAI Responses at the model API with
/// the signed-in account's access token.
///
/// The request is the Responses planner's on its ChatGPT plan route
/// (`stream: true`, `store: false`, the system prompt as `instructions`,
/// none of the fields the route refuses, no token cap). Nothing is sent
/// again by itself, except:
/// - usage or account details temporarily unavailable
///   (`subscription_sharing_usage_unavailable`, `..._user_unavailable`, an
///   admission 503): up to two more tries after a wait;
/// - `subscription_sharing_invalid_user`: one forced refresh, then one more try;
///
/// - a 400 or an unsupported-capability answer to a request that carried
///   optional fields (`reasoning`, the image `detail`): once more without
///   them, and they are left out for that model from then on;
///
/// and only while no text has arrived (a second reply could repeat
/// commands already run). Errors with a ChatGPT meaning become
/// `ChatGPTError`; the rest stay `ProviderError`.
public struct ChatGPTPlanner: Planner {
    public let info: ModelInfo
    public let session: ChatGPTSession
    let sleep: @Sendable (Double) async throws -> Void
    /// Optional request fields (the model's lowest `reasoning` effort).
    /// The route's documentation does not say it takes them, so a refusal
    /// drops them.
    public var extraFields: [String: JSONValue]
    /// The frame's `detail`, optional in the same way.
    public var imageDetail: String?

    /// Waits before the second and third try.
    public static let backoff: [Double] = [2, 6]

    /// Models (by slug) whose optional fields the route refused, for as
    /// long as the process runs.
    static let refused = Mutex<Set<String>>([])
    /// The slugs whose optional fields were refused so far.
    public static var refusedModels: Set<String> { refused.withLock { $0 } }

    public init(
        info: ModelInfo, session: ChatGPTSession, extraFields: [String: JSONValue] = [:], imageDetail: String? = nil,
        sleep: @escaping @Sendable (Double) async throws -> Void
    ) {
        self.info = info
        self.session = session
        self.extraFields = extraFields
        self.imageDetail = imageDetail
        self.sleep = sleep
    }

    /// Whether `error` says the request itself was not acceptable.
    static func refusesRequest(_ error: any Error) -> Bool {
        if let chat = error as? ChatGPTError { return chat.reason == .unsupportedCapability || chat.status == 400 }
        return (error as? ProviderError)?.status == 400
    }

    public func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        let (stream, out) = AsyncThrowingStream<PlanEvent, any Error>.makeStream()
        let task = Task { await run(request, into: out) }
        out.onTermination = { termination in
            if case .cancelled = termination { task.cancel() }
        }
        return stream
    }

    private func run(_ request: PlanRequest, into out: AsyncThrowingStream<PlanEvent, any Error>.Continuation) async {
        let hasOptional = !extraFields.isEmpty || imageDetail != nil
        var plain = !hasOptional || Self.refused.withLock { $0.contains(info.model) }
        func planner() -> ResponsesPlanner {
            var options = ResponsesOptions.chatGPTPlan(extraFields: plain ? [:] : extraFields)
            options.imageDetail = plain ? nil : imageDetail
            return ResponsesPlanner(
                info: info, vendor: session.endpoints.apiVendor, transport: session.apiTransport, options: options,
                log: session.log, sleep: sleep)
        }
        var inner = planner()
        var waits = 0
        var refreshed = false
        var sawText = false
        while true {
            do {
                try Task.checkCancellation()
                try await session.prepareForRequest()
                for try await event in inner.stream(request) {
                    if case .text(let text) = event, !text.isEmpty { sawText = true }
                    out.yield(event)
                }
                out.finish()
                return
            } catch {
                if Task.isCancelled || error is CancellationError {
                    out.finish(throwing: CancellationError())
                    return
                }
                let failure = ChatGPTSession.planError(error)
                if !plain, !sawText, Self.refusesRequest(failure) {
                    plain = true
                    Self.refused.withLock { _ = $0.insert(info.model) }
                    if let log = session.log { await log.event("chatgpt_optional_fields_refused", [:]) }
                    inner = planner()
                    continue
                }
                if let chat = failure as? ChatGPTError, !sawText {
                    if chat.waitsAndRetries, waits < Self.backoff.count {
                        await note("chatgpt_retry", chat)
                        do {
                            try await sleep(Self.backoff[waits])
                        } catch {
                            out.finish(throwing: CancellationError())
                            return
                        }
                        waits += 1
                        continue
                    }
                    if chat.refreshesAndRetries, !refreshed {
                        refreshed = true
                        await note("chatgpt_retry", chat)
                        do {
                            try await session.refresh(force: true)
                        } catch let e as ChatGPTError where e.reason == .refreshTooEarly {
                            // No new token may be had yet: report what the server said.
                            await note("chatgpt_error", chat)
                            out.finish(throwing: chat)
                            return
                        } catch {
                            out.finish(throwing: error)
                            return
                        }
                        continue
                    }
                }
                if let chat = failure as? ChatGPTError { await note("chatgpt_error", chat) }
                out.finish(throwing: failure)
                return
            }
        }
    }

    private func note(_ kind: String, _ error: ChatGPTError) async {
        guard let log = session.log else { return }
        var fields: [String: LogValue] = ["reason": .code(error.reason.rawValue)]
        if let status = error.status { fields["status"] = .int(status) }
        if let code = error.code { fields["code"] = .code(code) }
        if let param = error.param { fields["param"] = .code(param) }
        if let id = error.requestID { fields["request_id"] = .code(id) }
        await log.event(kind, fields)
    }
}
