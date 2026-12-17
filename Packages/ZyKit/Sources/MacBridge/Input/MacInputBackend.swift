// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import Foundation

/// Everything the input path depends on, replaceable in tests.
public struct InputEnvironment: Sendable {
    public var clock: any SessionClock
    public var stop: InputStopSignal
    public var poster: any EventPosting
    public var layout: KeyboardLayout
    public var injected: InjectedInput
    /// On-screen windows, front to back.
    public var windows: @Sendable () -> [WindowInfo]
    /// Whether the process is still the one the target names.
    public var isAlive: @Sendable (TargetProcess) -> Bool
    /// Whether this app may send input (Accessibility).
    public var canPost: @Sendable () -> Bool
    public var opener: any AppOpening
    /// This app's own process: never a target.
    public var ownPID: pid_t
    /// The apps the user never lets the model see: commands aimed at them,
    /// and `open` of them, are refused. The app passes the guard that
    /// follows its settings; the default refuses the default list.
    public var neverLook: NeverLookGuard
    /// Accessibility first (off only in tests that check the event path).
    public var useAccessibility: Bool
    /// Seconds to wait for a text write (or a scroll) to show up.
    public var textSettle: Double
    /// Blocking sleep on the input queue, in seconds.
    public var blockingSleep: @Sendable (Double) -> Void
    /// Where the keys held right now are written, so the next launch can let
    /// go of them after a crash (`StrayModifiers.release`); nil: not written.
    /// The app passes `HeldKeysRecord.standard()`.
    public var heldRecord: HeldKeysRecord?
    var locator: any ElementLocating = AXElementLocator()
    /// The accessibility element of a process (tests use fake trees).
    var accessibility: @Sendable (pid_t) -> any AXInputNode = { AXHandle.application(pid: $0) }

    public init(
        clock: any SessionClock, stop: InputStopSignal = InputStopSignal(), poster: (any EventPosting)? = nil,
        layout: KeyboardLayout = .shared, injected: InjectedInput = .shared,
        windows: @escaping @Sendable () -> [WindowInfo] = { WindowStack.onScreenForInput() },
        isAlive: @escaping @Sendable (TargetProcess) -> Bool = { ProcessLookup.isAlive($0) },
        canPost: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() && CGPreflightPostEventAccess() },
        opener: any AppOpening = WorkspaceOpener(), ownPID: pid_t = getpid(),
        neverLook: NeverLookGuard = NeverLookGuard(list: NeverLookList(bundleIDs: NeverLookList.defaultBundleIDs)),
        useAccessibility: Bool = true, textSettle: Double = 0.2,
        blockingSleep: @escaping @Sendable (Double) -> Void = { usleep(useconds_t(max(0, $0) * 1_000_000)) },
        heldRecord: HeldKeysRecord? = nil
    ) {
        self.heldRecord = heldRecord
        self.clock = clock
        self.stop = stop
        self.poster = poster ?? CGEventPoster(stop: stop, layout: layout, windows: windows, ownPID: ownPID)
        self.layout = layout
        self.injected = injected
        self.windows = windows
        self.isAlive = isAlive
        self.canPost = canPost
        self.opener = opener
        self.ownPID = ownPID
        self.neverLook = neverLook
        self.useAccessibility = useAccessibility
        self.textSettle = textSettle
        self.blockingSleep = blockingSleep
    }
}

/// The takeover path (the real mouse and keyboard), added next to the
/// background path. It runs on the input queue with the shared session,
/// after `MacInputBackend` checked the permit, mode, stop flag and target.
public protocol TakeoverPath: AnyObject {
    func run(_ command: Command, target: TargetProcess, frame: Frame?, table: ElementTable?, axOnly: Bool) -> ActionResult
}

