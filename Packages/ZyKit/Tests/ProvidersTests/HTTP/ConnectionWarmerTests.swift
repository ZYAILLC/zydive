import AppCore
import Foundation
import Synchronization
import Testing

@testable import Providers

/// What a warm-up sends, and that it is not repeated too often.
@Suite struct ConnectionWarmerTests {
    final class Clock: Sendable {
        let now = Mutex(100.0)
        var read: @Sendable () -> Double { { [self] in self.now.withLock { $0 } } }
    }

    @Test func sendsOneGETToTheModelListCarryingNoContent() async throws {
        let wire = ScriptedWire([.json(200, #"{"data":[]}"#)])
        let v = vendor("openai")
        let warmer = ConnectionWarmer(transport: agreedTransport(v, wire: wire))
        #expect(await warmer.warm(v) == .warmed)
        let request = try #require(wire.requests.first).urlRequest
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/models")
        #expect(request.httpBody == nil)
    }

    @Test func aVendorWarmedRecentlyIsSkippedUntilTheIntervalPasses() async {
        let clock = Clock()
        let wire = ScriptedWire([.json(200, "{}"), .json(200, "{}")])
        let v = vendor("openai")
        let warmer = ConnectionWarmer(transport: agreedTransport(v, wire: wire), minimumInterval: 60, clock: clock.read)
        #expect(await warmer.warm(v) == .warmed)
        clock.now.withLock { $0 += 59 }
        #expect(await warmer.warm(v) == .skipped)
        clock.now.withLock { $0 += 2 }
        #expect(await warmer.warm(v) == .warmed)
        #expect(wire.requests.count == 2)
    }

    @Test func aFailedWarmUpCanBeTriedAgainAtOnce() async {
        let wire = ScriptedWire([.fail(URLError(.notConnectedToInternet)), .json(200, "{}")])
        let v = vendor("openai")
        let warmer = ConnectionWarmer(transport: agreedTransport(v, wire: wire))
        #expect(await warmer.warm(v) == .failed)
        #expect(await warmer.warm(v) == .warmed)
    }

    @Test func withoutConsentNothingIsSent() async {
        let wire = ScriptedWire([.json(200, "{}")])
        let transport = ProviderTransport(consents: settingsConsents(), credentials: FakeCredentials(), wire: wire)
        #expect(await ConnectionWarmer(transport: transport).warm(vendor("openai")) == .failed)
        #expect(wire.requests.isEmpty)
    }
}
