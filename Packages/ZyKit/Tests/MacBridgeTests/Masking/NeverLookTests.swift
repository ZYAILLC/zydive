import AppCore
import AppKit
import CoreGraphics
import Foundation
@testable import LegacyCapture
@testable import MacBridge
import Synchronization
import Testing

@Suite struct NeverLookTests {
    static let vault = "com.example.vault"

    final class Apps: @unchecked Sendable {
        let running = Mutex<[NeverLookGuard.RunningApp]>([])
        let lookups = Mutex(0)
    }

    func guardian(_ apps: Apps, list: Set<String> = [vault], center: NotificationCenter = NotificationCenter()) -> NeverLookGuard {
        NeverLookGuard(list: NeverLookList(bundleIDs: list), registry: ExcludedProcesses(),
                       running: { apps.running.withLock { $0 } },
                       lookup: { pid in
                           apps.lookups.withLock { $0 += 1 }
                           return apps.running.withLock { $0 }.first { $0.pid == pid }?.bundleID
                       },
                       notifications: center)
    }

    /// Posts what NSWorkspace posts when an app launches or quits.
    func post(_ center: NotificationCenter, launched: Bool, app: NSRunningApplication) {
        let name = launched ? NSWorkspace.didLaunchApplicationNotification : NSWorkspace.didTerminateApplicationNotification
        center.post(name: name, object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: app])
    }

    /// The default list holds the common password managers, but only the
    /// installed ones are shown and used.
    @Test func theDefaultsAreThePasswordManagersThatAreInstalled() {
        let ids = NeverLookList.defaultBundleIDs
        for id in ["com.1password.1password", "com.bitwarden.desktop", "com.dashlane.Dashlane", "org.keepassxc.keepassxc",
                   "com.apple.Passwords", "com.apple.keychainaccess"] {
            #expect(ids.contains(id))
        }
        let installed: Set<String> = ["com.bitwarden.desktop", "com.apple.Passwords", "com.example.other"]
        #expect(NeverLookList.defaults(installed: installed.contains).bundleIDs == ["com.bitwarden.desktop", "com.apple.Passwords"])
        #expect(NeverLookList.defaults(installed: { _ in false }).bundleIDs.isEmpty)
    }

    @Test func aMissingBundleIDIsNeverOnTheList() {
        let list = NeverLookList(bundleIDs: [Self.vault, ""])
        #expect(!list.contains(nil) && !list.contains(""))
        #expect(list.contains(Self.vault) && !list.contains("com.example.notes"))
    }

    /// Starting fills the registry with the listed apps that already run.
    @Test func startingRegistersTheListedAppsAlreadyRunning() {
        let apps = Apps()
        apps.running.withLock { $0 = [.init(pid: 10, bundleID: "com.example.notes"), .init(pid: 80, bundleID: Self.vault)] }
        let g = guardian(apps)
        g.start()
        defer { g.stop() }
        #expect(g.registry.current == [80])
    }

    /// An app on the list that launches after the task started is in the
    /// registry at once (the capture then holds frames until its filter
    /// leaves it out); quitting removes it; other apps are ignored.
    @Test func launchesAndQuitsAreFollowed() throws {
        let center = NotificationCenter()
        let apps = Apps()
        // The Dock stands in for the launched app (only its pid and bundle id are read).
        let me = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first)
        let g = guardian(apps, list: ["com.apple.dock"], center: center)
        let changes = Mutex(0)
        let token = NotificationCenter.default.addObserver(forName: ExcludedProcesses.changed, object: g.registry, queue: nil) { _ in
            changes.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        g.start()
        #expect(g.registry.current.isEmpty)
        post(center, launched: true, app: me)
        #expect(g.registry.current == [me.processIdentifier])
        #expect(changes.withLock { $0 } == 1)
        post(center, launched: false, app: me)
        #expect(g.registry.current.isEmpty)
        #expect(changes.withLock { $0 } == 2)
        // Stopped: launches are no longer followed.
        g.stop()
        post(center, launched: true, app: me)
        #expect(g.registry.current.isEmpty)
    }

    @Test func anAppNotOnTheListIsIgnoredWhenItLaunches() {
        let apps = Apps()
        let g = guardian(apps)
        g.handle(.init(pid: 10, bundleID: "com.example.notes"), launched: true)
        g.handle(.init(pid: 11, bundleID: nil), launched: true)
        #expect(g.registry.current.isEmpty)
        g.handle(.init(pid: 80, bundleID: Self.vault), launched: true)
        #expect(g.registry.current == [80])
    }

    /// Changing the list in the settings recomputes the registry.
    @Test func changingTheListRecomputesTheRegistry() {
        let apps = Apps()
        apps.running.withLock { $0 = [.init(pid: 10, bundleID: "com.example.notes"), .init(pid: 80, bundleID: Self.vault)] }
        let g = guardian(apps)
        g.refresh()
        #expect(g.registry.current == [80])
        g.setList(NeverLookList(bundleIDs: ["com.example.notes"]))
        #expect(g.registry.current == [10])
        #expect(g.isNeverLook(pid: 10) && !g.isNeverLook(pid: 80))
    }

    /// Element reading and commands are refused for these apps: by process
    /// (even when its bundle id cannot be read) and by bundle id.
    @Test func neverLookAppsAreRefused() {
        let apps = Apps()
        apps.running.withLock { $0 = [.init(pid: 80, bundleID: Self.vault), .init(pid: 10, bundleID: "com.example.notes")] }
        let g = guardian(apps)
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(g.isNeverLook(pid: 80) && !g.isNeverLook(pid: 10))
        #expect(g.refuses(TargetProcess(pid: 80, startedAt: started, bundleID: Self.vault)))
        #expect(g.refuses(TargetProcess(pid: 999, startedAt: started, bundleID: Self.vault)))
        #expect(!g.refuses(TargetProcess(pid: 10, startedAt: started, bundleID: "com.example.notes")))
        g.registry.insert(77)
        #expect(g.isNeverLook(pid: 77), "known to the registry: refused even without a bundle id")
        #expect(g.refuses(bundleID: Self.vault) && !g.refuses(bundleID: "com.example.notes"))
    }

    /// A process's bundle id is looked up once, and again after a launch or
    /// quit under that pid (a reused pid).
    @Test func bundleIDsAreLookedUpOncePerProcess() {
        let apps = Apps()
        apps.running.withLock { $0 = [.init(pid: 10, bundleID: "com.example.notes")] }
        let g = guardian(apps)
        for _ in 0..<5 { #expect(!g.isNeverLook(pid: 10)) }
        #expect(apps.lookups.withLock { $0 } == 1)
        // The process quits and a listed app gets its pid (its launch was not seen).
        g.handle(.init(pid: 10, bundleID: "com.example.notes"), launched: false)
        apps.running.withLock { $0 = [.init(pid: 10, bundleID: Self.vault)] }
        #expect(g.isNeverLook(pid: 10))
        #expect(apps.lookups.withLock { $0 } == 2)
    }
}

