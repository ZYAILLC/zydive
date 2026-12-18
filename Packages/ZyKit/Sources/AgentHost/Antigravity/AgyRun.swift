import AppCore
import Foundation

/// One agy run: one process, one task (plus follow-ups on its standard
/// input), until agy's result or a stop.
///
/// - Done means agy reported `SUCCESS` and the agent called `zydive_done`.
/// - A tool that is not this app's and really ran (agy reports it finished
///   with output) ends the run at once: the run's permissions should have
///   refused it.
/// - Stopping sends SIGINT, then SIGTERM, then SIGKILL, to agy, its
///   process group and everything it started; afterwards the admission is
///   closed (the helper's connection ends) and the run's MCP configuration
///   is removed.
public actor AgyRun {
    public nonisolated let events: AsyncStream<AgyRunEvent>
    private let continuation: AsyncStream<AgyRunEvent>.Continuation
    private let child: ChildProcess
    private let ticket: HostedAccess.Ticket
    private let names: AgyToolNames
    private let workspace: AgyWorkspace
    private let host: AgyHost

    private var lastEvent: Double
    private var quietNoticed = false
    private var doneCalled = false
    private var deltas = ""
    private var calls: [Int: AgyToolCall] = [:]
    private var callOrder: [Int] = []
    private var slowNoted: Set<Int> = []
    private var exposedOther: [String] = []
    private var refusedOther: [String] = []
    private var model: String?
    private var result: (status: String, response: String)?
    private var stopRequested = false
    private var foreign: String?
    private var ending = false
    private var report: AgyReport?
    private var waiters: [CheckedContinuation<AgyReport, Never>] = []
    private var tasks: [Task<Void, Never>] = []
    private var stopToken: StopSwitch.Token?
    private weak var stopSwitch: StopSwitch?

    init(child: ChildProcess, ticket: HostedAccess.Ticket, names: AgyToolNames, workspace: AgyWorkspace, host: AgyHost) {
        (events, continuation) = AsyncStream<AgyRunEvent>.makeStream(bufferingPolicy: .unbounded)
        self.child = child
        self.ticket = ticket
        self.names = names
        self.workspace = workspace
        self.host = host
        lastEvent = host.clock.now()
    }

    /// agy's process id (its process group id too).
    public nonisolated var pid: pid_t { child.pid }

    func begin(task: String) {
        let child = self.child
        // The run keeps itself alive until agy's output ends, so agy is
        // never left running without a reader.
        tasks.append(
            Task {
                for await line in child.output { await self.handle(line) }
                await self.outputEnded()
            })
        // Standard error holds agy's notices (refused permissions); it is
        // read so agy never blocks on it, and not kept.
        tasks.append(Task { for await _ in child.errors {} })
        tasks.append(Task { await self.watchQuiet() })
        tasks.append(
            Task {
                // Records what agy starts, so a process that leaves its
                // group is still ended with the run.
                while !child.hasExited, !Task.isCancelled {
                    child.observe()
                    try? await Task.sleep(for: .milliseconds(250))
                }
            })
        if let line = try? AgyLaunch.userEvent(task) { child.write(line) }
    }

    /// Ends the run when the user trips the stop switch.
    public func attach(_ stopSwitch: StopSwitch) {
        guard stopToken == nil, report == nil else { return }
        self.stopSwitch = stopSwitch
        stopToken = stopSwitch.register(.stopAgents) { [weak self] in _ = await self?.stop() }
    }

    /// Sends a follow-up request; false once the run is ending.
    @discardableResult
    public func add(_ text: String) -> Bool {
        guard !ending, let line = try? AgyLaunch.userEvent(text) else { return false }
        return child.write(line)
    }

    /// Stops the run (see the type's notes) and returns its report.
    /// - Parameter grace: seconds between SIGINT, SIGTERM and SIGKILL;
    ///   nil for the host's `stopGrace`.
    public func stop(grace: Double? = nil) async -> AgyReport {
        let grace = grace ?? host.options.stopGrace
        if let report { return report }
        stopRequested = true
        if ending {
            // Already ending by itself: make it quick.
            _ = await child.stop(grace: grace)
            return await finalReport()
        }
        ending = true
        let leftovers = await child.stop(grace: grace)
        return await conclude(leftovers: leftovers)
    }

    /// Seconds between signals when the app quits.
    public static let quitGrace = 0.5
    /// Longest the app's quit waits for the run to end before it ends what
    /// is left with SIGKILL itself.
    public static let quitLimit = 3.5

    /// Ends the run because the app quits, blocking the calling thread
    /// (the app's last moments; never call it from an actor or a task):
    /// SIGINT, SIGTERM and SIGKILL with `grace` seconds between them, the
    /// admission closed and the run's files removed, all within `limit`
    /// seconds. Whatever of agy or what it started still runs after that
    /// gets SIGKILL from this thread, so nothing outlives the app (agy runs
    /// in a process group of its own and does not end with it). Returns the
    /// pids still running after that (none, normally).
    @discardableResult
    public nonisolated func endForQuit(grace: Double = AgyRun.quitGrace, limit: Double = AgyRun.quitLimit) -> [pid_t] {
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            _ = await self.stop(grace: grace)
            done.signal()
        }
        if done.wait(timeout: .now() + max(0, limit)) == .success, child.living().isEmpty { return [] }
        child.signalAll(SIGKILL)
        let end = DispatchTime.now().uptimeNanoseconds + 1_000_000_000
        var left = child.living()
        while !left.isEmpty, DispatchTime.now().uptimeNanoseconds < end {
            usleep(10_000)
            left = child.living()
        }
        return left.map(\.pid).sorted()
    }

    /// The report, once the run ended.
    public func finalReport() async -> AgyReport {
        if let report { return report }
        return await withCheckedContinuation { waiters.append($0) }
    }

    // MARK: events

    private func handle(_ line: Data) async {
        guard report == nil else { return }
        lastEvent = host.clock.now()
        quietNoticed = false
        switch AgyEvent.parse(line) {
        case .initialized(let tools, let model, _):
            self.model = model
            exposedOther = tools.filter { names.ours($0) == nil }
            emit(.ready(model: model, otherTools: exposedOther))
        case .step(let step):
            await handle(step)
        case .result(let status, let response, _):
            result = (status, response)
            // One task per run: the session ends with its result.
            child.closeInput()
        case .other, .unreadable:
            break
        }
    }

    private func handle(_ step: AgyStep) async {
        switch step.kind {
        case .response:
            if let delta = step.textDelta, !delta.isEmpty {
                deltas += delta
                emit(.text(delta))
            }
        case .other:
            break
        case .tool:
            guard let tool = names.ours(step) else { return await other(step) }
            let call = AgyToolCall(tool: tool, state: step.state, failed: step.failed, seconds: step.durationSeconds)
            if let index = step.index {
                if calls[index] == nil { callOrder.append(index) }
                calls[index] = call
                if let s = step.durationSeconds, s > host.options.slowStep, slowNoted.insert(index).inserted {
                    emit(.slow(tool: tool, seconds: s))
                }
            }
            if step.isDone, !step.failed, tool == MCPTools.done { doneCalled = true }
            emit(.tool(call))
        }
    }

    /// A tool that is not this app's.
    private func other(_ step: AgyStep) async {
        let name = step.toolName ?? "?"
        if step.isDone, !step.failed, step.hasOutput {
            await host.log?.event("agy_other_tool_ran", ["tool": name])
            foreign = name
            guard !ending else { return }
            ending = true
            let leftovers = await child.stop(grace: host.options.stopGrace)
            _ = await conclude(leftovers: leftovers)
        } else if step.failed, !refusedOther.contains(name) {
            refusedOther.append(name)
            emit(.refusedOtherTool(name))
        }
    }

    private func outputEnded() async {
        guard !ending else { return }
        ending = true
        child.closeInput()
        let leftovers = await child.finish(wait: host.options.exitWait, grace: host.options.stopGrace)
        _ = await conclude(leftovers: leftovers)
    }

    private func watchQuiet() async {
        let clock = host.clock
        let limit = host.options.quietAfter
        while !Task.isCancelled, report == nil {
            let wait = lastEvent + limit - clock.now()
            if wait > 0 {
                do { try await clock.sleep(seconds: wait) } catch { return }
                continue
            }
            if !quietNoticed, !ending {
                quietNoticed = true
                emit(.quiet(seconds: clock.now() - lastEvent))
            }
            do { try await clock.sleep(seconds: limit) } catch { return }
        }
    }

    // MARK: the end

    private func conclude(leftovers: [pid_t]) async -> AgyReport {
        if let report { return report }
        let outcome: AgyOutcome
        if let foreign {
            outcome = .failed(.foreignTool(foreign))
        } else if stopRequested {
            outcome = .stopped
        } else if let result {
            outcome = result.status == "SUCCESS" ? (doneCalled ? .completed : .unconfirmed) : .failed(.agentError)
        } else {
            outcome = .failed(.exited(child.exitStatus))
        }
        let answer = result.map { $0.response.isEmpty ? deltas : $0.response } ?? deltas
        let done = AgyReport(
            outcome: outcome, answer: answer, calls: callOrder.compactMap { calls[$0] }, exposedOtherTools: exposedOther,
            refusedOtherTools: refusedOther, model: model, exitStatus: child.exitStatus, leftovers: leftovers)
        report = done
        await host.access.closeHosted(ticket.id)
        workspace.removeRunFiles()
        if let stopToken { stopSwitch?.remove(stopToken) }
        stopToken = nil
        for t in tasks { t.cancel() }
        tasks = []
        await host.log?.event(
            "agy_finished", ["outcome": Self.code(outcome), "leftovers": String(leftovers.count)])
        emit(.finished(done))
        continuation.finish()
        let waiting = waiters
        waiters = []
        for w in waiting { w.resume(returning: done) }
        return done
    }

    private func emit(_ event: AgyRunEvent) {
        continuation.yield(event)
    }

    static func code(_ outcome: AgyOutcome) -> String {
        switch outcome {
        case .completed: "completed"
        case .unconfirmed: "unconfirmed"
        case .stopped: "stopped"
        case .failed(let f):
            switch f {
            case .notInstalled: "not_installed"
            case .signedOut: "signed_out"
            case .loginUnknown: "login_unknown"
            case .workspace: "workspace"
            case .access: "access"
            case .launch: "launch"
            case .exited: "exited"
            case .agentError: "agent_error"
            case .foreignTool: "other_tool"
            }
        }
    }
}
