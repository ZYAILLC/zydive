import CoreGraphics
import Foundation
import LegacyCapture
import TestSupport
import Testing

@testable import AppCore
@testable import MacBridge

/// Helpers for the input tests: permits, frames and backends with fakes.
enum InputTesting {
    /// A target that is never this process; liveness is faked in unit tests.
    static let fakeTarget = TargetProcess(pid: 999_001, startedAt: Date(timeIntervalSince1970: 1_800_000_000), bundleID: "com.example.target")

    /// A display of 1000 x 1000 points shot at 1000 x 1000 pixels: pixel x
    /// maps to global x + 0.5.
    static let squareMapping = Mapping(
        shotW: 1000, shotH: 1000, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1000, heightPt: 1000, scale: 1))

    static func frame(_ mapping: Mapping = squareMapping, seq: UInt32 = 1) -> Frame {
        Frame(
            seq: seq, jpeg: Data(), width: mapping.shotW, height: mapping.shotH, capturedAt: 0, mapping: mapping, changed: nil,
            windowCount: nil, frontApp: nil)
    }

    /// A parsed line and the permit the command runner would issue for it.
    static func permitted(
        _ command: Command, target: TargetProcess = fakeTarget, mode: RunMode = .background
    ) -> (ParsedLine, ExecutionPermit) {
        let line = ParsedLine(command: command, canonical: "\(command)", asWritten: "\(command)", index: 0)
        guard let permit = ExecutionPermit(line: line, target: target, mode: mode, origin: .user) else {
            fatalError("no permit for \(mode)")
        }
        return (line, permit)
    }

    /// A backend that records events instead of posting them, without
    /// accessibility, for the fake target.
    static func backend(
        stop: InputStopSignal = InputStopSignal(), clock: any SessionClock = ManualClock(),
        windows: [WindowInfo] = [WindowInfo(id: 7, ownerPID: fakeTarget.pid, bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000))],
        alive: Bool = true, opener: any AppOpening = NoOpener(), neverLook: NeverLookGuard = InputTesting.noNeverLook(),
        after: (@Sendable (Int) -> Void)? = nil, heldRecord: HeldKeysRecord? = nil
    ) -> (MacInputBackend, RecordingPoster) {
        let poster = RecordingPoster(stop: stop, after: after)
        let env = InputEnvironment(
            clock: clock, stop: stop, poster: poster, layout: KeyboardLayout(table: [:]), injected: InjectedInput(),
            windows: { windows }, isAlive: { _ in alive }, canPost: { true }, opener: opener, neverLook: neverLook,
            useAccessibility: false, textSettle: 0, blockingSleep: { _ in }, heldRecord: heldRecord)
        return (MacInputBackend(environment: env), poster)
    }

    /// A never-look guard on its own registry that knows no running apps:
    /// only `bundleIDs` and the pids in `pids` are refused.
    static func noNeverLook(_ bundleIDs: Set<String> = [], pids: Set<pid_t> = []) -> NeverLookGuard {
        let registry = ExcludedProcesses()
        registry.set(pids)
        return NeverLookGuard(
            list: NeverLookList(bundleIDs: bundleIDs), registry: registry, running: { [] }, lookup: { _ in nil },
            notifications: NotificationCenter())
    }

    /// Runs one command with a fresh permit.
    static func run(
        _ backend: MacInputBackend, _ command: Command, target: TargetProcess = fakeTarget, mode: RunMode = .background,
        frame: Frame? = frame(), table: ElementTable? = nil, axOnly: Bool = false
    ) async -> ActionResult {
        let (line, permit) = permitted(command, target: target, mode: mode == .guide || mode == .dryRun ? .background : mode)
        return await backend.perform(line, permit: permit, target: target, frame: frame, table: table, mode: mode, axOnly: axOnly)
    }
}

struct NoOpener: AppOpening {
    func open(_ name: String, activate: Bool) async -> OpenOutcome { .notFound }
    func bundleID(for name: String) async -> String? { nil }
}
