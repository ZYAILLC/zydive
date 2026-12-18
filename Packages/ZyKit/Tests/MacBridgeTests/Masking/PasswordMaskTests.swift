import AppCore
import CoreGraphics
import Foundation
@testable import LegacyCapture
@testable import MacBridge
import Synchronization
import Testing

/// A pretend Mac for `PasswordMask`: a window list, process start times,
/// password fields per process, a clock, and background scans that run only
/// when the test says so.
final class FakeMaskMac: @unchecked Sendable {
    struct State {
        var windows: [WindowInfo] = []
        var started: [pid_t: Date] = [:]
        var fields: [pid_t: [CGRect]] = [:]
        var capped: Set<pid_t> = []
        var scanned: [pid_t] = []
        var queued: [@Sendable () -> Void] = []
        var now = 0.0
    }

    let state = Mutex(State())
    static let own: pid_t = 1

    func update(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }

    var environment: PasswordMask.Environment {
        PasswordMask.Environment(
            ownPID: Self.own,
            windows: { self.state.withLock { $0.windows } },
            started: { pid in self.state.withLock { $0.started[pid] } },
            scan: { pid in
                self.state.withLock { s in
                    s.scanned.append(pid)
                    return SecureFieldMask.Scan(rects: s.fields[pid] ?? [], capped: s.capped.contains(pid))
                }
            },
            now: { self.state.withLock { $0.now } },
            background: { job in self.state.withLock { $0.queued.append(job) } },
            isSystemWindow: { $0.ownerName == "Dock" })
    }

    /// Adds a running process with these windows (front to back after the existing ones).
    func run(_ pid: pid_t, _ windows: [CGRect], layer: Int = 0, owner: String? = nil, fields: [CGRect] = []) {
        update { s in
            s.started[pid] = s.started[pid] ?? Date(timeIntervalSince1970: 1_800_000_000 + Double(pid))
            s.windows += windows.map { WindowInfo(id: CGWindowID(s.windows.count + 1), ownerPID: pid, ownerName: owner, layer: layer, bounds: $0) }
            s.fields[pid] = fields
        }
    }

    /// Runs the queued background scans, including any they queue, one at a time.
    @discardableResult
    func runScans(max: Int = 20) -> Int {
        var ran = 0
        while ran < max, let job = state.withLock({ s -> (@Sendable () -> Void)? in s.queued.isEmpty ? nil : s.queued.removeFirst() }) {
            job()
            ran += 1
        }
        return ran
    }

    var queuedCount: Int { state.withLock { $0.queued.count } }
    var scanned: [pid_t] { state.withLock { $0.scanned } }
    func advance(_ seconds: Double) { update { $0.now += seconds } }

    func target(_ pid: pid_t) -> TargetProcess {
        TargetProcess(pid: pid, startedAt: state.withLock { $0.started[pid]! }, bundleID: "com.example.\(pid)")
    }
}

@Suite struct PasswordMaskTests {
    static let vaultID = "com.example.vault"
    static let notYet = "frame held: the front or target app has not been checked for password fields yet"

    /// The mask on a fake Mac. `vaults`: pids whose bundle id is on the never-look list.
    func mask(_ mac: FakeMaskMac, vaults: Set<pid_t> = [], focus: SecureFieldMask.FocusedField = .none,
              environment: PasswordMask.Environment? = nil,
              log: @escaping @Sendable (String) -> Void = { _ in }) -> (PasswordMask, NeverLookGuard) {
        let guardian = NeverLookGuard(list: NeverLookList(bundleIDs: [Self.vaultID]), registry: ExcludedProcesses(),
                                      running: { [] }, lookup: { vaults.contains($0) ? Self.vaultID : "com.example.\($0)" },
                                      notifications: NotificationCenter())
        let f = SecureFieldMask()
        f.trusted = { true }
        f.now = { mac.state.withLock { $0.now } }
        f.focused = { _ in focus }
        return (PasswordMask(focus: f, neverLook: guardian, environment: environment ?? mac.environment, log: log), guardian)
    }

