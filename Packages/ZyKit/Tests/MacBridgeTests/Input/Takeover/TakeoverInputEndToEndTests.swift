import AppKit
import ApplicationServices
import Foundation
import LegacyCapture
import TestSupport
import Testing

@testable import AppCore
@testable import MacBridge

/// Takeover mode with the real mouse and keyboard, only inside a fixture
/// window this test opens (never another app). Each test takes a second or
/// two and moves the real pointer, so they run only with `ZY_LIVE_TESTS=1`
/// (for example `ZY_LIVE_TESTS=1 scripts/e2e.sh --filter TakeoverInputEndToEndTests`).
/// Afterwards the app that was in front and the pointer are put back.
@Suite(.serialized, .liveExclusive) struct TakeoverInputEndToEndTests {
    static let available: Bool = {
        guard LiveTests.ready("TakeoverInputEndToEndTests") else { return false }
        let ok = AXIsProcessTrusted() && CGPreflightPostEventAccess()
        if !ok {
            printSkipped("TakeoverInputEndToEndTests", reason: "Accessibility permission is missing for the test process")
        }
        return ok
    }()

    /// The fixture's content: bottom right of the main display, Quartz global points.
    static var rect: CGRect {
        let d = CGDisplayBounds(CGMainDisplayID())
        return CGRect(x: d.maxX - 440, y: d.maxY - 380, width: 400, height: 300)
    }

    let mapping: Mapping = {
        let display = Displays.all().first ?? DisplayGeometry(id: 0, x: 0, y: 0, widthPt: 1440, heightPt: 900, scale: 2)
        return Displays.mapping(for: display)
    }()

    func wire(_ stop: InputStopSignal, holdLimit: Double = 10) -> TakeoverInputBackend {
        Takeover.makeBackend(
            InputEnvironment(clock: SystemSessionClock(), stop: stop),
            takeover: TakeoverEnvironment(holdLimit: holdLimit, watchInterval: 0.05))
    }

