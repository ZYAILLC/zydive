import AppCore
import Foundation

/// Hosting support for Antigravity's command-line tool (`agy`).
///
/// **Unverified**: no real agy was available while this was built. The
/// command line, the `stream-json` events, `--settings` and the MCP
/// configuration follow the published CLI reference and were checked
/// against a test double only. Whether agy's model sees MCP images, whether
/// `--settings` permissions apply, and whether a workspace's MCP
/// configuration must be trusted first are open.
public enum AgySupport {
    public static let verified = false
}

/// Why an agy run could not start or did not finish.
public enum AgyFailure: Error, Hashable, Sendable {
    /// No `agy` was found.
    case notInstalled
    /// `agy login --status` says the user is not signed in.
    case signedOut
    /// `agy login --status` did not answer.
    case loginUnknown
    /// The run's files could not be written.
    case workspace
    /// The MCP server could not take the run.
    case access
    /// agy could not be started (`posix_spawn` error).
    case launch(Int32)
    /// agy ended without a result (exit status, or nil when unknown).
    case exited(Int32?)
    /// agy reported a result other than success.
    case agentError
    /// A tool that is not this app's really ran; the run was ended.
    case foreignTool(String)
}

/// How a run ended. Only `completed` counts as done: agy reported success
/// and the agent called `zydive_done`.
public enum AgyOutcome: Hashable, Sendable {
    case completed
    /// agy reported success, but the agent never called `zydive_done`.
    case unconfirmed
    case failed(AgyFailure)
    /// Stopped by the user (Stop, the stop switch).
    case stopped
}

/// One call agy made to this app's tools.
public struct AgyToolCall: Hashable, Sendable {
    /// `zydive_look`, `zydive_act`, …
    public let tool: String
    /// `DONE` once finished.
    public let state: String
    public let failed: Bool
    public let seconds: Double?
}

/// Everything about a finished run.
public struct AgyReport: Hashable, Sendable {
    public let outcome: AgyOutcome
    /// agy's final reply. The model's words: show as unverified text.
    public let answer: String
    public let calls: [AgyToolCall]
    /// Tools agy offered its model that are not this app's (a user's own
    /// global MCP servers, for example). Denied by the run's permissions.
    public let exposedOtherTools: [String]
    /// Tools that are not this app's that the agent tried and agy refused.
    public let refusedOtherTools: [String]
    public let model: String?
    public let exitStatus: Int32?
    /// Processes of the run still alive after it ended (none, normally).
    public let leftovers: [pid_t]
}

/// What the island shows while a run goes on.
public enum AgyRunEvent: Hashable, Sendable {
    /// agy is up: its model, and tools it offers that are not this app's.
    case ready(model: String?, otherTools: [String])
    /// A call to one of this app's tools started or ended.
    case tool(AgyToolCall)
    /// A step took longer than `Options.slowStep`; mark agy as slow.
    case slow(tool: String, seconds: Double)
    /// A piece of agy's answer.
    case text(String)
    /// Nothing came from agy for this many seconds; offer Stop.
    case quiet(seconds: Double)
    /// The agent tried a tool that is not this app's and agy refused it.
    case refusedOtherTool(String)
    case finished(AgyReport)
}

/// Lets an agy run reach the MCP server for as long as it lasts. `MCPHost`
/// is the app's.
public protocol AgyAccess: Sendable {
    func openHosted(label: String, imagesShown: Bool) async throws -> HostedAccess.Ticket
    func bindHosted(_ id: String, root: pid_t) async
    func closeHosted(_ id: String) async
}

extension MCPHost: AgyAccess {
    public func bindHosted(_ id: String, root: pid_t) async {
        hosted.bind(id, root: root)
    }
}

/// Starts agy runs: one process per task, in a private workspace, with this
/// app's MCP server added for that run only, so everything agy does on the
/// screen goes through the server and asks the user. agy decides every
/// step; the app's task engine takes no part.
public struct AgyHost: Sendable {
    public struct Options: Sendable {
        /// The app's data folder (`Brand.dataDirectory()`).
        public var dataDirectory: URL
        public var helper: AgyHelper
        /// `--model`; nil for agy's default.
        public var model: String?
        /// `--print-timeout`.
        public var printTimeout: String
        /// Seconds agy waits for one tool call (the user may take a while
        /// to allow an action).
        public var toolTimeout: Int
        /// False for text-only mode: looks give agy no image.
        public var imagesShown: Bool
        /// Seconds without any event before the island offers Stop.
        public var quietAfter: Double
        /// A tool step slower than this many seconds is reported.
        public var slowStep: Double
        /// Seconds between SIGINT, SIGTERM and SIGKILL when stopping.
        public var stopGrace: Double
        /// Seconds agy gets to end by itself after its result.
        public var exitWait: Double
        /// agy's environment. This app's own variables (`ZYDIVE_…`) are
        /// left out.
        public var environment: [String: String]
        /// The name the island shows for the actions.
        public var label: String
        /// Trust the private workspace in the run's settings (for this run
        /// only), in case agy ignores the MCP configuration of a folder it
        /// does not trust. Off until verified with a real agy.
        public var trustWorkspace: Bool

