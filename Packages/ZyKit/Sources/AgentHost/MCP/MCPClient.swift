import AppCore
import Foundation

/// One connected AI tool, as the island names it.
public struct MCPClient: Hashable, Sendable {
    /// Identifies the connection.
    public let connection: UUID
    /// The access token it presented.
    public let tokenID: String
    /// The token's name, given by the user in Settings. This is what the
    /// island shows as the tool that operates.
    public let label: String
    /// What the tool says it is (`clientInfo.name`). Untrusted: for logs
    /// and as secondary text only, never for a decision.
    public let reportedName: String?
    /// Where its lines come from: `.externalTool(name: label)` for a tool
    /// with an access token, `.agy` for Antigravity hosted by this app
    /// (`tokenID` is then the id of its one-time admission). Lines from
    /// either are never the user's own words: the safety gate always asks
    /// for them as if "Ask me first" were on.
    public let origin: RequestOrigin
    /// False in text-only mode: looks return the element table, no image.
    public let imagesShown: Bool

    public init(
        connection: UUID, tokenID: String, label: String, reportedName: String? = nil, origin: RequestOrigin? = nil,
        imagesShown: Bool = true
    ) {
        self.connection = connection
        self.tokenID = tokenID
        self.label = label
        self.reportedName = reportedName
        self.origin = origin ?? .externalTool(name: label)
        self.imagesShown = imagesShown
    }

    /// A process this app started itself (agy), admitted for one run.
    public var isHosted: Bool { origin == .agy }

    func reporting(_ name: String?) -> MCPClient {
        MCPClient(
            connection: connection, tokenID: tokenID, label: label, reportedName: name, origin: origin,
            imagesShown: imagesShown)
    }
}

/// What the island learns about other AI tools. The app shows `engine`
/// events the way it shows a task's: confirmations and questions wait in
/// the island for the user's own answer.
public enum MCPEvent: Sendable {
    /// A tool connected with a valid token.
    case connected(MCPClient)
    /// The connection ended (closed, revoked, turned off).
    case disconnected(MCPClient)
    /// Something to show for this tool: `.confirm`, `.question`, `.say`,
    /// `.draw`, `.step`, `.state`.
    case engine(MCPClient, EngineEvent)
}
