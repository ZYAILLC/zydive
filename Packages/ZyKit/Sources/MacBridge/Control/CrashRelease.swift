// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation
import Synchronization

/// Lets go of held keys and buttons when the process ends: on a normal exit
/// and on SIGINT, SIGTERM and SIGHUP. A crash or `kill -9` cannot be caught;
/// `StrayModifiers` cleans up after those on the next launch.
///
/// Signals are taken with dispatch sources, not raw signal handlers, so the
/// release runs as ordinary code. After it, the signal's default action is
/// restored and the signal raised again, so the process still ends the way
/// the sender meant.
public final class CrashRelease: Sendable {
    public static let defaultSignals: [Int32] = [SIGINT, SIGTERM, SIGHUP]

    private let signals: [Int32]
    private let release: @Sendable () -> Void
    private let terminate: @Sendable (Int32) -> Void
    private let sources = Mutex<[any DispatchSourceSignal]>([])
    private let queue = DispatchQueue(label: "crash-release", qos: .userInteractive)

    /// - Parameters:
    ///   - release: lets go of everything; must finish before it returns.
    ///   - terminate: ends the process for a signal (tests pass a recorder).
    public init(
        signals: [Int32] = CrashRelease.defaultSignals, release: @escaping @Sendable () -> Void,
        terminate: @escaping @Sendable (Int32) -> Void = CrashRelease.endProcess
    ) {
        self.signals = signals
        self.release = release
        self.terminate = terminate
    }

    /// Default action for `sig`, then raise it again.
    public static let endProcess: @Sendable (Int32) -> Void = { sig in
        signal(sig, SIG_DFL)
        raise(sig)
    }

    /// Takes the signals and, with `atExit`, registers the exit hook.
    public func install(atExit: Bool = true) {
        let made = signals.map { sig -> any DispatchSourceSignal in
            signal(sig, SIG_IGN)  // the dispatch source receives it instead
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler { [release, terminate] in
                release()
                terminate(sig)
            }
            source.resume()
            return source
        }
        sources.withLock { $0 += made }
        if atExit { ExitHook.add(release) }
    }

    /// Gives the signals back to their default action (tests, shutdown).
    public func uninstall() {
        let old = sources.withLock { s -> [any DispatchSourceSignal] in
            defer { s.removeAll() }
            return s
        }
        for s in old { s.cancel() }
        for sig in signals { signal(sig, SIG_DFL) }
    }

    /// Wraps an async release (an actor's `releaseAll`) so it finishes, or
    /// gives up after `timeout` seconds, before the process ends.
    public static func blocking(timeout: Double = 0.5, _ op: @escaping @Sendable () async -> Void)
        -> @Sendable () -> Void
    {
        {
            let done = DispatchSemaphore(value: 0)
            Task.detached(priority: .userInitiated) {
                await op()
                done.signal()
            }
            _ = done.wait(timeout: .now() + timeout)
        }
    }
}

/// `atexit` hooks; `atexit` takes a C function, so they are kept here.
enum ExitHook {
    private static let hooks = Mutex<[@Sendable () -> Void]>([])
    private static let installed = Atomic<Bool>(false)

    static func add(_ hook: @escaping @Sendable () -> Void) {
        hooks.withLock { $0.append(hook) }
        if !installed.exchange(true, ordering: .sequentiallyConsistent) {
            atexit { ExitHook.runAll() }
        }
    }

    static func runAll() {
        let all = hooks.withLock { h -> [@Sendable () -> Void] in
            defer { h.removeAll() }
            return h
        }
        for hook in all { hook() }
    }
}
