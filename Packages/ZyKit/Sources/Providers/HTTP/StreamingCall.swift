import AppCore
import Foundation

/// What a protocol's decoder makes of one server-sent event.
public enum StreamStep: Hashable, Sendable {
    /// A piece of the model's reply.
    case text(String)
    case usage(TokenUsage)
    /// The protocol's completion event: the reply is whole.
    case completed
}

/// Reads one protocol's events. Throws `ProviderError` for the events the
/// protocol uses to report failures.
public protocol StreamEventDecoder: Sendable {
    mutating func decode(_ event: ServerSentEvent) throws -> [StreamStep]
}

/// When a failed streaming request is sent again by itself.
public enum RetryPolicy: Hashable, Sendable {
    /// Never (the ChatGPT plan route, whose usage errors must not be repeated).
    case never
    /// Once, and only while no text has arrived yet (after that a second
    /// reply could repeat commands already run): for a dropped or failed
    /// connection, an overloaded vendor, a truncated reply, or a rate limit
    /// whose wait is at most `maxWait` seconds. Waits `delay` seconds first
    /// (or the vendor's `Retry-After`, if longer).
    case onceBeforeText(delay: Double, maxWait: Double)

    public static let standard = RetryPolicy.onceBeforeText(delay: 0.5, maxWait: 5)

    /// Seconds to wait before retrying after `error`, or nil for no retry.
    func delay(after error: ProviderError) -> Double? {
        guard case .onceBeforeText(let delay, let maxWait) = self, error.isTransient else { return nil }
        if case .rateLimited(let retryAfter) = error.kind, let retryAfter {
            return retryAfter <= maxWait ? max(delay, retryAfter) : nil
        }
        return delay
    }
}

/// One streaming request through the provider transport, the same for
/// every protocol: send, check the status, parse server-sent events from
/// the bytes as they arrive, and hand each event to the protocol's decoder.
///
/// - The reply succeeds only at the decoder's `.completed`; a stream that
///   ends before it fails with `.truncated`, one with no events at all
///   with the vendor's error or `.badReply`.
/// - Errors become `ProviderError` (or the transport's `TransportRefusal`).
/// - `retry` decides whether a failure is retried; never once text arrived.
/// - Cancelling the consumer (or dropping the stream) cancels the request
///   and closes the connection at once; the stream then ends with
///   `CancellationError`.
public struct StreamingCall<Decoder: StreamEventDecoder>: Sendable {
    public let transport: ProviderTransport
    public let vendor: VendorDescriptor
    public let request: ProviderRequest
    public let retry: RetryPolicy
    public let makeDecoder: @Sendable () -> Decoder
    /// Waits before a retry; tests pass one that returns at once.
    public let sleep: @Sendable (Double) async throws -> Void
    public let log: AppLog?

    /// The most of an error body that is read.
    static var errorBodyLimit: Int { 64 * 1024 }

    public init(
        transport: ProviderTransport, vendor: VendorDescriptor, request: ProviderRequest, retry: RetryPolicy,
        log: AppLog? = nil, sleep: @escaping @Sendable (Double) async throws -> Void = Self.realSleep,
        makeDecoder: @escaping @Sendable () -> Decoder
    ) {
        self.transport = transport
        self.vendor = vendor
        self.request = request
        self.retry = retry
        self.log = log
        self.sleep = sleep
        self.makeDecoder = makeDecoder
    }

    @Sendable public static func realSleep(_ seconds: Double) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }

    /// Starts the request. Text, then usage, then `.finished` on success.
    public func events() -> AsyncThrowingStream<PlanEvent, any Error> {
        let (stream, out) = AsyncThrowingStream<PlanEvent, any Error>.makeStream()
        let task = Task { await run(into: out) }
        out.onTermination = { termination in
            if case .cancelled = termination { task.cancel() }
        }
        return stream
    }

    private func run(into out: AsyncThrowingStream<PlanEvent, any Error>.Continuation) async {
        var sawText = false
        var attempt = 0
        while true {
            do {
                try Task.checkCancellation()
                try await once(into: out, sawText: &sawText)
                out.yield(.finished)
                out.finish()
                return
            } catch {
                let wrapped = ProviderError.wrap(error)
                if Task.isCancelled || wrapped is CancellationError {
                    out.finish(throwing: CancellationError())
                    return
                }
                guard let failure = wrapped as? ProviderError else {
                    out.finish(throwing: wrapped)
                    return
                }
                if !sawText, attempt == 0, let wait = retry.delay(after: failure) {
                    attempt += 1
                    await record("provider_retry", failure)
                    do {
                        try await sleep(wait)
                    } catch {
                        out.finish(throwing: CancellationError())
                        return
                    }
                    continue
                }
                await record("provider_error", failure)
                out.finish(throwing: failure)
                return
            }
        }
    }

    private func once(into out: AsyncThrowingStream<PlanEvent, any Error>.Continuation, sawText: inout Bool)
        async throws
    {
        let response = try await transport.send(request, to: vendor)
        let requestID = ProviderError.requestID(in: response.headers)
        guard (200..<300).contains(response.status) else {
            let body = try await Self.collect(response.body, limit: Self.errorBodyLimit)
            throw ProviderError.http(status: response.status, headers: response.headers, body: body)
        }
        var parser = ServerSentEventParser()
        var decoder = makeDecoder()
        var sawEvent = false
        var head = Data()
        for try await chunk in response.body {
            if !sawEvent, head.count < Self.errorBodyLimit { head.append(chunk.prefix(Self.errorBodyLimit - head.count)) }
            for event in parser.feed(chunk) {
                sawEvent = true
                let steps: [StreamStep]
                do {
                    steps = try decoder.decode(event)
                } catch var failure as ProviderError {
                    if failure.requestID == nil { failure.requestID = requestID }
                    throw failure
                }
                for step in steps {
                    switch step {
                    case .text(let text):
                        guard !text.isEmpty else { continue }
                        sawText = true
                        out.yield(.text(text))
                    case .usage(let usage):
                        out.yield(.usage(usage))
                    case .completed:
                        return
                    }
                }
            }
        }
        try Task.checkCancellation()
        guard sawEvent else {
            // Not an event stream: a gateway's error page or JSON error with status 200.
            // A 2xx status says nothing about the error, so without a code it is a bad reply.
            throw ProviderError.http(status: response.status, headers: response.headers, body: head)
        }
        throw ProviderError(.truncated, status: response.status, requestID: requestID)
    }

    /// The body, up to `limit` bytes; stops reading there.
    static func collect(_ body: AsyncThrowingStream<Data, any Error>, limit: Int) async throws -> Data {
        var data = Data()
        for try await chunk in body {
            data.append(chunk.prefix(limit - data.count))
            if data.count >= limit { break }
        }
        return data
    }

    private func record(_ kind: String, _ failure: ProviderError) async {
        guard let log else { return }
        var fields: [String: LogValue] = ["vendor": .code(vendor.id), "error": .code(failure.kindCode)]
        if let status = failure.status { fields["status"] = .int(status) }
        if let code = failure.code { fields["code"] = .code(code) }
        await log.event(kind, fields)
    }
}
