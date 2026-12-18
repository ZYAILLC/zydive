import Foundation

/// A token from the sign-in server (access, refresh or ID token).
///
/// It prints, interpolates and mirrors as `<token>`, so a record or an
/// error that holds one can never put it in a log or a message. Only the
/// session reads `raw`, to put a token into a form body or to hand the
/// access token to the provider transport as a `Secret`; a source check in
/// the tests keeps it that way.
public struct TokenValue: Hashable, Sendable, Codable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    let raw: String

    init(_ raw: String) {
        self.raw = raw
    }

    public init(from decoder: any Decoder) throws {
        raw = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }

    public var description: String { "<token>" }
    public var debugDescription: String { "<token>" }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// Which signed-in account a record belongs to: the issued client id and
/// the validated subject. Email is not an identity (two registrations can
/// share one).
public struct ChatGPTAccountKey: Hashable, Sendable, Codable, CustomStringConvertible {
    public let clientID: String
    public let subject: String

    public init(clientID: String, subject: String) {
        self.clientID = clientID
        self.subject = subject
    }

    /// The keychain account name of the record.
    var itemName: String { "account:\(clientID):\(subject)" }

    public var description: String { "\(clientID)/\(subject)" }
}

/// Why a record holds no tokens.
public enum ChatGPTEnded: String, Hashable, Sendable, Codable {
    /// The user signed out.
    case signedOut = "signed_out"
    /// The sign-in server refused the refresh token: sign in again.
    case refreshRejected = "refresh_rejected"
}

/// The saved sign-in of one account, kept whole in one keychain item and
/// replaced whole after every login and refresh.
public struct ChatGPTRecord: Hashable, Sendable, Codable {
    public var email: String?
    /// The sign-in server this record came from (`ChatGPTEndpoints.issuerString`).
    public var issuer: String
    /// The model API the tokens are for. A record is used only when both
    /// addresses match the endpoints in use: tokens never go to another host.
    public var apiBase: String
    public var subject: String
    public var clientID: String
    public var hostID: String
    public var idToken: TokenValue?
    public var accessToken: TokenValue?
    public var refreshToken: TokenValue?
    public var tokenType: String?
    public var expiresIn: Int?
    public var scopes: [String]
    /// When the tokens were received; the access token expires `expiresIn` later.
    public var savedAt: Date
    /// From the token response: refreshing before it may be refused.
    public var earliestRefreshAt: Date?
    public var planUsageEnabled: Bool
    public var ended: ChatGPTEnded?

    enum CodingKeys: String, CodingKey {
        case email, issuer, apiBase = "api_base", subject, clientID = "client_id", hostID = "ext_agent_host_id",
            idToken = "id_token", accessToken = "access_token", refreshToken = "refresh_token",
            tokenType = "token_type", expiresIn = "expires_in", scopes, savedAt = "saved_at",
            earliestRefreshAt = "earliest_refresh_at", planUsageEnabled = "plan_usage_enabled", ended
    }

    public var key: ChatGPTAccountKey { ChatGPTAccountKey(clientID: clientID, subject: subject) }

    /// True while the record holds an access and a refresh token.
    public var hasTokens: Bool { accessToken != nil && refreshToken != nil }

    /// When the access token stops working.
    public var expiresAt: Date? { expiresIn.map { savedAt.addingTimeInterval(TimeInterval($0)) } }

    /// Without the access and refresh tokens; the registration, identity and
    /// host id stay so the user can sign in again. The ID token stays only
    /// when `keepIDToken` (a later sign-in sends it as `id_token_hint`;
    /// after signing out it is dropped).
    func clearingTokens(_ reason: ChatGPTEnded, keepIDToken: Bool, at date: Date) -> ChatGPTRecord {
        var r = self
        if !keepIDToken { r.idToken = nil }
        r.accessToken = nil
        r.refreshToken = nil
        r.tokenType = nil
        r.expiresIn = nil
        r.earliestRefreshAt = nil
        r.planUsageEnabled = false
        r.ended = reason
        r.savedAt = date
        return r
    }

    public var summary: ChatGPTAccountSummary {
        ChatGPTAccountSummary(key: key, email: email, planUsageEnabled: planUsageEnabled && hasTokens)
    }
}

/// What the interface may show about an account.
public struct ChatGPTAccountSummary: Hashable, Sendable {
    public let key: ChatGPTAccountKey
    public let email: String?
    public let planUsageEnabled: Bool
}

/// The sign-in state, for the onboarding and settings pages.
public enum ChatGPTStatus: Hashable, Sendable {
    /// No account, or the remembered one signed out.
    case signedOut(remembered: ChatGPTAccountSummary?)
    /// A browser sign-in is waiting for its callback.
    case signingIn
    /// Signed in, and requests may use the ChatGPT plan.
    case ready(ChatGPTAccountSummary)
    /// Signed in, but the plan-usage scope was not granted: offer to enable
    /// it (sign in again with consent) or to use an API key instead.
    case planUsageNotEnabled(ChatGPTAccountSummary)
    /// The sign-in server refused the saved tokens: sign in again.
    case signInRequired(ChatGPTAccountSummary)
}