    func shot(_ p: CGPoint) throws -> (x: Int, y: Int) { try #require(mapping.toShot(p.x, p.y)) }

    func run(_ backend: MacInputBackend, _ command: Command, _ fx: TakeoverFixtureApp) async throws -> ActionResult {
        let target = try #require(ProcessLookup.target(pid: fx.pid))
        let (line, permit) = InputTesting.permitted(command, target: target, mode: .takeover)
        return await backend.perform(
            line, permit: permit, target: target, frame: InputTesting.frame(mapping), table: nil, mode: .takeover, axOnly: false)
    }

    /// The app in front and the pointer before the test, put back after it.
    struct UserState {
        let front = NSWorkspace.shared.frontmostApplication
        let pointer = CGEvent(source: nil)?.location ?? .zero

        func restore() {
            CGWarpMouseCursorPosition(pointer)
            _ = front?.activate()
        }
    }

    func near(_ a: CGPoint?, _ b: CGPoint, within d: Double = 2) -> Bool {
        guard let a else { return false }
        return abs(a.x - b.x) <= d && abs(a.y - b.y) <= d
    }

    @Test(.enabled(if: TakeoverInputEndToEndTests.available))
    func dragRightClickAndChordInTheFixture() async throws {
        let user = UserState()
        defer { user.restore() }
        let fx = try await TakeoverFixtureApp.launch(Self.rect)
        defer { fx.terminate() }
        let wired = wire(InputStopSignal())
        let a = CGPoint(x: fx.rect.minX + 60, y: fx.rect.minY + 80)
        let b = CGPoint(x: fx.rect.minX + 300, y: fx.rect.minY + 200)
        let (sa, sb) = (try shot(a), try shot(b))

        // Not in front yet: brought forward once, then dragged.
        let drag = try await run(wired.backend, .drag(x1: sa.x, y1: sa.y, x2: sb.x, y2: sb.y), fx)
        #expect(drag.ok && drag.via == .takeover, "\(drag)")
        #expect(await fx.waitFor { !fx.events("up").isEmpty })
        #expect(!fx.events("activated").isEmpty)
        #expect(near(fx.events("down").first.flatMap(fx.globalPoint), a))
        #expect(fx.events("dragged").count >= 2)
        #expect(near(fx.events("up").last.flatMap(fx.globalPoint), b))

        let right = try await run(wired.backend, .click(x: sb.x, y: sb.y, button: .right, count: 1), fx)
        #expect(right.ok)
        #expect(await fx.waitFor { !fx.events("right_up").isEmpty })
        #expect(near(fx.events("right_down").first.flatMap(fx.globalPoint), b))

        let chord = try await run(wired.backend, .press(keys: ["cmd", "shift", "z"]), fx)
        #expect(chord.ok)
        #expect(await fx.waitFor { fx.events("key").contains { ($0["chars"] as? String)?.lowercased() == "z" } })
        let z = fx.events("key").first { ($0["chars"] as? String)?.lowercased() == "z" }
        let mods = Set(z?["mods"] as? [String] ?? [])
        #expect(mods.isSuperset(of: ["cmd", "shift"]))
    }

    @Test(.enabled(if: TakeoverInputEndToEndTests.available))
    func aCoveredPointIsRefusedAndAnUncoveredOneIsClicked() async throws {
        let user = UserState()
        defer { user.restore() }
        let fx = try await TakeoverFixtureApp.launch(Self.rect)
        defer { fx.terminate() }
        let cover = try await TakeoverFixtureApp.launch(
            CGRect(x: fx.rect.minX, y: fx.rect.minY, width: 150, height: fx.rect.height), cover: true)
        defer { cover.terminate() }
        let wired = wire(InputStopSignal())
        let covered = try shot(CGPoint(x: fx.rect.minX + 70, y: fx.rect.midY))
        let r = try await run(wired.backend, .click(x: covered.x, y: covered.y, button: .left, count: 1), fx)
        #expect(r.code == .occluded, "\(r)")
        let open = try shot(CGPoint(x: fx.rect.minX + 300, y: fx.rect.midY))
        #expect(try await run(wired.backend, .click(x: open.x, y: open.y, button: .left, count: 1), fx).ok)
        #expect(await fx.waitFor { fx.events("down").count == 1 })
        #expect(near(fx.events("down").first.flatMap(fx.globalPoint), CGPoint(x: fx.rect.minX + 300, y: fx.rect.midY)))
    }

    @Test(.enabled(if: TakeoverInputEndToEndTests.available))
    func aStopWhileHoldingLetsTheButtonGoWhereItWentDown() async throws {
        let user = UserState()
        defer { user.restore() }
        let fx = try await TakeoverFixtureApp.launch(Self.rect)
        defer { fx.terminate() }
        let stop = InputStopSignal()
        let wired = wire(stop)
        let a = CGPoint(x: fx.rect.minX + 80, y: fx.rect.minY + 100)
        let (sa, sb) = (try shot(a), try shot(CGPoint(x: fx.rect.minX + 320, y: fx.rect.minY + 220)))
        #expect(try await run(wired.backend, .move(x: sa.x, y: sa.y), fx).ok)
        #expect(try await run(wired.backend, .holdMouse(.left), fx).ok)
        #expect(try await run(wired.backend, .move(x: sb.x, y: sb.y), fx).ok)
        #expect(await fx.waitFor { !fx.events("dragged").isEmpty })
        wired.backend.stop()
        await wired.backend.releaseAll()
        #expect(await fx.waitFor { !fx.events("up").isEmpty })
        #expect(near(fx.events("up").last.flatMap(fx.globalPoint), a), "\(fx.events("up"))")
    }

    @Test(.enabled(if: TakeoverInputEndToEndTests.available))
    func aHeldKeyIsLetGoAfterTheHoldLimit() async throws {
        let user = UserState()
        defer { user.restore() }
        let fx = try await TakeoverFixtureApp.launch(Self.rect)
        defer { fx.terminate() }
        // A short limit so the test takes a second, not ten.
        let wired = wire(InputStopSignal(), holdLimit: 0.5)
        wired.watchdog.start()
        defer { wired.watchdog.stop() }
        let p = try shot(CGPoint(x: fx.rect.midX, y: fx.rect.midY))
        #expect(try await run(wired.backend, .click(x: p.x, y: p.y, button: .left, count: 1), fx).ok)
        #expect(try await run(wired.backend, .hold(key: "shift"), fx).ok)
        #expect(await fx.waitFor { fx.events("flags").contains { ($0["mods"] as? [String])?.contains("shift") == true } })
        #expect(
            await fx.waitFor(3) {
                fx.events("flags").last.map { ($0["mods"] as? [String])?.contains("shift") == false } ?? false
            })
    }
}
