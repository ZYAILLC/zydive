import AppCore
import Foundation

/// The MCP service other AI tools reach through the `zydive-mcp` helper.
///
/// - Off by default: nothing listens until `setEnabled(true)` (the user's
///   "Other AI tools" setting). Turning it off stops listening, ends every
///   connection and every call in flight.
/// - Local only: a Unix domain socket in the data folder's `run/` (folder
///   0700, socket 0600, both owned by the user), no network port. Each
///   connection's peer must run as the same user (`PeerPolicy`), checked
///   with the kernel's peer credentials before a byte is read.
/// - Each connection presents an access token (`AccessTokens`) in its first
///   line; revoking the token refuses it at once and ends its connections.
/// - The stop switch (Esc twice, the Stop button) ends every call in flight.
public actor MCPHost {
    /// `<data folder>/run/agent.sock`.
    public static func defaultSocketURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        Brand.dataDirectory(home: home).appending(path: "run/agent.sock", directoryHint: .notDirectory)
    }

    public nonisolated let socketURL: URL
    public nonisolated let tokens: AccessTokens
    private let computer: ComputerBridge
    private let policy: PeerPolicy
    private let credentials: @Sendable (Int32) -> PeerCredentials?
    private let log: (any EngineLog)?
    private let flag = EnabledFlag()
    private var listener: SocketListener?
    private var connections: [UUID: (connection: SocketConnection, session: MCPSession)] = [:]
    private var stopToken: StopSwitch.Token?

    /// - Parameters:
    ///   - credentials: reads the peer of an accepted socket; tests pass a
    ///     fake to play a process of another user.
    public init(
        socketURL: URL = MCPHost.defaultSocketURL(), tokens: AccessTokens, computer: ComputerBridge,
        policy: PeerPolicy = PeerPolicy(), credentials: @escaping @Sendable (Int32) -> PeerCredentials? = PeerCredentials.of,
        log: (any EngineLog)? = nil
    ) {
        self.socketURL = socketURL
        self.tokens = tokens
        self.computer = computer
        self.policy = policy
        self.credentials = credentials
        self.log = log
    }

    public nonisolated var isEnabled: Bool { flag.value }
    public var isListening: Bool { listener?.isRunning ?? false }
    public var connectionCount: Int { connections.count }

    /// The tools connected with a valid token now.
    public func clients() async -> [MCPClient] {
        var out: [MCPClient] = []
        for c in connections.values { if let client = await c.session.client { out.append(client) } }
        return out
    }

    /// Turns the service on (listens) or off (stops listening, ends every
    /// connection and call). Throws when the socket cannot be set up; the
    /// service then stays off.
    public func setEnabled(_ on: Bool) async throws {
        if on {
            guard listener == nil else {
                flag.set(true)
                return
            }
            try SecureFiles.prepareDirectory(socketURL.deletingLastPathComponent())
            let l = SocketListener(path: socketURL.path(percentEncoded: false)) { [weak self] fd in
                guard let self else {
                    close(fd)
                    return
                }
                Task { await self.accepted(fd) }
            }
            try l.start()
            listener = l
            flag.set(true)
            await log?.event("mcp_listening", [:])
        } else {
            flag.set(false)
            listener?.stop()
            listener = nil
            await endAll(MCPSession.disabledMessage)
            await log?.event("mcp_stopped", [:])
        }
    }

    /// Revokes a token: it is refused from now on, and its connections end
    /// (their calls in flight end with an error).
    public func revoke(tokenID: String) async throws {
        try await tokens.revoke(id: tokenID)
        var ended = false
        for (id, c) in connections {
            guard await c.session.client?.tokenID == tokenID else { continue }
            await c.session.cancelCalls("The access token was revoked.")
            c.connection.close()
            connections[id] = nil
            ended = true
        }
        if ended, connections.isEmpty { await computer.coolDown() }
    }

    /// Lets the stop switch end every call in flight. Call once.
    public func attach(_ stopSwitch: StopSwitch) {
        guard stopToken == nil else { return }
        stopToken = stopSwitch.register(.cancelConfirmations) { [weak self] in
            await self?.cancelAllCalls(MCPSession.stoppedMessage)
        }
    }

    /// Ends every call in flight with `why`; connections stay.
    public func cancelAllCalls(_ why: String) async {
        for c in connections.values { await c.session.cancelCalls(why) }
    }

    private func endAll(_ why: String) async {
        let all = connections
        connections = [:]
        for c in all.values {
            await c.session.cancelCalls(why)
            c.connection.close()
        }
        if !all.isEmpty { await computer.coolDown() }
    }

    // MARK: connections

    private func accepted(_ fd: Int32) async {
        let peer = credentials(fd)
        guard flag.value, policy.allows(peer) else {
            close(fd)
            await log?.event("mcp_peer_refused", ["reason": flag.value ? "other_user" : "disabled"])
            return
        }
        let connection = SocketConnection(fd: fd)
        let enabled = flag
        let session = MCPSession(
            tokens: tokens, computer: computer, isEnabled: { enabled.value }, log: log,
            send: { connection.send($0) })
        connections[session.id] = (connection, session)
        Task { [weak self] in
            for await line in connection.lines { await session.receive(line) }
            await session.connectionClosed()
            connection.close()
            await self?.ended(session.id)
        }
    }

    private func ended(_ id: UUID) async {
        guard connections.removeValue(forKey: id) != nil else { return }
        if connections.isEmpty { await computer.coolDown() }
    }
}

/// The on/off state, readable from any thread without waiting for the host.
final class EnabledFlag: @unchecked Sendable {
    // @unchecked: `on` is behind `lock`.
    private let lock = NSLock()
    private var on = false

    var value: Bool { lock.withLock { on } }
    func set(_ v: Bool) { lock.withLock { on = v } }
}