@Suite struct VisibleWindowsTests {
    @Test func subtractingACoverLeavesTheRest() throws {
        let r = CGRect(x: 0, y: 0, width: 100, height: 100)
        let parts = try #require(VisibleWindows.subtract([CGRect(x: 50, y: 50, width: 100, height: 100)], from: r))
        #expect(VisibleWindows.area(parts) == 7500)
        #expect(parts.allSatisfy { !$0.intersects(CGRect(x: 50, y: 50, width: 50, height: 50)) })
        #expect(VisibleWindows.subtract([r], from: r) == [])
        #expect(VisibleWindows.subtract([CGRect(x: 200, y: 0, width: 10, height: 10)], from: r) == [r])
    }

    /// Too many pieces: the whole window counts as visible (more black, never less).
    @Test func aTooFragmentedRegionIsTheWholeWindow() {
        let w = WindowInfo(id: 2, ownerPID: 20, bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        var stack: [WindowInfo] = []
        for i in 0..<40 {
            stack.append(WindowInfo(id: CGWindowID(100 + i), ownerPID: 10, bounds: CGRect(x: 10 + i * 24, y: 10 + i * 24, width: 8, height: 8)))
        }
        stack.append(w)
        let parts = VisibleWindows.parts(stack) { _ in true }
        #expect(parts.last == [w.bounds])
    }

    /// Only opaque windows the frame shows hide what is behind them.
    @Test func onlyOpaqueWindowsTheFrameShowsCover() {
        let back = WindowInfo(id: 1, ownerPID: 20, bounds: CGRect(x: 0, y: 0, width: 100, height: 100))
        let half = CGRect(x: 0, y: 0, width: 50, height: 100)
        let translucent = WindowInfo(id: 2, ownerPID: 10, alpha: 0.5, bounds: half)
        let ours = WindowInfo(id: 3, ownerPID: 1, bounds: half)
        let normal = WindowInfo(id: 4, ownerPID: 10, bounds: half)
        let shownInFrame: (WindowInfo) -> Bool = { $0.ownerPID != 1 }
        #expect(VisibleWindows.area(VisibleWindows.parts([translucent, back], shownInFrame: shownInFrame)[1]) == 10000)
        #expect(VisibleWindows.area(VisibleWindows.parts([ours, back], shownInFrame: shownInFrame)[1]) == 10000)
        #expect(VisibleWindows.area(VisibleWindows.parts([normal, back], shownInFrame: shownInFrame)[1]) == 5000)
        let invisible = WindowInfo(id: 5, ownerPID: 10, alpha: 0, bounds: half)
        #expect(VisibleWindows.parts([invisible], shownInFrame: shownInFrame)[0].isEmpty)
    }
}