        public init(
            dataDirectory: URL = Brand.dataDirectory(), helper: AgyHelper, model: String? = nil,
            printTimeout: String = "10m", toolTimeout: Int = 900, imagesShown: Bool = true, quietAfter: Double = 60,
            slowStep: Double = 8, stopGrace: Double = 2, exitWait: Double = 15,
            environment: [String: String] = ProcessInfo.processInfo.environment, label: String = "Antigravity",
            trustWorkspace: Bool = false
        ) {
            self.dataDirectory = dataDirectory
            self.helper = helper
            self.model = model
            self.printTimeout = printTimeout
            self.toolTimeout = toolTimeout
            self.imagesShown = imagesShown
            self.quietAfter = quietAfter
            self.slowStep = slowStep
            self.stopGrace = stopGrace
            self.exitWait = exitWait
            self.environment = environment
            self.label = label
            self.trustWorkspace = trustWorkspace
        }
    }

    public let options: Options
    let access: any AgyAccess
    let clock: any SessionClock
    let log: (any EngineLog)?

    public init(
        options: Options, access: any AgyAccess, clock: any SessionClock = SystemSessionClock(),
        log: (any EngineLog)? = nil
    ) {
        self.options = options
        self.access = access
        self.clock = clock
        self.log = log
    }

    /// agy's environment: the options' environment without this app's own
    /// variables.
    var environment: [String: String] {
        let own = Brand.slug.uppercased() + "_"
        return options.environment.filter { !$0.key.hasPrefix(own) }
    }

    /// Finds agy and checks that the user is signed in.
    public func prepare(_ locator: AgyLocator) async -> Result<String, AgyFailure> {
        guard let agy = await locator.locate() else { return .failure(.notInstalled) }
        switch await AgyLocator.loginStatus(agy: agy, environment: environment) {
        case .signedIn: return .success(agy)
        case .signedOut: return .failure(.signedOut)
        case .unknown: return .failure(.loginUnknown)
        }
    }

    /// Starts agy at `agy` on `task`. The run ends by itself after agy's
    /// result, or with `AgyRun.stop()`.
    public func start(agy: String, task: String) async throws(AgyFailure) -> AgyRun {
        let workspace = AgyWorkspace(dataDirectory: options.dataDirectory)
        let server: String
        do {
            server = try workspace.serverName()
        } catch {
            throw .workspace
        }
        let ticket: HostedAccess.Ticket
        do {
            ticket = try await access.openHosted(label: options.label, imagesShown: options.imagesShown)
        } catch {
            throw .access
        }
        let settings: String
        do {
            try workspace.write(
                server: server, helper: options.helper, reference: ticket.reference, toolTimeout: options.toolTimeout,
                imagesShown: options.imagesShown)
            let trusted = options.trustWorkspace ? workspace.directory.path(percentEncoded: false) : nil
            settings = String(
                decoding: try AgyLaunch.encode(AgyLaunch.settings(server: server, trusted: trusted)), as: UTF8.self)
        } catch {
            workspace.removeRunFiles()
            await access.closeHosted(ticket.id)
            throw .workspace
        }
        let spec = ChildProcess.Spec(
            executable: agy,
            arguments: AgyLaunch.arguments(settings: settings, model: options.model, printTimeout: options.printTimeout),
            environment: environment, directory: workspace.directory.path(percentEncoded: false))
        let child: ChildProcess
        do {
            child = try ChildProcess.spawn(spec)
        } catch {
            workspace.removeRunFiles()
            await access.closeHosted(ticket.id)
            switch error {
            case .spawn(let e), .pipe(let e): throw .launch(e)
            }
        }
        await access.bindHosted(ticket.id, root: child.pid)
        await log?.event("agy_started", ["pid": String(child.pid)])
        let run = AgyRun(
            child: child, ticket: ticket, names: AgyToolNames(server: server), workspace: workspace, host: self)
        await run.begin(task: task)
        return run
    }
}