    func rects(_ v: FrameMaskVerdict) -> [CGRect]? {
        if case .mask(let r) = v { return r }
        return nil
    }

    /// Covers `rect` exactly with the union of `rects`.
    func covers(_ rects: [CGRect], _ rect: CGRect) -> Bool {
        let inside = rects.map { $0.intersection(rect) }.filter { !$0.isNull && !$0.isEmpty }
        return abs(VisibleWindows.area(inside) - VisibleWindows.area([rect])) < 0.5
    }

    // MARK: Front and target apps

    /// The target works in the background behind the front app: both are
    /// scanned before the frame goes on (front first, then the target), and
    /// the target's password field is blacked out on that very frame.
    @Test func theFrontAndTheBackgroundTargetAreScannedBeforeTheFrameGoesOn() {
        let mac = FakeMaskMac()
        let field = CGRect(x: 520, y: 120, width: 160, height: 24)
        mac.run(10, [CGRect(x: 0, y: 0, width: 400, height: 300)])  // front app, in front
        mac.run(20, [CGRect(x: 300, y: 50, width: 500, height: 400)], fields: [field])  // target, behind
        let (m, _) = mask(mac)
        m.setTarget(mac.target(20))

        m.contentChanged()
        #expect(rects(m.verdict(.screen(front: 10))) == [field])
        #expect(mac.scanned == [10, 20], "front first, then the target")
        #expect(mac.queuedCount == 0, "never left to a background scan")
    }

