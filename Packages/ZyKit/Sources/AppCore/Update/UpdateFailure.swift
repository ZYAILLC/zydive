import Foundation

/// Why an update check, download or install did not go ahead. The settings
/// page shows each code in the interface language; the log records only
/// the code.
public enum UpdateFailure: String, Error, Sendable, CaseIterable, Equatable {
    /// This build ships no update key, so nothing could be verified and
    /// nothing was asked.
    case noKey
    /// GitHub could not be reached (offline, timeout, TLS).
    case network
    /// The release file was not found (404).
    case notFound
    /// GitHub is limiting requests (403, 429).
    case rateLimited
    /// Any other unexpected answer.
    case server
    /// A file was larger than allowed (the manifest's own size for the download).
    case tooLarge
    /// The update file or the signed manifest is not what this build reads.
    case badManifest
    /// The manifest is not signed by a key this build trusts.
    case badSignature
    /// The manifest is for another app.
    case wrongApp
    /// The update is not newer than the running version.
    case downgrade
    /// The update needs a newer macOS.
    case systemTooOld
    /// A request or redirect went somewhere other than the allowed hosts over HTTPS.
    case insecureAddress
    /// The download's size differs from the manifest's.
    case sizeMismatch
    /// The download's SHA-256 differs from the manifest's.
    case hashMismatch
    /// The download holds no app (or more than one, or a link).
    case badArchive
    /// The downloaded app's bundle identifier or version differs from the manifest's.
    case bundleMismatch
    /// The downloaded app's code signature does not verify.
    case signatureBroken
    /// The downloaded app (or the manifest) names a different developer team.
    case wrongTeam
    /// The running app is not signed by a team, so there is nothing to compare an update with.
    case runningUnsigned
    /// macOS runs the app from a translocated, read-only copy.
    case translocated
    /// The app's folder cannot be written.
    case notWritable
    /// Replacing the app failed; the running app is unchanged.
    case installFailed
    /// A task or live conversation is under way; the app restarts to install.
    case taskRunning
    /// Another download or install of an update is still under way.
    case inProgress
}