/// The one input backend of the app.
///
/// Every call redeems its `ExecutionPermit` before anything else: no
/// permit, no action. Explain and dry-run modes never act (checked here a
/// second time, after the command runner). Then the stop flag, apps on the
/// never-look list (refused in both modes, and `open` of them too; letting
/// go of held keys and buttons still works), this app's own process (never a
/// target: it would hang), and whether the target process is still the same
/// one. Only then does the background or takeover path run.
///
/// An actor on its own serial queue: accessibility calls and event posting
/// block, so they stay off the cooperative pool and the main thread. Each
/// command's accessibility calls and events run in one synchronous stretch
/// on that queue, so two commands never interleave their events (the command
/// runner sends one line at a time anyway). Stopping does not queue behind a
/// running command: `stop()` is nonisolated and sets an atomic flag that is
/// checked before every event. The command runner calls it first on every
/// stop path (its own stop, the process-wide stop switch, a takeover), and
/// `releaseAll()` only afterwards.
public actor MacInputBackend: InputBackend {
    private let queue: DispatchSerialQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let env: InputEnvironment
    private let session: InputSession
    private let background: BackgroundInput
    private let takeover: (any TakeoverPath)?

    public init(environment: InputEnvironment, takeover: (@Sendable (InputSession) -> any TakeoverPath)? = nil) {
        queue = DispatchSerialQueue(label: "input", qos: .userInteractive)
        env = environment
        let sleep = environment.blockingSleep
        let session = InputSession(poster: environment.poster, stop: environment.stop, clock: environment.clock) { sleep($0) }
        if let record = environment.heldRecord { session.onHeldKeys = { record.write($0) } }
        self.session = session
        background = BackgroundInput(session: session, env: environment)
        self.takeover = takeover?(session)
    }

    /// Stops at once: no further event goes out (releases still do) until
    /// `resetStop()`. Callable from any thread; never waits for the queue.
    public nonisolated func stop() { env.stop.stop() }

    /// Allows input again; the task loop calls it (through the command
    /// runner) when a task starts or continues after a pause.
    public nonisolated func resetStop() { env.stop.reset() }

    public nonisolated var isStopped: Bool { env.stop.isStopped }

    /// Events posted so far (tests, logs).
    public var postedCount: Int { session.postedCount }

    public func releaseAll() async {
        session.releaseAll()
        background.reset()
    }

    public func perform(
        _ line: ParsedLine, permit: ExecutionPermit, target: TargetProcess, frame: Frame?, table: ElementTable?,
        mode: RunMode, axOnly: Bool
    ) async -> ActionResult {
        env.injected.begin()
        defer { env.injected.end() }
        // No permit, no action: redeemed first, used up whatever happens next.
        do {
            try permit.redeem(for: line, target: target, mode: mode)
        } catch {
            return .failure(error.failureCode, detail: "permit refused: \(error)")
        }
        guard mode.performsInput else { return .failure(.modeForbidsInput) }
        if env.stop.isStopped { return .failure(.cancelled, detail: "stopped") }
        if !Self.onlyLetsGo(line.command), env.neverLook.refuses(target) {
            return .failure(.denied, detail: Self.neverLookDetail)
        }
        guard target.pid != env.ownPID else { return .failure(.unsupported, detail: PostError.ownProcess.detail) }
        guard target.pid > 0, env.isAlive(target) else { return .failure(.targetGone) }

        let command = line.command
        switch command {
        case .say, .note, .done, .task, .plan, .ask:
            return ActionResult(ok: true, via: .none, postedAt: env.clock.now())
        case .pointAt, .pointText, .draw, .clearDrawings:
            // Shown by the overlay; nothing is sent.
            return ActionResult(ok: true, via: .none, postedAt: env.clock.now())
        case .inspect, .copy:
            return .failure(.unsupported, detail: "not an input command")
        case .wait(let ms):
            return await wait(milliseconds: ms)
        case .open(let name):
            return await open(name, mode: mode)
        default:
            break
        }
        guard env.canPost() else { return .failure(.permissionMissing, detail: "Accessibility permission is missing") }
        if Self.sendsKeys(command) { await env.layout.warmUp() }
        // Awaiting above may have let a stop in.
        if env.stop.isStopped { return .failure(.cancelled, detail: "stopped") }

        switch mode {
        case .background:
            return background.run(command, target: target, frame: frame, table: table, axOnly: axOnly)
        case .takeover:
            guard let takeover else { return .failure(.unsupported, detail: "takeover is not available") }
            return takeover.run(command, target: target, frame: frame, table: table, axOnly: axOnly)
        case .dryRun, .guide:
            return .failure(.modeForbidsInput)
        }
    }

    /// What the engine tells the model about a refused never-look app.
    static let neverLookDetail = "this app is on the user's never-look list: it is never seen or operated"

    /// Lets go of held keys or buttons: never refused, so nothing stays down.
    private static func onlyLetsGo(_ c: Command) -> Bool {
        switch c {
        case .release, .releaseAll, .releaseMouse: true
        default: false
        }
    }

    private static func sendsKeys(_ c: Command) -> Bool {
        switch c {
        case .press, .hold, .release, .releaseAll, .type, .typeElement: true
        default: false
        }
    }

    /// `wait MS` on the session clock, in slices, ending early on a stop.
    private func wait(milliseconds ms: Int) async -> ActionResult {
        let end = env.clock.now() + Double(max(0, ms)) / 1000
        while true {
            if env.stop.isStopped { return .failure(.cancelled, detail: "stopped") }
            let left = end - env.clock.now()
            if left <= 0 { break }
            do {
                try await env.clock.sleep(seconds: min(left, 0.05))
            } catch {
                return .failure(.cancelled, detail: "cancelled")
            }
        }
        return ActionResult(ok: true, via: .none, postedAt: env.clock.now())
    }

    /// `open "app"`, a folder or a link: background asks not to bring it forward. An app on the
    /// never-look list, or a file or folder that would open in one, is
    /// refused before anything launches.
    private func open(_ name: String, mode: RunMode) async -> ActionResult {
        if let app = await env.opener.bundleID(for: name), env.neverLook.refuses(bundleID: app) {
            return .failure(.denied, detail: Self.neverLookDetail)
        }
        // Awaiting above may have let a stop in.
        if env.stop.isStopped { return .failure(.cancelled, detail: "stopped") }
        let t = env.clock.now()
        switch await env.opener.open(name, activate: mode == .takeover) {
        case .opened(let bundleID):
            if let bundleID, env.neverLook.refuses(bundleID: bundleID) {
                return .failure(.denied, detail: Self.neverLookDetail + "; it opened but will not be operated")
            }
            return ActionResult(ok: true, detail: "opened \(bundleID ?? "app")", via: .launch, postedAt: t)
        case .notFound: return .failure(.notFound, detail: "no app or folder by that name")
        case .failed: return .failure(.eventFailed, detail: "it did not open")
        case .unsupported: return .failure(.denied, detail: "the link rules refuse this link")
        }
    }
}
