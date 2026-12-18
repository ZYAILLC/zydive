import AppCore
import Foundation

/// A Sign in with ChatGPT failure: why, and what the user can do.
///
/// It keeps codes, the HTTP status, the offending parameter and the
/// request id (for support), never a token or the vendor's free text
/// beyond what `ProviderError` already scrubbed.
public struct ChatGPTError: Error, Hashable, Sendable, CustomStringConvertible {
    public enum Reason: String, Hashable, Sendable, CaseIterable {
        // Signing in.
        /// Another sign-in is already waiting for its callback.
        case loginInProgress = "login_in_progress"
        /// The user cancelled, or the app stopped the sign-in.
        case loginCancelled = "login_cancelled"
        /// No callback within the time allowed.
        case loginTimedOut = "login_timed_out"
        /// The loopback listener could not start or stopped.
        case listenerFailed = "listener_failed"
        /// The system browser could not be opened.
        case browserFailed = "browser_failed"
        /// The callback's `state` is not this attempt's: nothing is exchanged.
        case stateMismatch = "state_mismatch"
        /// The user declined (`access_denied`) or the server returned another OAuth error.
        case authorizationDenied = "authorization_denied"
        /// The callback's `iss` is missing (when the server promises it) or another issuer.
        case issuerMismatch = "issuer_mismatch"
        /// A first registration returned no issued client id.
        case registrationIncomplete = "registration_incomplete"
        /// The callback returned a client id other than the saved one.
        case clientIDMismatch = "client_id_mismatch"
        /// The callback carries no code.
        case missingCode = "missing_code"
        /// The discovery document is missing, malformed, for another issuer,
        /// or names an endpoint outside the issuer.
        case discoveryFailed = "discovery_failed"
        /// The token endpoint refused the code (`code` holds the OAuth error).
        case tokenExchangeFailed = "token_exchange_failed"
        /// The token response is not what the flow promises (no ID or refresh token, bad JSON).
        case badTokenResponse = "bad_token_response"
        /// The ID token failed validation (`code` holds the `IDTokenProblem`).
        case idTokenInvalid = "id_token_invalid"
        /// Signing in again to a saved account returned another identity.
        case accountMismatch = "account_mismatch"

        // The session.
        /// No account is signed in.
        case notSignedIn = "not_signed_in"
        /// The saved tokens were refused (terminal refresh error): sign in again.
        case signInRequired = "sign_in_required"
        /// Signed in without the plan-usage scope.
        case planUsageNotEnabled = "plan_usage_not_enabled"
        /// A forced refresh before `earliest_refresh_at` while the token still works.
        case refreshTooEarly = "refresh_too_early"
        /// Refreshing failed for a reason that may pass (network, server error); tokens kept.
        case refreshFailed = "refresh_failed"
        /// The sign-in server does not know the client (`invalid_client`): the
        /// registration is dropped and the next sign-in registers anew.
        case invalidClient = "invalid_client"
        /// The keychain refused a read or write.
        case keychain
        /// The sign-in server could not be reached.
        case network

        // Requests.
        /// `subscription_sharing_usage_limit_exceeded`: the plan's or this app's limit.
        case usageLimitReached = "usage_limit_reached"
        /// `subscription_sharing_usage_unavailable`: usage could not be checked.
        case usageUnavailable = "usage_unavailable"
        /// `subscription_sharing_user_unavailable`: account details temporarily unavailable.
        case userUnavailable = "user_unavailable"
        /// `subscription_sharing_user_not_eligible`: this account cannot use the plan here.
        case userNotEligible = "user_not_eligible"
        /// `subscription_sharing_unsupported_capability`: the request holds
        /// something this route does not take (`param`). A development error.
        case unsupportedCapability = "unsupported_capability"
        /// `subscription_sharing_invalid_user`: the subscriber could not be validated.
        case invalidUser = "invalid_user"
        /// `subscription_sharing_route_not_supported`: a development error.
        case routeNotSupported = "route_not_supported"
        /// `chatpass_v2_*`: the signed permission does not cover the request.
        case permissionNotAuthorized = "permission_not_authorized"
        /// Admission 401 before the stream: identity or permission not accepted.
        case admissionUnauthorized = "admission_unauthorized"
        /// Admission 403 before the stream: policy or region.
        case admissionForbidden = "admission_forbidden"
        /// Admission 503 before the stream: direct routing unavailable.
        case admissionUnavailable = "admission_unavailable"
    }

    /// What the interface offers next to the message.
    public enum Recovery: String, Hashable, Sendable {
        case none
        /// "Continue with ChatGPT" again.
        case signIn = "sign_in"
        /// Sign in again asking for plan usage, or use an API key.
        case enablePlanUsage = "enable_plan_usage"
        /// "Manage usage" (`ChatGPTEndpoints.manageUsageURL`).
        case manageUsage = "manage_usage"
        /// Try again later; the sign-in stays.
        case retryLater = "retry_later"
        /// Pick another model or service; signing in again will not help.
        case useAnotherService = "use_another_service"
    }

