import AppCore
import Foundation
import LegacyCapture
import MacBridge
import TestSupport
import Testing

@Suite struct ProcessLookupTests {
    @Test func identifiesTheCurrentProcess() throws {
        let me = try #require(ProcessLookup.target(pid: getpid()))
        #expect(me.pid == getpid())
        #expect(me.startedAt <= Date())
        #expect(ProcessLookup.isAlive(me))
    }

    @Test func aProcessStartedLaterHasALaterStartTime() throws {
        let before = Date().addingTimeInterval(-1)
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["5"]
        try child.run()
        defer { child.terminate() }
        let target = try #require(ProcessLookup.target(pid: child.processIdentifier))
        #expect(target.startedAt >= before)
        #expect(target.bundleID == nil)  // not an app
        #expect(ProcessLookup.isAlive(target))
    }

    @Test func aFinishedProcessIsNoLongerAlive() throws {
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        let target = try #require(ProcessLookup.target(pid: child.processIdentifier))
        child.terminate()
        child.waitUntilExit()
        #expect(!ProcessLookup.isAlive(target))
    }

    @Test func invalidPidsAreRejected() {
        #expect(ProcessLookup.target(pid: 0) == nil)
        #expect(ProcessLookup.target(pid: -1) == nil)
    }

    @Test func aRecycledPidWithAnotherStartTimeIsNotTheSameProcess() throws {
        let me = try #require(ProcessLookup.target(pid: getpid()))
        let impostor = TargetProcess(pid: me.pid, startedAt: me.startedAt.addingTimeInterval(-60), bundleID: me.bundleID)
        #expect(!ProcessLookup.isAlive(impostor))
    }
}

@Suite struct DisplaysTests {
    /// The active display list is empty while the display sleeps (and on a
    /// Mac without one): nothing to check then, reported as skipped.
    static func ready(_ test: String) -> Bool {
        guard Displays.all().isEmpty else { return true }
        printSkipped("DisplaysTests.\(test)", reason: "no active display (asleep, or none attached)")
        return false
    }

    @Test(.enabled(if: ready("mainDisplayComesFirstAtTheGlobalOrigin")))
    func mainDisplayComesFirstAtTheGlobalOrigin() throws {
        let all = Displays.all()
        let first = try #require(all.first)
        #expect(first.x == 0 && first.y == 0)
        #expect(first.widthPt > 0 && first.heightPt > 0)
        #expect(first.scale >= 1)
    }

    @Test(.enabled(if: ready("frameMappingKeepsTheLongEdgeCapAndLandsOnTheDisplay")))
    func frameMappingKeepsTheLongEdgeCapAndLandsOnTheDisplay() throws {
        let display = try #require(Displays.all().first)
        let mapping = Displays.mapping(for: display)
        #expect(max(mapping.shotW, mapping.shotH) <= 1280)
        let center = mapping.toGlobal(Double(mapping.shotW / 2), Double(mapping.shotH / 2))
        #expect(display.contains(center.x, center.y))
        let back = try #require(mapping.toShot(center.x, center.y))
        #expect(abs(back.x - mapping.shotW / 2) <= 1 && abs(back.y - mapping.shotH / 2) <= 1)
    }
}
