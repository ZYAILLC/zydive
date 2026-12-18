// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What a bundle's code signature says, as read by the Security framework
/// (`CodeSignatureReader` in MacBridge).
public struct CodeSignatureFacts: Equatable, Sendable {
    /// The signature verifies strictly, for every architecture and all nested code.
    public var valid: Bool
    /// The signing identifier (normally the bundle identifier).
    public var identifier: String?
    /// The team identifier in the signature; nil for ad-hoc and unsigned code.
    public var teamID: String?
    public var adhoc: Bool
    /// The signature chains to Apple and its leaf certificate belongs to
    /// `teamID`. A team identifier on its own proves nothing: any
    /// self-made certificate can carry one.
    public var appleAnchoredTeam: Bool
    /// Also a Developer ID Application certificate of `teamID`.
    public var developerID: Bool

    public init(
        valid: Bool, identifier: String?, teamID: String?, adhoc: Bool, appleAnchoredTeam: Bool, developerID: Bool
    ) {
        self.valid = valid
        self.identifier = identifier
        self.teamID = teamID
        self.adhoc = adhoc
        self.appleAnchoredTeam = appleAnchoredTeam
        self.developerID = developerID
    }

    public static let unsigned = CodeSignatureFacts(
        valid: false, identifier: nil, teamID: nil, adhoc: false, appleAnchoredTeam: false, developerID: false)
}

/// The fields of a bundle's Info.plist that an update is checked against.
public struct BundleFacts: Equatable, Sendable {
    public var bundleID: String
    public var version: UpdateVersion

    public init(bundleID: String, version: UpdateVersion) {
        self.bundleID = bundleID
        self.version = version
    }

    /// Reads `Contents/Info.plist` of `app`; nil when it is missing or lacks
    /// an identifier or a MAJOR.MINOR.PATCH short version.
    public static func read(_ app: URL) -> BundleFacts? {
        let plist = app.appending(path: "Contents/Info.plist", directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: plist),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let id = info["CFBundleIdentifier"] as? String,
            let text = info["CFBundleShortVersionString"] as? String, let version = UpdateVersion(text)
        else { return nil }
        return BundleFacts(bundleID: id, version: version)
    }
}

/// Whether a downloaded app may replace the running one.
public enum UpdateTrust {
    /// The rules, all of them, before anything is replaced:
    /// - the running app has a valid signature from an Apple-issued
    ///   certificate of a team (otherwise there is nothing to compare with);
    /// - the new app's signature is valid, its signing identifier is the
    ///   app's bundle identifier, and it is from that same team through an
    ///   Apple-issued certificate, never ad hoc;
    /// - a running Developer ID build accepts only a Developer ID build;
    /// - the signed manifest names that same team.
    public static func check(
        running: CodeSignatureFacts, candidate: CodeSignatureFacts, manifestTeamID: String, bundleID: String
    ) -> UpdateFailure? {
        if let failure = checkRunning(running, manifestTeamID: manifestTeamID) { return failure }
        guard let team = running.teamID else { return .runningUnsigned }
        guard candidate.valid else { return .signatureBroken }
        guard candidate.identifier == bundleID else { return .bundleMismatch }
        guard candidate.teamID == team, !candidate.adhoc, candidate.appleAnchoredTeam else { return .wrongTeam }
        if running.developerID, !candidate.developerID { return .wrongTeam }
        return nil
    }

    /// The running app alone, before anything is downloaded: signed by a
    /// team through an Apple-issued certificate, the team the manifest names.
    public static func checkRunning(_ running: CodeSignatureFacts, manifestTeamID: String) -> UpdateFailure? {
        guard running.valid, !running.adhoc, let team = running.teamID, UpdateManifest.isTeamID(team),
            running.appleAnchoredTeam
        else { return .runningUnsigned }
        return manifestTeamID == team ? nil : .wrongTeam
    }

    /// The downloaded app against the manifest and the running app: same
    /// bundle identifier, the promised version, strictly newer, then the
    /// signature rules.
    public static func checkCandidate(
        bundle: BundleFacts?, signature: CodeSignatureFacts, manifest: UpdateManifest, running: RunningApp,
        runningSignature: CodeSignatureFacts
    ) -> UpdateFailure? {
        guard let bundle else { return .badArchive }
        guard bundle.bundleID == running.bundleID, bundle.bundleID == manifest.app else { return .bundleMismatch }
        guard bundle.version == manifest.version else { return .bundleMismatch }
        guard bundle.version > running.version else { return .downgrade }
        return check(
            running: runningSignature, candidate: signature, manifestTeamID: manifest.teamID, bundleID: running.bundleID)
    }
}

/// The app that is running and would be replaced.
public struct RunningApp: Equatable, Sendable {
    /// The `.app` bundle on disk.
    public var url: URL
    public var bundleID: String
    public var version: UpdateVersion
    public var system: SystemVersion

    public init(url: URL, bundleID: String, version: UpdateVersion, system: SystemVersion = .current) {
        self.url = url
        self.bundleID = bundleID
        self.version = version
        self.system = system
    }

    /// macOS runs apps opened straight from a download or disk image from a
    /// randomized read-only copy; replacing that copy does nothing.
    public var isTranslocated: Bool {
        url.path(percentEncoded: false).contains("/AppTranslocation/")
    }
}
