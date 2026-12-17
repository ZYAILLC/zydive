import AppCore
import Foundation
import Testing

@testable import MacBridge

/// Which app a frame names: the task loop acts on it, so with one app shared
/// it must be that app even while the user has another app in front.
@Suite struct FrameAppTests {
    let shared = TargetProcess(pid: 501, startedAt: Date(timeIntervalSince1970: 1_800_000_000), bundleID: "com.example.notes")
    let userApp = AppRef(name: "Browser", bundleID: "com.example.browser", pid: 77)

    @Test func sharingOneAppNamesThatAppWhileAnotherIsInFront() {
        let app = LiveCaptureBackend.reportedApp(shared: shared, front: userApp) { $0 == 501 ? "Notes" : nil }
        #expect(app == AppRef(name: "Notes", bundleID: "com.example.notes", pid: 501))
    }

    @Test func sharingOneAppKeepsTheSystemsNameWhenItIsInFront() {
        let front = AppRef(name: "Notes (front)", bundleID: "com.example.notes", pid: 501)
        let app = LiveCaptureBackend.reportedApp(shared: shared, front: front) { _ in "other" }
        #expect(app == front)
    }

    @Test func sharingOneAppWithNoFrontAppStillNamesIt() {
        let app = LiveCaptureBackend.reportedApp(shared: shared, front: nil) { _ in nil }
        #expect(app?.pid == 501 && app?.bundleID == "com.example.notes")
    }

    @Test func sharingTheWholeScreenNamesTheAppInFront() {
        #expect(LiveCaptureBackend.reportedApp(shared: nil, front: userApp) { _ in "Notes" } == userApp)
        #expect(LiveCaptureBackend.reportedApp(shared: nil, front: nil) { _ in "Notes" } == nil)
    }
}
