import AppKit
import ApplicationServices
import Carbon
import Foundation
import LegacyCapture
import Synchronization
import TestSupport
import Testing

@testable import AppCore
@testable import MacBridge

/// Background mode against a real app: the input fixture, launched as its
/// own process and never activated. Whatever app the user has in front
/// stays in front, and the pointer does not move. Only the fixture is
/// driven; nothing is captured.
@Suite(.serialized, .liveExclusive) struct BackgroundInputEndToEndTests {
    /// Off unless `ZY_LIVE_TESTS=1`: these tests open windows and post input.
    static let available: Bool = {
        guard LiveTests.ready("BackgroundInputEndToEndTests") else { return false }
        let ok = AXIsProcessTrusted() && CGPreflightPostEventAccess()
        if !ok {
            printSkipped("BackgroundInputEndToEndTests", reason: "Accessibility permission is missing for the test process")
        }
        return ok
    }()

    /// The fixture window's content, Quartz global points.
    static let rect = CGRect(x: 80, y: 140, width: 460, height: 400)

    let mapping: Mapping = {
        let display = Displays.all().first ?? DisplayGeometry(id: 0, x: 0, y: 0, widthPt: 1440, heightPt: 900, scale: 2)
        return Displays.mapping(for: display)
    }()

    var frame: Frame { InputTesting.frame(mapping) }

    func backend(stop: InputStopSignal = InputStopSignal(), poster: CountingPoster? = nil) -> MacInputBackend {
        let poster = poster ?? CountingPoster(stop: stop)
        return MacInputBackend(environment: InputEnvironment(clock: SystemSessionClock(), stop: stop, poster: poster))
    }

    func target(_ fx: InputFixtureApp) throws -> TargetProcess {
        try #require(ProcessLookup.target(pid: fx.pid))
    }

    /// Screenshot pixel of a global point.
    func shot(_ p: CGPoint) throws -> (x: Int, y: Int) {
        try #require(mapping.toShot(p.x, p.y))
    }

    /// Runs one command with a fresh permit. A pointer command first waits
    /// until the fixture is on top at its point (`visible`), unless the test
    /// expects it covered.
    func run(
        _ backend: MacInputBackend, _ command: Command, _ fx: InputFixtureApp, table: ElementTable? = nil, visible: Bool = true
    ) async throws -> ActionResult {
        let t = try target(fx)
        var point: (x: Int, y: Int)?
        switch command {
        case .click(let x, let y, _, _), .scroll(let x, let y, _, _): point = (x, y)
        default: break
        }
        if visible, let point {
            let g = mapping.toGlobal(Double(point.x), Double(point.y))
            let p = CGPoint(x: g.x, y: g.y)
            #expect(await fx.waitOnTop(at: p), "the fixture is not on top at \(p): \(covering(p))")
        }
        let (line, permit) = InputTesting.permitted(command, target: t)
        return await backend.perform(line, permit: permit, target: t, frame: frame, table: table, mode: .background, axOnly: false)
    }

    /// What covers `p`, for failure messages.
    func covering(_ p: CGPoint) -> String {
        WindowStack.onScreenForInput().filter { $0.bounds.contains(p) }
            .map { "\($0.ownerName ?? "?")(\($0.ownerPID)) layer \($0.layer) \($0.bounds)" }.joined(separator: "; ")
    }

    func click(_ p: CGPoint) throws -> Command {
        let s = try shot(p)
        return .click(x: s.x, y: s.y, button: .left, count: 1)
    }

    func center(_ fx: InputFixtureApp, _ id: String) throws -> CGPoint {
        let f = try #require(fx.frame(id), "\(id) not found")
        return CGPoint(x: f.midX, y: f.midY)
    }

    /// What must not change while acting in the background.
    struct UserState: Equatable {
        let frontmost: pid_t?
        let pointer: CGPoint

        static var now: UserState {
            UserState(
                frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                pointer: CGEvent(source: nil)?.location ?? .zero)
        }
    }

