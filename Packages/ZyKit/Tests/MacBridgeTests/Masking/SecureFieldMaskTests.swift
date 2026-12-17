// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import ApplicationServices
import CoreGraphics
import Foundation
@testable import LegacyCapture
import Testing

/// Password fields are blacked out before a frame is encoded; when the
/// focused one cannot be checked or hidden, the frame is held. (The pixel
/// and hold-reporting parts run against the capturer in `CapturerPipelineTests`.)
@Suite struct SecureFieldMaskTests {
    typealias Read = SecureFieldMask.AXRead

    // MARK: The focused element: every error class

    static let secureField = CGRect(x: 10, y: 20, width: 100, height: 22)

    static func classify(focus: Read<Int> = .value(1), role: Read<String> = .value("AXTextField"),
                         subrole: Read<String> = .value("AXSecureTextField"), frame: Read<CGRect> = .value(secureField))
        -> SecureFieldMask.FocusedField {
        SecureFieldMask.classify(focus: focus, role: { _ in role }, subrole: { _ in subrole }, frame: { _ in frame })
    }

    @Test func onlyNoValueAndUnsupportedCountAsAbsent() {
        func read(_ e: AXError) -> Read<Int> { Read(e, nil) }
        for e in [AXError.noValue, .attributeUnsupported] {
            guard case .absent = read(e) else { Issue.record("\(e.rawValue) should be absent"); continue }
        }
        for e in [AXError.cannotComplete, .failure, .apiDisabled, .invalidUIElement, .notImplemented, .illegalArgument] {
            guard case .failed(let got) = read(e), got == e else { Issue.record("\(e.rawValue) should fail"); continue }
        }
        guard case .failed = Read<Int>(.success, nil) else { Issue.record("success with no value cannot be trusted"); return }
    }

    @Test func aPasswordFieldWithBoundsIsMasked() {
        #expect(Self.classify() == .secure(Self.secureField))
        #expect(Self.classify(role: .value("AXSecureTextField"), subrole: .absent) == .secure(Self.secureField))
    }

    @Test func nothingFocusedOrAnOrdinaryFieldIsNone() {
        #expect(Self.classify(focus: .absent) == SecureFieldMask.FocusedField.none)
        #expect(Self.classify(subrole: .absent) == SecureFieldMask.FocusedField.none)
        #expect(Self.classify(role: .value("AXButton"), subrole: .value("")) == SecureFieldMask.FocusedField.none)
    }

    @Test(arguments: [AXError.cannotComplete, .failure, .invalidUIElement, .notImplemented, .illegalArgument])
    func anyOtherErrorIsUnknown(error: AXError) {
        #expect(Self.classify(focus: .failed(error)) == .unknown)  // includes the timeout (cannotComplete)
        #expect(Self.classify(role: .failed(error)) == .unknown)  // an unreadable role
        #expect(Self.classify(subrole: .failed(error)) == .unknown)
    }

    @Test func noAccessibilityIsItsOwnCase() {
        #expect(Self.classify(focus: .failed(.apiDisabled)) == .noAccess)
        #expect(Self.classify(role: .failed(.apiDisabled)) == .noAccess)
        #expect(Self.classify(frame: .failed(.apiDisabled)) == .noAccess)
    }

    @Test(arguments: [CGRect(x: 1, y: 1, width: CGFloat.nan, height: 10), CGRect(x: CGFloat.nan, y: 1, width: 10, height: 10),
                      CGRect(x: 1, y: CGFloat.infinity, width: 10, height: 10), CGRect(x: 1, y: 1, width: 0, height: 10),
                      CGRect(x: 1, y: 1, width: 10, height: -3)])
    func badBoundsHoldTheFrame(rect: CGRect) {
        #expect(Self.classify(frame: .value(rect)) == .noBounds)
    }

    @Test func missingOrFailedBoundsHoldTheFrame() {
        #expect(Self.classify(frame: .absent) == .noBounds)
        #expect(Self.classify(frame: .failed(.cannotComplete)) == .noBounds)
    }

    // MARK: Verdicts

    final class Box: @unchecked Sendable {
        var t = 0.0, trusted = true, scans = 0
        var queued: [() -> Void] = []
    }

    func mask(focused: @escaping (SecureFieldMask.Scope) -> SecureFieldMask.FocusedField) -> (SecureFieldMask, Box) {
        let m = SecureFieldMask()
        let box = Box()
        m.now = { box.t }
        m.trusted = { box.trusted }
        m.background = { box.queued.append($0) }
        m.focused = focused
        m.scan = { pid in box.scans += 1; return .init(rects: pid == 42 ? [CGRect(x: 10, y: 10, width: 5, height: 5)] : []) }
        return (m, box)
    }

    /// Our own windows are scanned on main (a worker walking our SwiftUI
    /// children could wait for main while holding the Accessibility lock the
    /// next focus check needs), in both capture modes. The focused field is
    /// masked on every frame meanwhile; other apps stay in the background.
    @Test func ownWindowsAreScannedOnMainInBothCaptureModes() async {
        let pid = getpid()
        let other = CGRect(x: 50, y: 90, width: 80, height: 20)
        for scope in [SecureFieldMask.Scope.screen(front: pid), .app(pid)] {
            let (m, box) = mask { _ in .secure(Self.secureField) }
            m.scan = { target in
                #expect(target == pid)
                #expect(Thread.isMainThread)
                return .init(rects: [other])
            }
            let first = await Task.detached { m.verdict(scope) }.value
            #expect(first == .mask([Self.secureField]))
            // Wait behind the queued refresh without guessing how long it takes.
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            #expect(box.queued.isEmpty)
            #expect(m.verdict(scope) == .mask([Self.secureField, other]))
            // A different process keeps its background scan and its own mask.
            #expect(m.verdict(.app(pid + 1)) == .mask([Self.secureField]))
            #expect(box.queued.count == 1)
        }
    }

