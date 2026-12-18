import Foundation

/// Connects the AIs of the first step. The app's implementation signs in
/// with ChatGPT, checks and saves keys, and finds local servers; tests use
/// fakes. Nothing here installs software or reads another tool's sign-in.
///
/// Consent: connecting contacts the service without any user content
/// (signing in, listing models to check a key). The user's own button
/// press is the agreement to that contact, so an implementation may record
/// a consent with no content kinds for exactly that service before it
/// sends. Task content needs the second step's "Agree and continue".
@MainActor
public protocol OnboardingConnecting: AnyObject {
    /// Signs in through the browser. `enablePlanUsage` asks the user to
    /// allow plan usage again after it was left off.
    func signInWithChatGPT(enablePlanUsage: Bool) async throws -> ConnectedAI
    /// Stops a sign-in that waits for the browser.
    func cancelSignIn()

    /// Vendors that take a key, in the order the form lists them.
    func keyVendors() -> [KeyVendor]
    /// Checks `key` with the vendor's smallest request and returns the
    /// models it may use. Nothing is saved.
    func checkKey(_ key: String, vendor: String) async throws -> [String]
    /// Saves a checked key to the keychain and returns the connection.
    func saveKey(_ key: String, vendor: String, model: String) throws -> ConnectedAI

    /// Model servers on this Mac.
    func localServers() -> [LocalServer]
    /// The models a local server has installed; `.notRunning` when it is not up.
    func localModels(server: String) async throws -> [String]
    func useLocal(server: String, model: String) -> ConnectedAI

    /// Whether `agy` is installed (looked up, never run).
    func agyInstalled() -> Bool
}

/// The system permissions. The app calls the official request APIs and opens
/// System Settings; it never clicks anything in a system dialog.
@MainActor
public protocol PermissionAccess: AnyObject {
    func status(_ kind: PermissionKind) -> PermissionStatus
    /// Shows the system's own request for `kind` (a dialog the first time).
    func request(_ kind: PermissionKind) async
    /// Opens the pane of System Settings where `kind` is switched on.
    func openSettings(_ kind: PermissionKind)
}