    /// Checks that acting on the fixture left the user's front app and
    /// pointer alone, by what the input path did: nothing went to the system
    /// event stream (the poster counts it, and a session event tap sees no
    /// event carrying our tag, which is how input could move the pointer or
    /// reach the front app), and the fixture never came forward. Other
    /// software on this Mac may move the pointer or switch apps while tests
    /// run (warping the pointer makes no event), so equality is only reported.
    func expectUntouched(since before: UserState, _ fx: InputFixtureApp, poster: CountingPoster, watch: TaggedEventWatch?) {
        #expect(poster.systemEvents == 0)
        #expect(fx.events("activated").isEmpty)
        let now = UserState.now
        #expect(now.frontmost != fx.pid)
        if let watch {
            #expect(watch.tagged == 0, "events with our tag reached the session event stream")
        } else {
            printSkipped("session event tap", reason: "could not create a listen-only event tap")
            #expect(now == before)
        }
        if now != before { print("note: front app or pointer changed by other software during the test: \(before) -> \(now)") }
    }

    @Test(.enabled(if: BackgroundInputEndToEndTests.available))
    func clickTypeAndScrollWithAnotherAppInFront() async throws {
        let fx = try await InputFixtureApp.launch(Self.rect)
        defer { fx.terminate() }
        let before = UserState.now
        let watch = TaggedEventWatch()
        defer { watch?.stop() }
        #expect(before.frontmost != fx.pid)
        let stop = InputStopSignal()
        let poster = CountingPoster(stop: stop)
        let backend = backend(stop: stop, poster: poster)

        // A button: pressed through accessibility.
        let button = try center(fx, "press-button")
        var r = try await run(backend, try click(button), fx)
        #expect(r.ok && r.via == .accessibility, "\(r) at \(button): \(covering(button))")
        #expect(await fx.waitFor { fx.events("button").count == 1 })

        // A plain view without actions: events sent to the process.
        r = try await run(backend, try click(try center(fx, "pad")), fx)
        #expect(r.ok && r.via == .events, "\(r)")
        #expect(await fx.waitFor { fx.events("pad_down").count == 1 && fx.events("pad_up").count == 1 })

        // A text field: focused, then typed into, Chinese included, once.
        r = try await run(backend, try click(try center(fx, "name-field")), fx)
        #expect(r.ok && r.via == .accessibility, "\(r)")
        r = try await run(backend, .type("Hello 世界"), fx)
        #expect(r.ok && r.via == .accessibility, "\(r)")
        #expect(fx.value("name-field") == "Hello 世界")
        r = try await run(backend, .type("，再见"), fx)
        #expect(r.ok, "\(r)")
        #expect(fx.value("name-field") == "Hello 世界，再见")
        // cmd+a is checked in the field, then the next text replaces it.
        r = try await run(backend, .press(keys: ["cmd", "a"]), fx)
        #expect(r.ok && r.via == .accessibility, "\(r)")
        r = try await run(backend, .type("新名字"), fx)
        #expect(r.ok && r.via == .accessibility, "\(r)")
        #expect(fx.value("name-field") == "新名字")

        // A list: scrolled by events sent to the process.
        let list = try center(fx, "list")
        let s = try shot(list)
        r = try await run(backend, .scroll(x: s.x, y: s.y, dx: 0, dy: 120), fx)
        #expect(r.ok && r.via == .events, "\(r)")
        #expect(await fx.waitFor { fx.events("scroll").contains { ($0["y"] as? Double) != 1500 } })

        // The user's front app and pointer never moved; the fixture never came forward.
        expectUntouched(since: before, fx, poster: poster, watch: watch)
        #expect(fx.events("button").count == 1 && fx.events("pad_down").count == 1)
    }

    @Test(.enabled(if: BackgroundInputEndToEndTests.available))
    func unicodeKeysTypeChineseExactlyOnceWhereAccessibilityCannotWrite() async throws {
        let fx = try await InputFixtureApp.launch(Self.rect)
        defer { fx.terminate() }
        let before = UserState.now
        let watch = TaggedEventWatch()
        defer { watch?.stop() }
        let source = await MainActor.run { () -> String in
            guard let s = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
                let raw = TISGetInputSourceProperty(s, kTISPropertyInputSourceID)
            else { return "unknown" }
            return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
        }
        print("input source during the Unicode key test: \(source)")
        let stop = InputStopSignal()
        let poster = CountingPoster(stop: stop)
        let backend = backend(stop: stop, poster: poster)
        let keysOnly = try center(fx, "keys-only")
        var r = try await run(backend, try click(keysOnly), fx)
        #expect(r.ok, "\(r) at \(keysOnly): \(covering(keysOnly))")
        let text = "你好，世界 Zoë 🍎 and a second chunk"
        r = try await run(backend, .type(text), fx)
        #expect(r.ok && r.via == .events, "\(r)")
        #expect(fx.value("keys-only") == text)
        #expect(await fx.waitFor { (fx.events("keys_text").last?["value"] as? String) == text })
        expectUntouched(since: before, fx, poster: poster, watch: watch)
    }

