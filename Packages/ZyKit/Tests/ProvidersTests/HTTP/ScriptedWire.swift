import AppCore
import Foundation
import Synchronization
import Testing
import TestSupport

@testable import Providers

/// A network that answers each opened request with the next scripted reply
/// and records what it was asked to send.
final class ScriptedWire: NetworkWire {
    enum Reply: Sendable {
        /// Status, headers (names lowercased), body pieces, and optionally an
        /// error that ends the body after the pieces (a dropped connection).
        case response(status: Int, headers: [String: String] = [:], pieces: [Data], thenFail: URLError? = nil)
        /// The connection fails before any response.
        case fail(URLError)

        static func sse(_ text: String, chunk: Int? = nil, headers: [String: String] = [:]) -> Reply {
            .response(status: 200, headers: ["content-type": "text/event-stream"].merging(headers) { $1 }, pieces: split(Data(text.utf8), chunk))
        }

        static func sse(_ data: Data, cuts: [Int]) -> Reply {
            var pieces: [Data] = []
            var start = 0
            for cut in cuts.sorted() where cut > start && cut < data.count {
                pieces.append(data[start..<cut])
                start = cut
            }
            pieces.append(data[start...])
            return .response(status: 200, headers: ["content-type": "text/event-stream"], pieces: pieces)
        }

        static func json(_ status: Int, _ body: String, headers: [String: String] = [:]) -> Reply {
            .response(status: status, headers: ["content-type": "application/json"].merging(headers) { $1 }, pieces: [Data(body.utf8)])
        }

        static func split(_ data: Data, _ size: Int?) -> [Data] {
            guard let size, size > 0 else { return [data] }
            return stride(from: 0, to: data.count, by: size).map { data[$0..<min($0 + size, data.count)] }
        }
    }

    private let script: Mutex<[Reply]>
    private let opened = Mutex<[ClearedRequest]>([])

    init(_ replies: [Reply]) {
        script = Mutex(replies)
    }

    var requests: [ClearedRequest] { opened.withLock { $0 } }

    /// The JSON body of request `index`.
    func body(_ index: Int = 0) throws -> [String: Any] {
        let request = try #require(requests.indices.contains(index) ? requests[index] : nil)
        let data = try #require(request.urlRequest.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func open(_ request: ClearedRequest) async throws -> WireResponse {
        opened.withLock { $0.append(request) }
        let next = script.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        switch next {
        case nil:
            throw URLError(.cannotConnectToHost)
        case .fail(let error):
            throw error
        case .response(let status, let headers, let pieces, let failure):
            let body = AsyncThrowingStream<Data, any Error> { c in
                for piece in pieces { c.yield(piece) }
                if let failure { c.finish(throwing: failure) } else { c.finish() }
            }
            return WireResponse(status: status, headers: headers, body: body)
        }
    }
}

/// Everything a planner stream produced.
struct Collected {
    var text = ""
    var pieces: [String] = []
    var usage: [TokenUsage] = []
    var finished = false
    var error: (any Error)?

    var providerError: ProviderError? { error as? ProviderError }

    static func of(_ stream: AsyncThrowingStream<PlanEvent, any Error>) async -> Collected {
        var out = Collected()
        do {
            for try await event in stream {
                switch event {
                case .text(let t):
                    out.text += t
                    out.pieces.append(t)
                case .usage(let u): out.usage.append(u)
                case .finished: out.finished = true
                }
            }
        } catch {
            out.error = error
        }
        return out
    }
}

/// A sleeper that records the waits it was asked for and returns at once.
final class RecordingSleeper: Sendable {
    private let waits = Mutex<[Double]>([])
    var recorded: [Double] { waits.withLock { $0 } }
    var sleep: @Sendable (Double) async throws -> Void {
        { [self] seconds in self.waits.withLock { $0.append(seconds) } }
    }
}

/// A transport whose user agreed to `v` for task content.
func agreedTransport(_ v: VendorDescriptor, wire: any NetworkWire, key: String = "sk-test-planner-0000000000000000", log: AppLog? = nil)
    -> ProviderTransport
{
    let consents = settingsConsents()
    agree(consents, v)
    return ProviderTransport(consents: consents, credentials: FakeCredentials([v.id: key]), wire: wire, log: log)
}

let testModel = ModelInfo(
    vendor: "openai", model: "gpt-test", displayName: "GPT Test", seesImages: true, coordinates: .pixels)

func planRequest(frame: Bool = true, context: String = "Task: open the file menu.") -> PlanRequest {
    PlanRequest(
        instructions: "You operate a Mac. Reply with command lines.", context: context,
        frame: frame ? FakeScreen.frame(seq: 7) : nil, table: nil, userLanguage: "en")
}

/// A Responses planner over `wire` with OpenAI's vendor entry.
func responsesPlanner(
    _ wire: any NetworkWire, options: ResponsesOptions? = nil, sleeper: RecordingSleeper = RecordingSleeper(),
    log: AppLog? = nil
) -> ResponsesPlanner {
    let v = vendor("openai")
    return ResponsesPlanner(
        info: testModel, vendor: v, transport: agreedTransport(v, wire: wire, log: log),
        options: options ?? .apiKey(vendor: v, model: testModel.model), log: log, sleep: sleeper.sleep)
}

/// A sample stream from `fixtures/responses`.
func responsesSample(_ name: String) throws -> Data {
    try Fixtures.data("responses/\(name).sse", in: Bundle.module)
}

/// A small deterministic generator (SplitMix64) for random splits.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
