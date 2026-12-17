import Foundation
import TestSupport
import Testing

@testable import AppCore

@Suite struct FakeScreenTests {
    @Test func sendsNothingUntilStartedAndNothingAfterStop() async throws {
        let screen = FakeScreen()
        #expect(screen.sendFrame() == nil)
        #expect(!screen.hold(.cannotMask))
        try await screen.start(.display(id: nil))
        let first = try #require(screen.sendFrame())
        await screen.stop()
        #expect(screen.sendFrame() == nil)
        screen.finish()

        var received: [UInt32] = []
        for await event in screen.events {
            if case .frame(let f) = event { received.append(f.seq) }
        }
        #expect(received == [first.seq])
        #expect(screen.framesDelivered == 1)
        #expect(screen.stopCount == 1)
    }

    @Test func framesCountUpCarryTheClockTimeAndTheirOwnBytes() async throws {
        let clock = TestClock(start: 5)
        let screen = FakeScreen(clock: clock, width: 1280, height: 720)
        try await screen.start(.app(bundleID: "ai.example.fixture"))
        let a = try #require(screen.sendFrame())
        clock.advance(by: 0.25)
        let b = try #require(screen.sendFrame(changed: PixelRect(x: 10, y: 10, width: 20, height: 20)))
        #expect((a.seq, b.seq) == (1, 2))
        #expect(a.capturedAt == 5 && b.capturedAt == 5.25)
        #expect(a.jpeg != b.jpeg)
        #expect(b.jpeg == FakeScreen.placeholderBytes(seq: 2))
        #expect(a.changed == nil && b.changed == PixelRect(x: 10, y: 10, width: 20, height: 20))
        #expect(b.width == 1280 && b.height == 720)
        // The mapping is 1:1 onto a display of the same size (pixel centres).
        let p = b.mapping.toGlobal(640, 360)
        #expect(p.x == 640.5 && p.y == 360.5)
        #expect(b.mapping.toShot(640.5, 360.5).map { [$0.x, $0.y] } == [640, 360])
        #expect(screen.startedScopes == [.app(bundleID: "ai.example.fixture")])
    }

    @Test func holdsResumesAndFailuresArriveInOrder() async throws {
        struct Boom: Error {}
        let screen = FakeScreen()
        try await screen.start(.display(id: 1))
        screen.sendFrame()
        screen.hold(.excludedAppVisible)
        screen.resume()
        screen.fail(Boom())
        screen.finish()
        var kinds: [String] = []
        for await event in screen.events {
            switch event {
            case .frame: kinds.append("frame")
            case .held(let r): kinds.append("held \(r.rawValue)")
            case .resumed: kinds.append("resumed")
            case .failed(let e): kinds.append(e is Boom ? "failed" : "failed other")
            }
        }
        #expect(kinds == ["frame", "held excluded_app_visible", "resumed", "failed"])
    }

    @Test func aStartCanBeMadeToFail() async throws {
        let screen = FakeScreen()
        screen.failNextStart(.permissionMissing)
        await #expect(throws: FakeScreen.StartError(.permissionMissing)) {
            try await screen.start(.display(id: nil))
        }
        #expect(!screen.isRunning)
        screen.failNextStart(nil)
        try await screen.start(.display(id: nil))
        #expect(screen.isRunning)
    }
}