    @Test(.enabled(if: BackgroundInputEndToEndTests.available))
    func anUnconfirmedWriteIsNeverTypedAgain() async throws {
        let fx = try await InputFixtureApp.launch(Self.rect)
        defer { fx.terminate() }
        let backend = backend()
        var r = try await run(backend, try click(try center(fx, "ignores-writes")), fx)
        #expect(r.ok, "\(r)")
        r = try await run(backend, .type("only once"), fx)
        #expect(r.code == .replacementUnverified, "\(r)")
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fx.events("ignored_write").count == 1)
        #expect(fx.events("ignores_text").isEmpty)
        #expect(fx.value("ignores-writes") == "")
    }

    @Test(.enabled(if: BackgroundInputEndToEndTests.available))
    func anAppThatIgnoresInputNeedsTakeover() async throws {
        let fx = try await InputFixtureApp.launch(Self.rect)
        defer { fx.terminate() }
        let backend = backend()
        let frozen = try center(fx, "frozen")
        var r = try await run(backend, try click(frozen), fx)
        #expect(r.ok && r.via == .accessibility, "\(r) at \(frozen): \(covering(frozen))")
        r = try await run(backend, .type("abc"), fx)
        #expect(r.code == .needsTakeover, "\(r)")
        #expect(fx.value("frozen") == "fixed")
        // The keys reached the app (and were ignored), once.
        #expect(await fx.waitFor { fx.events("frozen_key").count == 1 })
    }

    @Test(.enabled(if: BackgroundInputEndToEndTests.available))
    func elementCommandsWorkWithTheWholeScreenShared() async throws {
        let fx = try await InputFixtureApp.launch(Self.rect)
        defer { fx.terminate() }
        let before = UserState.now
        let watch = TaggedEventWatch()
        defer { watch?.stop() }
        let button = try #require(fx.frame("press-button"))
        let field = try #require(fx.frame("name-field"))
        func rect(_ r: CGRect) throws -> PixelRect { try #require(AXElementLocator.pixelRect(r, mapping: mapping)) }
        let moved = try rect(button.offsetBy(dx: 0, dy: 60))
        let table = ElementTable(
            id: "t1", frameSeq: 1,
            items: [
                1: UIElementInfo(id: 1, role: "AXButton", title: "Press Me", identifier: "press-button", rect: try rect(button)),
                2: UIElementInfo(id: 2, role: "AXTextField", identifier: "name-field", rect: try rect(field)),
                3: UIElementInfo(id: 3, role: "AXCheckBox", title: "Press Me", rect: try rect(button)),
                4: UIElementInfo(id: 4, role: "AXButton", title: "Press Me", identifier: "press-button", rect: moved),
            ], truncated: false)
        let stop = InputStopSignal()
        let poster = CountingPoster(stop: stop)
        let backend = backend(stop: stop, poster: poster)

        var r = try await run(backend, .pressElement(ElementRef(number: 1, table: "t1")), fx, table: table)
        #expect(r.ok && r.via == .accessibility, "\(r)")
        #expect(await fx.waitFor { fx.events("button").count == 1 })

        r = try await run(backend, .typeElement(ElementRef(number: 2, table: "t1"), text: "张伟 Zoë"), fx, table: table)
        #expect(r.ok, "\(r)")
        #expect(fx.value("name-field") == "张伟 Zoë")

        // Another role, a moved element, another table: nothing is pressed.
        r = try await run(backend, .pressElement(ElementRef(number: 3, table: "t1")), fx, table: table)
        #expect(r.code == .staleTarget, "\(r)")
        r = try await run(backend, .pressElement(ElementRef(number: 4, table: "t1")), fx, table: table)
        #expect(r.code == .staleTarget || r.code == .notFound, "\(r)")
        r = try await run(backend, .pressElement(ElementRef(number: 1, table: "t0")), fx, table: table)
        #expect(r.code == .staleTarget, "\(r)")
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fx.events("button").count == 1)
        expectUntouched(since: before, fx, poster: poster, watch: watch)
    }

    @Test(.enabled(if: BackgroundInputEndToEndTests.available))
    func aPointCoveredByAnotherWindowIsRefused() async throws {
        let fx = try await InputFixtureApp.launch(Self.rect)
        defer { fx.terminate() }
        let pad = try #require(fx.frame("pad"))
        // A second fixture covering the right half of the pad.
        let cover = try await InputFixtureApp.launch(
            CGRect(x: pad.midX, y: pad.minY - 10, width: pad.width, height: pad.height + 20), cover: true)
        defer { cover.terminate() }
        let backend = backend()
        let covered = CGPoint(x: pad.minX + pad.width * 0.8, y: pad.midY)
        #expect(await cover.waitOnTop(at: covered), "the cover is not on top: \(covering(covered))")
        var r = try await run(backend, try click(covered), fx, visible: false)
        #expect(r.code == .occluded, "\(r)")
        r = try await run(backend, try click(CGPoint(x: pad.minX + pad.width * 0.2, y: pad.midY)), fx)
        #expect(r.ok && r.via == .events, "\(r)")
        #expect(await fx.waitFor { fx.events("pad_down").count == 1 })
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(fx.events("pad_down").count == 1)
    }

    @Test(.enabled(if: BackgroundInputEndToEndTests.available))
    func withoutAPermitOrAfterAStopNothingHappens() async throws {
        let fx = try await InputFixtureApp.launch(Self.rect)
        defer { fx.terminate() }
        let backend = backend()
        let t = try target(fx)
        let press = try click(try center(fx, "press-button"))

        // A used permit.
        let (line, permit) = InputTesting.permitted(press, target: t)
        try permit.redeem(for: line, target: t, mode: .background)
        var r = await backend.perform(line, permit: permit, target: t, frame: frame, table: nil, mode: .background, axOnly: false)
        #expect(r.code == .permitRejected)
        // Explain mode.
        let (l2, p2) = InputTesting.permitted(press, target: t)
        r = await backend.perform(l2, permit: p2, target: t, frame: frame, table: nil, mode: .guide, axOnly: false)
        #expect(r.code == .modeForbidsInput)
        // Stopped.
        backend.stop()
        r = try await run(backend, press, fx)
        #expect(r.code == .cancelled)
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(fx.events("button").isEmpty)
        // After a reset the same click works.
        backend.resetStop()
        r = try await run(backend, press, fx)
        #expect(r.ok, "\(r)")
        #expect(await fx.waitFor { fx.events("button").count == 1 })
    }
}

