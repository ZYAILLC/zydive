import Foundation
import TestSupport
import Testing

@testable import AppCore

/// Collects what a planner stream delivered until it ended.
private struct Drained {
    var pieces: [String] = []
    var usage: [TokenUsage] = []
    var finished = false
    var error: (any Error)?

    var text: String { pieces.joined() }
}

private func drain(_ stream: AsyncThrowingStream<PlanEvent, any Error>) async -> Drained {
    var out = Drained()
    do {
        for try await event in stream {
            switch event {
            case .text(let t): out.pieces.append(t)
            case .usage(let u): out.usage.append(u)
            case .finished: out.finished = true
            }
        }
    } catch {
        out.error = error
    }
    return out
}

private let request = PlanRequest(
    instructions: "act", context: "", frame: nil, table: nil, userLanguage: "en")

@Suite struct FakePlannerTests {
    @Test func chunksArriveInOrderAndRebuildTheReply() async {
        let reply = "click 10 20\ntype \"张伟\"\ndone \"ok\"\n"
        let planner = FakePlanner([.text(reply, chunkSize: 3)])
        let got = await drain(planner.stream(request))
        #expect(got.text == reply)
        #expect(got.pieces.count == Int((Double(reply.count) / 3).rounded(.up)))
        #expect(got.pieces.allSatisfy { $0.count <= 3 })
        #expect(got.finished)
        #expect(planner.counts.finished == 1)
    }

    @Test func cutsLandExactlyWhereAsked() async {
        let planner = FakePlanner([.text("click 10 20\n", cutAt: [3, 3, 0, 99, 7])])
        let got = await drain(planner.stream(request))
        #expect(got.pieces == ["cli", "ck 1", "0 20\n"])
    }

    @Test func everyCutCoversEveryPositionOnce() {
        let text = "say \"好\"\n"
        let replies = FakeReply.everyCut(of: text)
        #expect(replies.count == text.count - 1)
        for (i, reply) in replies.enumerated() {
            let pieces = reply.steps.compactMap { step -> String? in
                if case .text(let t) = step { t } else { nil }
            }
            #expect(pieces.count == 2)
            #expect(pieces[0].count == i + 1)
            #expect(pieces.joined() == text)
        }
    }

    @Test func aStreamCutAnywhereStillYieldsEachLineOnceThroughTheGuard() async {
        // The guard and the planner together: whatever the cut, the lines
        // the parser sees are the reply's lines, each once.
        let text = "click 10 20\npress cmd+s\n"
        for reply in FakeReply.everyCut(of: text) {
            let got = await drain(FakePlanner([reply]).stream(request))
            var guardian = StreamGuard()
            var offset = 0
            var passed = ""
            for piece in got.pieces {
                passed += guardian.feed(StreamDelta(piece, offset: offset))
                offset += piece.unicodeScalars.count
            }
            #expect(passed.split(separator: "\n") == ["click 10 20", "press cmd+s"])
        }
    }

    @Test func delaysWaitForTheClock() async throws {
        let clock = TestClock()
        let planner = FakePlanner([FakeReply([.text("a"), .delay(2), .text("b")])], clock: clock)
        let collected = Task { await drain(planner.stream(request)) }
        #expect(await clock.waitForSleepers(1))
        #expect(planner.sentText == [["a"]])
        clock.advance(by: 1.9)
        await Task.yield()
        #expect(planner.sentText == [["a"]])
        clock.advance(by: 0.1)
        let got = await collected.value
        #expect(got.pieces == ["a", "b"])
        #expect(clock.now() == 2)
    }

    @Test func aDisconnectEndsTheStreamWithAnErrorAfterThePartSent() async {
        let text = "click 10 20\npress return\n"
        let planner = FakePlanner([.disconnect(after: 15, of: text, chunkSize: 4)])
        let got = await drain(planner.stream(request))
        #expect(got.text == String(text.prefix(15)))
        #expect(!got.finished)
        #expect(got.error as? FakePlannerError == .disconnected)
        #expect(planner.counts.failed == 1)
        #expect(planner.counts.finished == 0)
    }

    @Test func aReconnectGetsTheNextReplyAndEveryRequestIsRecorded() async {
        let planner = FakePlanner([
            .disconnect(after: 6, of: "click 10 20\n"),
            .lines("click 10 20"),
        ])
        let first = await drain(planner.stream(request))
        let second = await drain(
            planner.stream(PlanRequest(instructions: "act", context: "retry", frame: nil, table: nil, userLanguage: "zh-Hans")))
        #expect(first.error != nil)
        #expect(second.text == "click 10 20\n")
        #expect(planner.requests.map(\.context) == ["", "retry"])
        #expect(planner.requests.last?.userLanguage == "zh-Hans")
        #expect(planner.remainingReplies == 0)
    }

    @Test func runningOutOfRepliesIsAnError() async {
        let planner = FakePlanner([])
        let got = await drain(planner.stream(request))
        #expect(got.error as? FakePlannerError == .noReplyLeft)
    }

    @Test func aStalledStreamEndsWhenTheConsumerIsCancelled() async throws {
        let clock = TestClock()
        let planner = FakePlanner([FakeReply([.text("click"), .stall])], clock: clock)
        let consumer = Task { await drain(planner.stream(request)) }
        #expect(await clock.waitForSleepers(1))
        consumer.cancel()
        let got = await consumer.value
        #expect(got.pieces == ["click"])
        #expect(!got.finished)
        #expect(await realTimeUntil { planner.counts.cancelled == 1 })
        // The producer stopped too: nothing is left sleeping on the clock.
        for _ in 0..<1000 where clock.sleeperCount > 0 { await Task.yield() }
        #expect(clock.sleeperCount == 0)
    }

    @Test func usageAndAMissingEndMarkerAreReproduced() async {
        let planner = FakePlanner([
            FakeReply([.text("done \"ok\"\n"), .usage(TokenUsage(input: 10, output: 3))], sendsFinished: false)
        ])
        let got = await drain(planner.stream(request))
        #expect(got.usage == [TokenUsage(input: 10, output: 3)])
        #expect(!got.finished)
        #expect(got.error == nil)
    }

    @Test func enqueuedRepliesServeLaterRequests() async {
        let planner = FakePlanner([.lines("wait 100")])
        planner.enqueue(.lines("done \"x\""))
        _ = await drain(planner.stream(request))
        let second = await drain(planner.stream(request))
        #expect(second.text == "done \"x\"\n")
        #expect(planner.counts.started == 2)
    }
}
