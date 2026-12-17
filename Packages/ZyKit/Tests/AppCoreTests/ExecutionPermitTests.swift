import Foundation
import Testing

@testable import AppCore

@Suite struct ExecutionPermitTests {
    let target = TargetProcess(pid: 4242, startedAt: Date(timeIntervalSince1970: 1_800_000_000), bundleID: "com.example.notes")

    func line(_ text: String = "say \"hi\"", index: Int = 0) -> ParsedLine {
        ParsedLine(command: .say("hi"), canonical: text, asWritten: text, index: index)
    }

    @Test func cannotBeIssuedForModesThatNeverAct() {
        let l = line()
        #expect(ExecutionPermit(line: l, target: target, mode: .guide, origin: .user) == nil)
        #expect(ExecutionPermit(line: l, target: target, mode: .dryRun, origin: .user) == nil)
        #expect(ExecutionPermit(line: l, target: target, mode: .background, origin: .user) != nil)
        #expect(ExecutionPermit(line: l, target: target, mode: .takeover, origin: .user) != nil)
    }

    @Test func redeemsOnceForTheLineItWasIssuedFor() throws {
        let l = line()
        let permit = try #require(ExecutionPermit(line: l, target: target, mode: .background, origin: .user))
        #expect(!permit.isUsed)
        try permit.redeem(for: l, target: target, mode: .background)
        #expect(permit.isUsed)
        #expect(throws: PermitError.alreadyUsed) {
            try permit.redeem(for: l, target: target, mode: .background)
        }
    }

    @Test func rejectsAnotherLineWithIdenticalText() throws {
        let issued = line("click 10 20")
        let twin = line("click 10 20")  // same text, different parse
        let permit = try #require(ExecutionPermit(line: issued, target: target, mode: .background, origin: .user))
        #expect(throws: PermitError.wrongLine) {
            try permit.redeem(for: twin, target: target, mode: .background)
        }
    }

    @Test func rejectsALineWhoseTextWasChanged() throws {
        let issued = line("type \"hello\"")
        let altered = ParsedLine(
            id: issued.id, command: issued.command, canonical: "type \"hello\\n\"", asWritten: issued.asWritten,
            index: issued.index)
        let permit = try #require(ExecutionPermit(line: issued, target: target, mode: .background, origin: .user))
        #expect(throws: PermitError.wrongLine) {
            try permit.redeem(for: altered, target: target, mode: .background)
        }
    }

    @Test func aFailedRedeemUsesThePermitUp() throws {
        let issued = line()
        let permit = try #require(ExecutionPermit(line: issued, target: target, mode: .background, origin: .user))
        #expect(throws: PermitError.wrongLine) {
            try permit.redeem(for: line(), target: target, mode: .background)
        }
        #expect(throws: PermitError.alreadyUsed) {
            try permit.redeem(for: issued, target: target, mode: .background)
        }
    }

    @Test func rejectsAReusedPidOfAnotherProcess() throws {
        let l = line()
        let permit = try #require(ExecutionPermit(line: l, target: target, mode: .background, origin: .user))
        let samePidLater = TargetProcess(
            pid: target.pid, startedAt: target.startedAt.addingTimeInterval(5), bundleID: target.bundleID)
        #expect(throws: PermitError.wrongTarget) {
            try permit.redeem(for: l, target: samePidLater, mode: .background)
        }
    }

    @Test func rejectsADifferentModeAndModesThatNeverAct() throws {
        let l = line()
        let toTakeover = try #require(ExecutionPermit(line: l, target: target, mode: .background, origin: .user))
        #expect(throws: PermitError.wrongMode) {
            try toTakeover.redeem(for: l, target: target, mode: .takeover)
        }
        let toGuide = try #require(ExecutionPermit(line: l, target: target, mode: .background, origin: .agy))
        #expect(throws: PermitError.modeForbidsInput) {
            try toGuide.redeem(for: l, target: target, mode: .guide)
        }
        #expect(PermitError.modeForbidsInput.failureCode == .modeForbidsInput)
        #expect(PermitError.alreadyUsed.failureCode == .permitRejected)
    }

    @Test func onlyOneOfManyConcurrentRedeemsSucceeds() async throws {
        let l = line()
        let permit = try #require(ExecutionPermit(line: l, target: target, mode: .takeover, origin: .user))
        let target = self.target
        let successes = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<200 {
                group.addTask {
                    do {
                        try permit.redeem(for: l, target: target, mode: .takeover)
                        return true
                    } catch {
                        return false
                    }
                }
            }
            var count = 0
            for await ok in group where ok { count += 1 }
            return count
        }
        #expect(successes == 1)
    }

    /// An input backend that follows the contract: it redeems before acting.
    actor CountingBackend: InputBackend {
        private(set) var sent = 0

        func perform(
            _ line: ParsedLine, permit: ExecutionPermit, target: TargetProcess, frame: Frame?, table: ElementTable?,
            mode: RunMode, axOnly: Bool
        ) async -> ActionResult {
            do {
                try permit.redeem(for: line, target: target, mode: mode)
            } catch {
                return .failure(error.failureCode)
            }
            sent += 1
            return ActionResult(ok: true, via: .events)
        }

        func releaseAll() async {}
        nonisolated func stop() {}
        nonisolated func resetStop() {}
    }

    @Test func aBackendCannotBeDrivenTwiceWithOnePermit() async throws {
        let backend = CountingBackend()
        let l = line()
        let permit = try #require(ExecutionPermit(line: l, target: target, mode: .background, origin: .user))
        let first = await backend.perform(
            l, permit: permit, target: target, frame: nil, table: nil, mode: .background, axOnly: false)
        let replay = await backend.perform(
            l, permit: permit, target: target, frame: nil, table: nil, mode: .background, axOnly: false)
        #expect(first.ok)
        #expect(!replay.ok)
        #expect(replay.code == .permitRejected)
        #expect(await backend.sent == 1)
    }
}
