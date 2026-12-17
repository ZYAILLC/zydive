import Foundation
import TestSupport
import Testing

@testable import AppCore

@Suite struct RecordingInputTests {
    let target = TargetProcess(pid: 777, startedAt: Date(timeIntervalSince1970: 1_800_000_000), bundleID: "ai.example.fixture")

    func line(_ text: String = "click 10 20", index: Int = 0) -> ParsedLine {
        ParsedLine(command: .click(x: 10, y: 20, button: .left, count: 1), canonical: text, asWritten: text, index: index)
    }

    func permit(_ l: ParsedLine, mode: RunMode = .background) throws -> ExecutionPermit {
        try #require(ExecutionPermit(line: l, target: target, mode: mode, origin: .user))
    }

    @Test func performsALineWithItsOwnPermitAndRecordsIt() async throws {
        let clock = TestClock(start: 3)
        let input = RecordingInput(clock: clock)
        let l = line()
        let frame = FakeScreen.frame(seq: 9)
        let p = try permit(l)
        let result = await input.perform(
            l, permit: p, target: target, frame: frame, table: nil, mode: .background, axOnly: true)
        #expect(result.ok && result.via == .events && result.postedAt == 3)
        #expect(p.isUsed)
        let call = try #require(input.calls.first)
        #expect(call.performed && call.permitError == nil)
        #expect(call.frameSeq == 9 && call.axOnly && call.at == 3)
        #expect(input.performedLines == ["click 10 20"])
    }

    @Test func aReusedPermitIsRejectedAndNothingIsPerformed() async throws {
        let input = RecordingInput()
        let l = line()
        let p = try permit(l)
        _ = await input.perform(l, permit: p, target: target, frame: nil, table: nil, mode: .background, axOnly: false)
        let again = await input.perform(
            l, permit: p, target: target, frame: nil, table: nil, mode: .background, axOnly: false)
        #expect(!again.ok && again.code == .permitRejected)
        #expect(input.performed.count == 1)
        #expect(input.rejected.map(\.permitError) == [.alreadyUsed])
    }

    @Test func aPermitForAnotherLineTargetOrModeIsRejected() async throws {
        let input = RecordingInput()
        let issued = line("click 10 20")
        let other = line("click 10 20")  // same text, different line
        var r = await input.perform(
            other, permit: try permit(issued), target: target, frame: nil, table: nil, mode: .background,
            axOnly: false)
        #expect(r.code == .permitRejected)

        let elsewhere = TargetProcess(pid: 778, startedAt: target.startedAt, bundleID: target.bundleID)
        r = await input.perform(
            issued, permit: try permit(issued), target: elsewhere, frame: nil, table: nil, mode: .background,
            axOnly: false)
        #expect(r.code == .permitRejected)

        r = await input.perform(
            issued, permit: try permit(issued), target: target, frame: nil, table: nil, mode: .guide, axOnly: false)
        #expect(r.code == .modeForbidsInput)

        #expect(input.performed.isEmpty)
        #expect(input.rejected.map(\.permitError) == [.wrongLine, .wrongTarget, .modeForbidsInput])
    }

    @Test func queuedResultsComeFirstThenTheResponder() async throws {
        let input = RecordingInput { line, mode in
            ActionResult(ok: false, code: .notFound, detail: "\(line.index) \(mode.rawValue)", via: .accessibility)
        }
        input.enqueue(.failure(.staleTarget))
        let a = line(index: 0)
        let b = line(index: 1)
        let first = await input.perform(
            a, permit: try permit(a), target: target, frame: nil, table: nil, mode: .background, axOnly: false)
        let second = await input.perform(
            b, permit: try permit(b, mode: .takeover), target: target, frame: nil, table: nil, mode: .takeover,
            axOnly: false)
        #expect(first.code == .staleTarget)
        #expect(second.code == .notFound && second.detail == "1 takeover")
    }

    @Test func stoppingDuringASlowActionEndsItAsCancelled() async throws {
        let clock = TestClock()
        let input = RecordingInput(clock: clock, duration: 0.5)
        let l = line()
        let p = try permit(l, mode: .takeover)
        let running = Task {
            await input.perform(l, permit: p, target: target, frame: nil, table: nil, mode: .takeover, axOnly: false)
        }
        #expect(await clock.waitForSleepers(1))
        #expect(input.inFlightCount == 1)
        running.cancel()
        let result = await running.value
        #expect(result.code == .cancelled)
        #expect(input.performed.isEmpty)
        #expect(input.calls.count == 1)
        #expect(input.inFlightCount == 0)
    }

    @Test func aSlowActionFinishesWhenTheClockGetsThere() async throws {
        let clock = TestClock()
        let input = RecordingInput(clock: clock, duration: 0.5)
        let l = line()
        let p = try permit(l, mode: .takeover)
        let running = Task {
            await input.perform(l, permit: p, target: target, frame: nil, table: nil, mode: .takeover, axOnly: false)
        }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 0.5)
        let result = await running.value
        #expect(result.ok && result.via == .takeover && result.postedAt == 0.5)
        #expect(await input.waitForCalls(1))
    }

    @Test func releaseAllIsCounted() async {
        let input = RecordingInput()
        await input.releaseAll()
        await input.releaseAll()
        #expect(input.releaseAllCount == 2)
    }
}

@Suite struct TestClockTests {
    @Test func steppedAdvanceWakesARepeatingSleeperEveryStep() async throws {
        let clock = TestClock()
        let ticks = Task {
            var n = 0
            while n < 5 {
                try await clock.sleep(seconds: 0.1)
                n += 1
            }
            return clock.now()
        }
        #expect(await clock.waitForSleepers(1))
        await clock.advance(by: 0.5, step: 0.1)
        let finishedAt = try await ticks.value
        #expect(abs(finishedAt - 0.5) < 1e-9)
    }
}