    /// Without a target only the front app is scanned.
    @Test func withoutATargetOnlyTheFrontAppIsScanned() {
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 400, height: 300)])
        let (m, _) = mask(mac)
        #expect(m.verdict(.screen(front: 10)) == .mask([]))
        #expect(mac.scanned == [10])
    }

    /// A front app whose process cannot be told (its start time cannot be
    /// read) cannot be scanned: every frame is held.
    @Test func aFrontAppThatCannotBeScannedHoldsEveryFrame() {
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 400, height: 300)])
        mac.update { $0.started[10] = nil }
        let (m, _) = mask(mac)
        for _ in 0..<3 {
            #expect(m.verdict(.screen(front: 10)) == .hold(.cannotMask, detail: Self.notYet))
        }
        #expect(mac.scanned.isEmpty)
    }

    /// A target whose process is gone (its pid now names another process)
    /// is not waited for and its pid is not scanned as the target.
    @Test func aTargetThatQuitIsNotWaitedFor() {
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 400, height: 300)])
        let (m, _) = mask(mac)
        m.setTarget(TargetProcess(pid: 77, startedAt: Date(timeIntervalSince1970: 5), bundleID: "com.example.gone"))
        _ = m.verdict(.screen(front: 10))
        mac.runScans()
        #expect(m.verdict(.screen(front: 10)) == .mask([]))
        #expect(mac.scanned == [10])
    }

    // MARK: The scan must be current for the picture

    /// The regression behind a web password field that once reached the
    /// model unmasked: the front app was scanned, then its web page showed a
    /// password field. The next picture (the capture reports the change)
    /// gets a new scan first, with no time passing at all, so the field is
    /// black on it. The old scan, a moment old, never speaks for it.
    @Test func aFieldThatAppearsAfterTheLastScanIsBlackOnTheNextPicture() {
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 800, height: 600)])
        let (m, _) = mask(mac)
        m.contentChanged()
        #expect(m.verdict(.screen(front: 10)) == .mask([]))
        let field = CGRect(x: 100, y: 200, width: 180, height: 24)
        mac.update { $0.fields[10] = [field] }  // the page loaded
        m.contentChanged()
        #expect(m.verdict(.screen(front: 10)) == .mask([field]))
        #expect(mac.scanned == [10, 10])
    }

    /// A scan that was under way when the screen changed read the screen
    /// from before the change: it does not count for the new picture. The
    /// page loads while the scan walks it (controlled by the fake scan): the
    /// scan finds nothing, the frame is held, and the next one is scanned
    /// again and black where the field is.
    @Test func aScanThatStartedBeforeTheChangeDoesNotSpeakForIt() {
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 800, height: 600)])
        let field = CGRect(x: 100, y: 200, width: 180, height: 24)
        let box = Mutex<PasswordMask?>(nil)
        let loads = Mutex(true)
        var env = mac.environment
        let scan = env.scan
        env.scan = { pid in
            let found = scan(pid)
            // The page shows its field right after the walk passed it.
            if loads.withLock({ let first = $0; $0 = false; return first }) {
                mac.update { $0.fields[10] = [field] }
                box.withLock { $0 }?.contentChanged()
            }
            return found
        }
        let (m, _) = mask(mac, environment: env)
        box.withLock { $0 = m }
        m.contentChanged()
        guard case .hold(.cannotMask, let detail) = m.verdict(.screen(front: 10)) else {
            Issue.record("a scan overtaken by a change must not clear the frame")
            return
        }
        #expect(detail.contains("since the screen changed"))
        #expect(m.verdict(.screen(front: 10)) == .mask([field]))
    }

    /// The same picture again (a heartbeat: no change reported) uses the
    /// scan made for it while it is under `requiredTTL` old; past that the
    /// front app is scanned again before the frame, and a field it shows by
    /// then is blacked out.
    @Test func anUnchangedPictureReusesTheScanUntilItIsTooOld() {
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 400, height: 300)])
        let (m, _) = mask(mac)
        m.contentChanged()
        #expect(m.verdict(.screen(front: 10)) == .mask([]))
        mac.advance(0.5)
        #expect(m.verdict(.screen(front: 10)) == .mask([]))
        #expect(mac.scanned == [10], "half a second old, nothing changed: no rescan")
        let field = CGRect(x: 10, y: 10, width: 100, height: 20)
        mac.update { $0.fields[10] = [field] }
        mac.advance(0.1)
        #expect(m.verdict(.screen(front: 10)) == .mask([field]))
        #expect(mac.scanned == [10, 10])
        #expect(mac.queuedCount == 0, "the front app is never left to a background scan")
    }

    /// The real walk (`SecureFieldMask.scanTree`) over a fake Accessibility
    /// tree of a browser window whose page loads between two pictures: the
    /// first picture shows the empty page, the second the page with its
    /// password field, which is black on it.
    @Test func aWebPageThatLoadsAPasswordFieldIsBlackOnTheFirstPictureShowingIt() {
        let tree = SecureFieldWebFocusTests.Tree()
        tree.role[2] = .value("AXWindow")
        tree.role[3] = .value("AXWebArea")
        tree.kids[2] = .value([3])
        tree.kids[3] = .value([])  // still loading
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 800, height: 600)])
        var env = mac.environment
        env.scan = { _ in SecureFieldMask.scanTree(1, tree.ops, windows: { _ in [2] }) }
        let (m, _) = mask(mac, environment: env)
        m.contentChanged()
        #expect(m.verdict(.screen(front: 10)) == .mask([]))
        // The page is built: a form with a user name and a password field.
        let password = CGRect(x: 120, y: 260, width: 220, height: 28)
        tree.role[4] = .value("AXGroup")
        tree.kids[3] = .value([4])
        tree.kids[4] = .value([5, 6])
        tree.field(5, secure: false, at: CGRect(x: 120, y: 220, width: 220, height: 28))
        tree.field(6, secure: true, at: password)
        m.contentChanged()
        #expect(m.verdict(.screen(front: 10)) == .mask([password]))
    }

    /// The same pid under a new process (the app was relaunched) is a new
    /// app: its old scan does not count, it is scanned again first.
    @Test func aRelaunchedFrontAppIsScannedAgainBeforeTheFrame() {
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 400, height: 300)])
        let (m, _) = mask(mac)
        #expect(m.verdict(.screen(front: 10)) == .mask([]))
        let field = CGRect(x: 10, y: 10, width: 100, height: 20)
        mac.update {
            $0.started[10] = Date(timeIntervalSince1970: 1_900_000_000)
            $0.fields[10] = [field]
        }
        #expect(m.verdict(.screen(front: 10)) == .mask([field]))
        #expect(mac.scanned == [10, 10])
    }

    /// A focus that cannot be checked holds the frame before anything is scanned.
    @Test func aFocusThatCannotBeCheckedHoldsBeforeAnyScan() {
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 400, height: 300)])
        for focus in [SecureFieldMask.FocusedField.unknown, .noBounds, .noAccess] {
            let (m, _) = mask(mac, focus: focus)
            guard case .hold(.cannotMask, _) = m.verdict(.screen(front: 10)) else {
                Issue.record("\(focus) must hold")
                continue
            }
            #expect(mac.queuedCount == 0)
        }
    }

    /// A focused password field is blacked out on every frame, together with the scanned ones.
    @Test func theFocusedFieldIsAddedToTheScannedFields() {
        let mac = FakeMaskMac()
        let scanned = CGRect(x: 10, y: 200, width: 100, height: 20)
        mac.run(10, [CGRect(x: 0, y: 0, width: 400, height: 300)], fields: [scanned])
        let focused = CGRect(x: 10, y: 10, width: 100, height: 20)
        let (m, _) = mask(mac, focus: .secure(focused))
        _ = m.verdict(.screen(front: 10))
        mac.runScans()
        #expect(m.verdict(.screen(front: 10)) == .mask([focused, scanned]))
    }

    // MARK: Other visible apps

    /// Another app first seen on screen is blacked out where it shows until
    /// its first scan; then only its password fields are.
    @Test func anotherVisibleAppIsBlackedOutUntilScanned() {
        let mac = FakeMaskMac()
        let front = CGRect(x: 0, y: 0, width: 400, height: 300)
        mac.run(10, [front])
        let other = CGRect(x: 300, y: 200, width: 400, height: 300)
        let field = CGRect(x: 450, y: 400, width: 100, height: 20)
        mac.run(30, [other], fields: [field])
        let (m, _) = mask(mac)
        let before = rects(m.verdict(.screen(front: 10))) ?? []  // the front app is scanned, the other not yet
        // The part the front window hides is not blacked out (it shows the front window).
        let shown = VisibleWindows.subtract([front], from: other) ?? []
        #expect(shown.allSatisfy { covers(before, $0) })
        let hidden = other.intersection(front)
        #expect(before.allSatisfy { $0.intersection(hidden).isEmpty }, "the front window over it shows")
        mac.runScans()
        #expect(rects(m.verdict(.screen(front: 10))) == [field])
    }

    /// The other apps are scanned largest visible area first; afterwards they
    /// take turns, at most one rescan per rotation, the one scanned longest
    /// ago first (the larger one on a tie).
    @Test func otherAppsAreScannedLargestFirstThenInTurn() {
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 100, height: 100)])
        mac.run(30, [CGRect(x: 200, y: 0, width: 100, height: 100)])  // small
        mac.run(40, [CGRect(x: 400, y: 0, width: 300, height: 300)])  // large
        mac.run(50, [CGRect(x: 0, y: 400, width: 200, height: 200)])  // middle
        let (m, _) = mask(mac)
        _ = m.verdict(.screen(front: 10))
        mac.runScans()
        #expect(mac.scanned == [10, 40, 50, 30])
        // Within the rotation interval nothing more is scanned (the front app is fresh).
        mac.advance(0.2)
        _ = m.verdict(.screen(front: 10))
        #expect(mac.queuedCount == 0)
        // Past it: the front app (too old) first, then one other app, the one scanned longest ago.
        mac.advance(0.4)
        _ = m.verdict(.screen(front: 10))
        mac.runScans()
        #expect(Array(mac.scanned.dropFirst(4)) == [10, 40])
        mac.advance(0.6)
        _ = m.verdict(.screen(front: 10))
        mac.runScans()
        #expect(Array(mac.scanned.dropFirst(6)) == [10, 50], "40 was rescanned last time: 50 is now the oldest")
    }

    /// This app's own windows, system windows (the Dock) and windows that
    /// show nothing are neither scanned nor blacked out.
    @Test func ownAndSystemWindowsAreLeftAlone() {
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 400, height: 300)])
        mac.run(FakeMaskMac.own, [CGRect(x: 500, y: 0, width: 200, height: 100)], layer: 3)
        mac.run(60, [CGRect(x: 0, y: 700, width: 800, height: 80)], layer: 20, owner: "Dock")
        mac.update { $0.windows.append(WindowInfo(id: 99, ownerPID: 70, alpha: 0, bounds: CGRect(x: 0, y: 0, width: 50, height: 50))) }
        let (m, _) = mask(mac)
        _ = m.verdict(.screen(front: 10))
        mac.runScans()
        #expect(m.verdict(.screen(front: 10)) == .mask([]))
        #expect(mac.scanned == [10])
    }

    /// A capped scan (element or time limit) is logged once per app.
    @Test func aCappedScanIsLoggedOnce() {
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 400, height: 300)])
        mac.update { $0.capped = [10] }
        let lines = Mutex<[String]>([])
        let (m, _) = mask(mac, log: { line in lines.withLock { $0.append(line) } })
        for _ in 0..<3 {
            _ = m.verdict(.screen(front: 10))
            mac.runScans()
            mac.advance(1)
        }
        let logged = lines.withLock { $0 }.filter { $0.contains("stopped at its limit") }
        #expect(logged.count == 1)
    }

    /// Sharing one app: its focus and its own scan only, never another app's.
    @Test func sharingOneAppWaitsForItsScanOnly() {
        let mac = FakeMaskMac()
        let field = CGRect(x: 20, y: 20, width: 100, height: 20)
        mac.run(10, [CGRect(x: 0, y: 0, width: 400, height: 300)], fields: [field])
        mac.run(30, [CGRect(x: 0, y: 0, width: 800, height: 600)], fields: [CGRect(x: 1, y: 1, width: 5, height: 5)])
        let (m, _) = mask(mac)
        #expect(m.verdict(.app(10)) == .mask([field]))
        mac.runScans()
        #expect(mac.scanned == [10])
    }

    // MARK: Never-look apps

    /// A never-look app partly covered by another app's window: never
    /// scanned, and blacked out exactly where no other window hides it.
    @Test func aCoveredNeverLookAppIsBlackedOutOnlyWhereItShows() throws {
        let mac = FakeMaskMac()
        let cover = CGRect(x: 300, y: 100, width: 300, height: 300)
        let vault = CGRect(x: 100, y: 50, width: 400, height: 300)
        mac.run(10, [cover])
        mac.run(80, [vault], fields: [CGRect(x: 120, y: 60, width: 100, height: 20)])
        let (m, guardian) = mask(mac, vaults: [80])
        guardian.registry.insert(80)  // known since it launched
        _ = m.verdict(.screen(front: 10))
        mac.runScans()
        let out = rects(m.verdict(.screen(front: 10))) ?? []
        #expect(!mac.scanned.contains(80), "never scanned")
        let shown = try #require(VisibleWindows.subtract([cover], from: vault))
        #expect(shown.allSatisfy { covers(out, $0) }, "every uncovered part is black")
        let hidden = vault.intersection(cover)
        let blackInHidden = out.map { $0.intersection(hidden) }.filter { !$0.isNull && !$0.isEmpty }
        #expect(blackInHidden.isEmpty, "the cover window in front of it shows")
        #expect(abs(VisibleWindows.area(out) - (VisibleWindows.area([vault]) - VisibleWindows.area([hidden]))) < 0.5)
    }

    /// A never-look app in front of everything is blacked out entirely and
    /// is not waited for as the front app.
    @Test func aNeverLookFrontAppIsNotWaitedForAndIsBlack() {
        let mac = FakeMaskMac()
        let vault = CGRect(x: 100, y: 50, width: 400, height: 300)
        mac.run(80, [vault])
        let (m, guardian) = mask(mac, vaults: [80])
        guardian.registry.insert(80)
        #expect(m.verdict(.screen(front: 80)) == .mask([vault]))
        #expect(mac.queuedCount == 0)
    }

    /// A window of a never-look app the registry did not know yet (it
    /// launched a moment ago): the frame is held and the registry learns
    /// it, so the capture filter is rebuilt; the next frame blacks it out.
    @Test func anUnknownNeverLookWindowHoldsTheFrameOnce() {
        let mac = FakeMaskMac()
        mac.run(10, [CGRect(x: 0, y: 0, width: 400, height: 300)])
        let vault = CGRect(x: 500, y: 50, width: 300, height: 300)
        mac.run(80, [vault])
        let (m, guardian) = mask(mac, vaults: [80])
        let changed = Mutex(0)
        let token = NotificationCenter.default.addObserver(forName: ExcludedProcesses.changed, object: guardian.registry,
                                                           queue: nil) { _ in changed.withLock { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(token) }
        guard case .hold(.excludedAppVisible, _) = m.verdict(.screen(front: 10)) else {
            Issue.record("the first frame showing it is held")
            return
        }
        #expect(guardian.registry.contains(80))
        #expect(changed.withLock { $0 } == 1)
        _ = m.verdict(.screen(front: 10))
        mac.runScans()
        #expect(m.verdict(.screen(front: 10)) == .mask([vault]))
        #expect(!mac.scanned.contains(80))
    }

    /// Sharing a never-look app alone sends nothing at all.
    @Test func sharingANeverLookAppHoldsEveryFrame() {
        let mac = FakeMaskMac()
        mac.run(80, [CGRect(x: 0, y: 0, width: 300, height: 300)])
        let (m, _) = mask(mac, vaults: [80])
        for _ in 0..<3 {
            guard case .hold(.excludedAppVisible, _) = m.verdict(.app(80)) else {
                Issue.record("held")
                return
            }
        }
        #expect(mac.queuedCount == 0 && mac.scanned.isEmpty)
    }

    /// The live focus probe never asks a never-look app for its focused
    /// element; an element whose process cannot be told holds the frame.
    @Test func theFocusProbeSkipsNeverLookApps() {
        let tree = SecureFieldWebFocusTests.Tree()
        tree.focusedApp = .value(1)
        tree.focused[1] = .value(2)
        tree.field(2, secure: true)
        let pidOf: (Int) -> pid_t? = { $0 == 1 ? 80 : nil }
        let open = PasswordMask.skipping(tree.ops, skip: { _ in false }, pid: pidOf)
        #expect(SecureFieldMask.focusedField(.screen(front: nil), open) == .secure(SecureFieldWebFocusTests.box))
        tree.log.removeAll()
        let skipped = PasswordMask.skipping(tree.ops, skip: { $0 == 80 }, pid: pidOf)
        #expect(SecureFieldMask.focusedField(.screen(front: nil), skipped) == SecureFieldMask.FocusedField.none)
        #expect(!tree.log.contains("focused 1"), "the app is never asked")
        let unknown = PasswordMask.skipping(tree.ops, skip: { _ in false }, pid: { _ in nil })
        #expect(SecureFieldMask.focusedField(.screen(front: nil), unknown) == .unknown)
    }
}
