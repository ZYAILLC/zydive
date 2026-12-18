import AppCore
import Foundation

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
/// and only while no text has arrived (a second reply could repeat
/// commands already run). Errors with a ChatGPT meaning become
/// `ChatGPTError`; the rest stay `ProviderError`.
public struct ChatGPTPlanner: Planner {
    public let info: ModelInfo
    public let session: ChatGPTSession
    let sleep: @Sendable (Double) async throws -> Void

    /// Waits before the second and third try.
    public static let backoff: [Double] = [2, 6]

    public init(info: ModelInfo, session: ChatGPTSession, sleep: @escaping @Sendable (Double) async throws -> Void) {
        self.info = info
        self.session = session
        self.sleep = sleep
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
        let inner = ResponsesPlanner(
            info: info, vendor: session.endpoints.apiVendor, transport: session.apiTransport, options: .chatGPTPlan(),
            log: session.log, sleep: sleep)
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