/// The real poster, counting what goes to the system event stream (which
/// moves the real pointer). Background mode must never send anything there.
final class CountingPoster: EventPosting {
    private let real: CGEventPoster
    private let system = Mutex(0)

    init(stop: InputStopSignal) { real = CGEventPoster(stop: stop) }

    var systemEvents: Int { system.withLock { $0 } }

    func post(_ e: OSEvent, to target: PostTarget) throws(PostError) {
        if target == .system { system.withLock { $0 += 1 } }
        try real.post(e, to: target)
    }
}

/// A listen-only session event tap that counts events carrying our tag.
/// Nothing else is looked at or kept.
final class TaggedEventWatch: @unchecked Sendable {
    // @unchecked: `count` is a Mutex; `tap` and `loop` are set before the
    // thread starts work and read only in `stop()`.
    final class Counter: @unchecked Sendable {
        let value = Mutex(0)
    }

    private let counter = Counter()
    private let tap: CFMachPort
    private var loop: CFRunLoop?
    private let started = DispatchSemaphore(value: 0)

    var tagged: Int { counter.value.withLock { $0 } }

    init?() {
        let types: [CGEventType] = [
            .mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .leftMouseDragged, .keyDown, .keyUp,
            .scrollWheel, .otherMouseDown, .otherMouseUp,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
                callback: { _, _, event, info in
                    if InputEventTag.isOurs(event.getIntegerValueField(.eventSourceUserData)), let info {
                        Unmanaged<Counter>.fromOpaque(info).takeUnretainedValue().value.withLock { $0 += 1 }
                    }
                    return Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(counter).toOpaque())
        else { return nil }
        self.tap = tap
        let thread = Thread { [self] in
            let source = CFMachPortCreateRunLoopSource(nil, self.tap, 0)
            loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, source, .commonModes)
            CGEvent.tapEnable(tap: self.tap, enable: true)
            started.signal()
            CFRunLoopRun()
        }
        thread.start()
        started.wait()
    }

    func stop() {
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        if let loop { CFRunLoopStop(loop) }
    }
}