    public var reason: Reason
    /// A machine code with more detail (the OAuth error, the vendor's error
    /// code, the `IDTokenProblem`).
    public var code: String?
    public var status: Int?
    public var param: String?
    public var requestID: String?

    public init(_ reason: Reason, code: String? = nil, status: Int? = nil, param: String? = nil, requestID: String? = nil) {
        self.reason = reason
        self.code = code.map { SecretScrubber.scrub($0, limit: 80) }
        self.status = status
        self.param = param.map { SecretScrubber.scrub($0, limit: 80) }
        self.requestID = requestID.map { SecretScrubber.scrub($0, limit: 120) }
    }

    /// The string-table key of the message (`errors.chatgpt.<reason>`).
    public var messageKey: String { "errors.chatgpt." + reason.rawValue.replacingOccurrences(of: "_", with: "-") }

    public var recovery: Recovery {
        switch reason {
        case .signInRequired, .notSignedIn, .accountMismatch, .stateMismatch, .loginTimedOut, .tokenExchangeFailed,
            .idTokenInvalid, .issuerMismatch, .clientIDMismatch, .missingCode, .registrationIncomplete,
            .badTokenResponse, .invalidClient:
            .signIn
        case .planUsageNotEnabled, .authorizationDenied: .enablePlanUsage
        case .usageLimitReached: .manageUsage
        case .usageUnavailable, .userUnavailable, .admissionUnavailable, .refreshFailed, .network, .refreshTooEarly,
            .invalidUser, .routeNotSupported, .permissionNotAuthorized, .discoveryFailed, .listenerFailed,
            .browserFailed, .keychain, .admissionUnauthorized:
            .retryLater
        case .userNotEligible, .admissionForbidden, .unsupportedCapability: .useAnotherService
        case .loginInProgress, .loginCancelled: .none
        }
    }

    /// Worth sending again after a bounded wait (only before any text).
    var waitsAndRetries: Bool {
        [.usageUnavailable, .userUnavailable, .admissionUnavailable].contains(reason)
    }

    /// Worth one forced refresh and one more try.
    var refreshesAndRetries: Bool { reason == .invalidUser }

    /// Codes only: safe to log and show.
    public var description: String {
        var parts = ["chatgpt", reason.rawValue]
        if let status { parts.append("HTTP \(status)") }
        if let code { parts.append(code) }
        if let param { parts.append("param \(param)") }
        if let requestID { parts.append("request \(requestID)") }
        return parts.joined(separator: ", ")
    }
}

extension ChatGPTError: PlannerFailureReporting {
    /// Usage limits stop the task as a quota; everything else here stops it
    /// too (the planner already waited and retried where the docs allow it,
    /// and a sign-in or setup problem needs the user).
    public var plannerFailure: PlannerFailure {
        switch reason {
        case .usageLimitReached: .quota
        case .network, .refreshFailed: .network
        default: .fatal
        }
    }
}

extension ChatGPTError {
    /// The ChatGPT meaning of a model API error, or nil when it has none
    /// (a dropped stream, a refusal ...: the `ProviderError` stands).
    ///
    /// Structured codes first (`error.code`, in a JSON body or a streamed
    /// `response.failed` / `error` event); then admission errors, which come
    /// before the stream with only a `detail` text: 401, 403, 503.
    static func classify(_ error: ProviderError) -> ChatGPTError? {
        let code = error.code?.lowercased()
        func make(_ reason: Reason) -> ChatGPTError {
            ChatGPTError(reason, code: error.code, status: error.status, param: error.param, requestID: error.requestID)
        }
        switch code {
        case "subscription_sharing_usage_limit_exceeded": return make(.usageLimitReached)
        case "subscription_sharing_usage_unavailable": return make(.usageUnavailable)
        case "subscription_sharing_user_unavailable": return make(.userUnavailable)
        case "subscription_sharing_user_not_eligible": return make(.userNotEligible)
        case "subscription_sharing_unsupported_capability": return make(.unsupportedCapability)
        case "subscription_sharing_invalid_user": return make(.invalidUser)
        case "subscription_sharing_route_not_supported": return make(.routeNotSupported)
        default: break
        }
        if let code {
            if code.hasPrefix("chatpass_v2_") { return make(.permissionNotAuthorized) }
            // The session's own failures, carried through the transport.
            if code.hasPrefix(ChatGPTSession.credentialCodePrefix),
                let reason = Reason(rawValue: String(code.dropFirst(ChatGPTSession.credentialCodePrefix.count)))
            {
                return ChatGPTError(reason, status: error.status, requestID: error.requestID)
            }
            return nil
        }
        switch error.status {
        case 401: return make(.admissionUnauthorized)
        case 403: return make(.admissionForbidden)
        case 503: return make(.admissionUnavailable)
        default: return nil
        }
    }
}
