import Foundation
import Synchronization

/// At most one agy run at a time: all runs share the one private workspace
/// (its MCP configuration), so a second agy would overwrite the first one's
/// configuration and lose track of it.
///
/// A request that comes while a run is being prepared or runs joins it: its
/// words go to that run as more to do (once it runs), and no second process
/// starts. The slot is taken before the first suspension of `begin`, so two
/// requests that come at the same moment cannot both start one.
///
/// Quitting the app (`endForQuit`) ends the run in its last moments and
/// closes the slot: a run whose start was still under way is stopped as
/// soon as it exists.
public actor AgyRunSlot {
    public enum Begin: Sendable {
        /// This request started the run.
        case started(AgyRun)
        /// A run was starting or running: the request went to it.
        case joined
        /// The run could not start.
        case failed(AgyFailure)
        /// The app is quitting: nothing starts.
        case closed
    }

    private enum Phase {
        case idle
        /// Being prepared and started; words of requests that joined.
        case starting(pending: [String], stop: Bool)
        case running(AgyRun)
    }

    private var phase = Phase.idle
    /// The running run and whether the slot is closed, for the quit, which
    /// cannot wait for this actor.
    private let shared = Mutex<(run: AgyRun?, closed: Bool)>((nil, false))

    public init() {}

    /// True while a run is being started or runs.
    public var isBusy: Bool {
        if case .idle = phase { return false }
        return true
    }

    /// The running run, if any.
    public var current: AgyRun? {
        if case .running(let run) = phase { return run }
        return nil
    }

    /// Starts a run of `task` with `start`, unless one is starting or
    /// running: then `task` goes to that run instead and the result is
    /// `.joined`.
    public func begin(_ task: String, start: @Sendable (String) async -> Result<AgyRun, AgyFailure>) async -> Begin {
        while true {
            if shared.withLock({ $0.closed }) { return .closed }
            switch phase {
            case .starting(var pending, let stop):
                pending.append(task)
                phase = .starting(pending: pending, stop: stop)
                return .joined
            case .running(let run):
                if await run.add(task) { return .joined }
                // It is ending: wait for it, then start anew.
                _ = await run.finalReport()
                ended(run)
                continue
            case .idle:
                break
            }
            break
        }
        // Taken before the first suspension: a request that comes now joins.
        phase = .starting(pending: [], stop: false)
        let result = await start(task)
        guard case .starting(let pending, let stop) = phase else { return .failed(.launch(0)) }
        switch result {
        case .failure(let f):
            phase = .idle
            return .failed(f)
        case .success(let run):
            let closed = shared.withLock { s -> Bool in
                if !s.closed { s.run = run }
                return s.closed
            }
            if closed {
                phase = .idle
                _ = run.endForQuitLater()
                return .closed
            }
            phase = .running(run)
            if stop {
                _ = await run.stop()
                ended(run)
                return .started(run)
            }
            for text in pending { await run.add(text) }
            Task { [weak self] in
                _ = await run.finalReport()
                await self?.ended(run)
            }
            return .started(run)
        }
    }

    /// More words for the run; false when none is starting or running.
    public func add(_ text: String) async -> Bool {
        switch phase {
        case .idle:
            return false
        case .starting(var pending, let stop):
            pending.append(text)
            phase = .starting(pending: pending, stop: stop)
            return true
        case .running(let run):
            return await run.add(text)
        }
    }

    /// Stops the run; one still starting is stopped as soon as it runs.
    public func stop() async {
        switch phase {
        case .idle:
            return
        case .starting(let pending, _):
            phase = .starting(pending: pending, stop: true)
        case .running(let run):
            _ = await run.stop()
            ended(run)
        }
    }

    private func ended(_ run: AgyRun) {
        if case .running(let r) = phase, r === run { phase = .idle }
        shared.withLock { s in
            if s.run === run { s.run = nil }
        }
    }

    /// For quitting the app, from its last moments (blocks the calling
    /// thread, never call it from an actor or a task): closes the slot and
    /// ends the running run with `AgyRun.endForQuit`. Returns the pids still
    /// running after that (none, normally).
    @discardableResult
    public nonisolated func endForQuit(grace: Double = AgyRun.quitGrace, limit: Double = AgyRun.quitLimit) -> [pid_t] {
        let run = shared.withLock { s -> AgyRun? in
            s.closed = true
            return s.run
        }
        return run?.endForQuit(grace: grace, limit: limit) ?? []
    }
}

extension AgyRun {
    /// A run that started after the app began to quit: ended in the
    /// background, at once.
    nonisolated func endForQuitLater() -> Task<Void, Never> {
        Task.detached { _ = await self.stop(grace: AgyRun.quitGrace) }
    }
}