    /// The holds do not change for our own app: no Accessibility, or a focus
    /// that cannot be checked, still holds the frame before any scan.
    @Test func ownWindowsStillHoldWhenFocusIsUnknown() {
        let pid = getpid()
        let (m, box) = mask { _ in .unknown }
        m.scan = { _ in Issue.record("no scan before a hold"); return .init(rects: []) }
        #expect(m.verdict(.app(pid)) == .hold(.focusedUnknown))
        box.trusted = false
        let (n, nbox) = mask { _ in .none }
        nbox.trusted = false
        #expect(n.verdict(.screen(front: pid)) == .hold(.noAccess))
        #expect(box.queued.isEmpty && nbox.queued.isEmpty)
    }

    @Test func theFocusedFieldIsMaskedOnEveryFrameAndTheScanIsCached() {
        let (m, box) = mask { _ in .secure(CGRect(x: 1, y: 1, width: 5, height: 5)) }
        #expect(m.verdict(.screen(front: 42)) == .mask([CGRect(x: 1, y: 1, width: 5, height: 5)]))
        #expect(box.queued.count == 1 && box.scans == 0)
        box.queued.removeFirst()()
        box.t = 0.2
        guard case .mask(let two) = m.verdict(.screen(front: 42)) else { Issue.record("held"); return }
        #expect(two.count == 2 && box.queued.isEmpty)
        box.t = 0.6
        _ = m.verdict(.screen(front: 42))
        #expect(box.queued.count == 1)  // stale: rescans in the background, old result meanwhile
        box.queued.removeAll()
        #expect(m.verdict(.app(7)) == .mask([CGRect(x: 1, y: 1, width: 5, height: 5)]))  // never another app's fields
    }

    @Test func wholeScreenAsksSystemWideFocusEvenWithoutAFrontApp() {
        // A password prompt in a non-activating panel: the front app is unknown
        // or another one, but the system-wide focus is that prompt.
        var asked: [SecureFieldMask.Scope] = []
        let (m, _) = mask { scope in asked.append(scope); return .secure(Self.secureField) }
        #expect(m.verdict(.screen(front: nil)) == .mask([Self.secureField]))
        #expect(asked == [.screen(front: nil)])
    }

    @Test func eachFocusedFailureHoldsTheFrame() {
        let cases: [(SecureFieldMask.FocusedField, SecureFieldMask.Hold)] = [(.unknown, .focusedUnknown), (.noBounds, .noBounds),
                                                                             (.noAccess, .noAccess)]
        for (focused, hold) in cases {
            let (m, box) = mask { _ in focused }
            #expect(m.verdict(.screen(front: 42)) == .hold(hold))
            #expect(m.verdict(.app(42)) == .hold(hold))
            #expect(box.queued.isEmpty)  // nothing else is read for a held frame
        }
    }

    @Test func withoutAccessibilityEveryFrameIsHeld() {
        var probes = 0
        let (m, box) = mask { _ in probes += 1; return .none }
        box.trusted = false
        #expect(m.verdict(.screen(front: 42)) == .hold(.noAccess))
        #expect(m.verdict(.app(42)) == .hold(.noAccess))
        #expect(probes == 0)
        // Allowed later: frames flow once the cached answer is a second old.
        box.trusted = true
        box.t = 1.5
        #expect(m.verdict(.screen(front: nil)) == .mask([]))
    }

    @Test func aCappedScanIsLoggedOncePerApp() {
        let (m, box) = mask { _ in .none }
        m.scan = { _ in .init(rects: [], capped: true) }
        var logs: [String] = []
        m.onLog = { logs.append($0) }
        _ = m.verdict(.screen(front: 42))
        box.queued.removeFirst()()
        box.t = 1
        _ = m.verdict(.screen(front: 42))
        box.queued.removeFirst()()
        #expect(logs.count == 1 && logs[0].contains("stopped at its limit"))
    }

    // MARK: A hung app

    @Test func aHungProbeNeverStallsCapture() {
        let prober = Prober()
        let release = DispatchSemaphore(value: 0)
        let start = Date()
        // The app does not answer (as under kill -STOP): the frame is held after the limit.
        #expect(prober.run(limit: 0.1) { release.wait(); return .none } == .unknown)
        #expect(Date().timeIntervalSince(start) < 0.5)
        // While that probe is still stuck, the next frames are held at once.
        let again = Date()
        #expect(prober.run(limit: 0.1) { .none } == .unknown)
        #expect(Date().timeIntervalSince(again) < 0.05)
        // Once it returns, probes answer again.
        release.signal()
        var answered = SecureFieldMask.FocusedField.unknown
        for _ in 0..<50 where answered == .unknown {
            answered = prober.run(limit: 0.1) { .secure(Self.secureField) }
            if answered == .unknown { usleep(10_000) }
        }
        #expect(answered == .secure(Self.secureField))
    }
}
