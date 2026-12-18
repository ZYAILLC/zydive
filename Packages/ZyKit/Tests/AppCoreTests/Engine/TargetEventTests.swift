import Foundation
import TestSupport
import Testing

@testable import AppCore

/// The engine tells which process the task acts on, every round, so the
/// takeover watch follows the task's real target rather than the app the
/// user happens to have in front.
@Suite struct TargetEventTests {
    static let notes = AppRef(name: "Notes", bundleID: "com.apple.Notes", pid: 321)
    static let mail = AppRef(name: "Mail", bundleID: "com.apple.mail", pid: 654)

    static func targets(_ log: EventLog) -> [pid_t?] {
        log.all.compactMap { if case .target(let t) = $0.event { t?.pid } else { nil } }
    }

    @Test func eachRoundReportsTheTargetOfItsFrameBeforeActing() async throws {
        let h = try await Harness([.lines("scroll 640 400 0 3"), .lines("done \"read\"")], judge: EngineJudge())
        // The user keeps another app in front; the task's frame shows Notes.
        h.probe.set { $0.front = Self.mail }
        await h.show(front: Self.notes)
        await h.start("read the note")
        #expect(await h.drive { h.recording.performed.count == 1 })
        await h.show(changed: Harness.small, front: Self.notes)
        _ = await h.finish()
        let targets = Self.targets(h.log)
        #expect(targets.count >= 2, "one per round")
        #expect(targets.allSatisfy { $0 == Self.notes.pid })
        // Reported before the round's first action.
        let firstTarget = h.log.all.firstIndex { if case .target = $0.event { true } else { false } }
        let firstStep = h.log.all.firstIndex { if case .step = $0.event { true } else { false } }
        #expect(firstTarget != nil && firstStep != nil && firstTarget! < firstStep!)
    }

    @Test func aNewTargetIsReportedWhenTheTaskMovesToAnotherApp() async throws {
        let h = try await Harness([.lines("scroll 640 400 0 3"), .lines("done \"moved\"")], judge: EngineJudge())
        await h.show(front: Self.notes)
        await h.start("copy it to mail")
        #expect(await h.drive { h.recording.performed.count == 1 })
        await h.show(changed: Harness.small, front: Self.mail)
        _ = await h.finish()
        let targets = Self.targets(h.log)
        #expect(targets.first == Self.notes.pid)
        #expect(targets.last == Self.mail.pid)
    }
}
