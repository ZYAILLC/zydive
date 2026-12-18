// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// A file fetched by `UpdateTransport.download`.
public struct DownloadedFile: Equatable, Sendable {
    public var bytes: Int64
    /// Lowercase hex SHA-256 of what was written.
    public var sha256: String

    public init(bytes: Int64, sha256: String) {
        self.bytes = bytes
        self.sha256 = sha256
    }
}

/// The network side of updates (URLSession in MacBridge). Every request
/// and every redirect must pass `feed.permits`; nothing identifying is
/// sent: no cookies, no credentials, a fixed user agent.
public protocol UpdateTransport: Sendable {
    /// GETs `url`; fails with `tooLarge` past `limit` bytes. Throws `UpdateFailure`.
    func fetch(_ url: URL, limit: Int, feed: UpdateFeed) async throws -> Data

    /// GETs `url` into `file`, stopping with `tooLarge` past `limit` bytes,
    /// and hashes it on the way. Leaves no file behind when it fails.
    /// `progress` gets the byte count so far. Throws `UpdateFailure`.
    func download(
        _ url: URL, to file: URL, limit: Int64, feed: UpdateFeed, progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> DownloadedFile
}

/// The disk side of updates (Security, ditto and FileManager in MacBridge).
public protocol UpdateInstalling: Sendable {
    /// The code signature of a bundle.
    func signature(of app: URL) -> CodeSignatureFacts
    /// Unpacks the zip `archive` into the empty `folder` and returns the one
    /// `.app` at its top. Throws `UpdateFailure.badArchive` for anything else.
    func extractApp(from archive: URL, into folder: URL) async throws -> URL
    /// Copies `app` to `destination` (next to the running app, same volume).
    func stage(_ app: URL, at destination: URL) async throws
    /// Puts `staged` in `running`'s place. Throws `UpdateFailure.installFailed`
    /// and leaves `running` as it was when that fails.
    func replace(_ running: URL, with staged: URL) throws
    /// Whether the folder holding `running` and the bundle itself can be written.
    func canReplace(_ running: URL) -> Bool
    /// Deletes `url` (a staged copy or a work folder).
    func remove(_ url: URL)
}

/// Check, download, verify, stage and install one update.
///
/// Every step re-checks what it relies on: the manifest's signature before
/// its content is read, the download's size and SHA-256 against the signed
/// manifest, the new app's bundle, version and code signature (team, Apple
/// anchor, Developer ID) against the running app, again on the staged copy,
/// and once more right before the swap. Nothing downgrades. Restarting is
/// the caller's job, after `install` succeeds.
public actor Updater {
    public let feed: UpdateFeed
    public let running: RunningApp
    /// Holds the download and the unpacked app; emptied after each attempt.
    public let workFolder: URL
    let keys: [Data]
    let transport: any UpdateTransport
    let verifier: any UpdateSignatureVerifying
    let installer: any UpdateInstalling
    let log: AppLog?
    /// True while `prepare` runs. The actor is reentrant and every
    /// download shares `workFolder` and the staged path, so a second
    /// `prepare` (or an `install` or `discard`) meanwhile would delete the
    /// first one's files: they are refused instead.
    private var preparing = false

    public init(
        feed: UpdateFeed, keys: [Data], running: RunningApp, workFolder: URL, transport: any UpdateTransport,
        verifier: any UpdateSignatureVerifying, installer: any UpdateInstalling, log: AppLog? = nil
    ) {
        self.feed = feed
        self.keys = keys
        self.running = running
        self.workFolder = workFolder
        self.transport = transport
        self.verifier = verifier
        self.installer = installer
        self.log = log
    }

    /// Where the verified app waits next to the running one: a hidden
    /// sibling, so the swap stays on one volume.
    public static func stagedURL(nextTo running: URL) -> URL {
        let name = running.deletingPathExtension().lastPathComponent
        return running.deletingLastPathComponent().appending(path: ".\(name)-update.app", directoryHint: .isDirectory)
    }

    public var stagedURL: URL { Self.stagedURL(nextTo: running.url) }

    // MARK: - Check

    /// One GET for `latest.json`. With no trusted key nothing is sent.
    public func check() async -> UpdateCheckResult {
        let result = await checkOnce()
        switch result {
        case .available(let offer): await logEvent("update_check", ["result": .code("available"), "version": .code(offer.manifest.version.description)])
        case .upToDate: await logEvent("update_check", ["result": .code("up_to_date")])
        case .failed(let failure): await logEvent("update_check", ["result": .code("failed"), "failure": .code(failure.rawValue)])
        }
        return result
    }

    private func checkOnce() async -> UpdateCheckResult {
        guard !keys.isEmpty else { return .failed(.noKey) }
        do {
            let data = try await transport.fetch(feed.manifestURL, limit: UpdateEnvelope.maxSize, feed: feed)
            let manifest = try UpdateEnvelope.parse(data).verifiedManifest(keys: keys, verifier: verifier)
            return UpdatePolicy.evaluate(manifest, running: running, feed: feed)
        } catch {
            return .failed(Self.failure(error, otherwise: .network))
        }
    }

    // MARK: - Download and stage

    /// Downloads the offer's archive, checks it against the signed manifest,
    /// unpacks it, checks the app inside, and copies it next to the running
    /// app. `progress` gets 0...1. Refused with `inProgress` while another
    /// `prepare` runs.
    public func prepare(_ offer: UpdateOffer, progress: @escaping @Sendable (Double) -> Void = { _ in })
        async -> Result<StagedUpdate, UpdateFailure>
    {
        let result: Result<StagedUpdate, UpdateFailure>
        if preparing {
            result = .failure(.inProgress)
        } else {
            preparing = true
            result = await prepareOnce(offer, progress: progress)
            preparing = false
        }
        switch result {
        case .success: await logEvent("update_download", ["result": .code("verified")])
        case .failure(let failure): await logEvent("update_download", ["result": .code("failed"), "failure": .code(failure.rawValue)])
        }
        return result
    }

    private func prepareOnce(_ offer: UpdateOffer, progress: @escaping @Sendable (Double) -> Void) async
        -> Result<StagedUpdate, UpdateFailure>
    {
        let manifest = offer.manifest
        if let failure = recheck(manifest) { return .failure(failure) }
        let runningSignature = installer.signature(of: running.url)
        // Refuse before downloading what could never be accepted.
        if let failure = UpdateTrust.checkRunning(runningSignature, manifestTeamID: manifest.teamID) {
            return .failure(failure)
        }
        installer.remove(workFolder)
        defer { installer.remove(workFolder) }
        do {
            try FileManager.default.createDirectory(
                at: workFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return .failure(.installFailed)
        }
        let archive = workFolder.appending(path: "update.zip", directoryHint: .notDirectory)
        let size = manifest.size
        let downloaded: DownloadedFile
        do {
            downloaded = try await transport.download(manifest.url, to: archive, limit: size, feed: feed) { bytes in
                progress(min(1, Double(bytes) / Double(size)))
            }
        } catch {
            return .failure(Self.failure(error, otherwise: .network))
        }
        guard downloaded.bytes == size else { return .failure(.sizeMismatch) }
        guard downloaded.sha256 == manifest.sha256 else { return .failure(.hashMismatch) }
        let extracted: URL
        do {
            extracted = try await installer.extractApp(
                from: archive, into: workFolder.appending(path: "extracted", directoryHint: .isDirectory))
        } catch {
            return .failure(Self.failure(error, otherwise: .badArchive))
        }
        installer.remove(archive)
        if let failure = checkCandidate(extracted, manifest: manifest, runningSignature: runningSignature) {
            return .failure(failure)
        }
        let staged = stagedURL
        installer.remove(staged)
        do {
            try await installer.stage(extracted, at: staged)
        } catch {
            installer.remove(staged)
            return .failure(Self.failure(error, otherwise: .notWritable))
        }
        // The copy is what will be installed: check it, not the original.
        if let failure = checkCandidate(staged, manifest: manifest, runningSignature: runningSignature) {
            installer.remove(staged)
            return .failure(failure)
        }
        return .success(StagedUpdate(offer: offer, app: staged))
    }

    // MARK: - Install

    /// Checks the staged app once more (it sat on disk) and swaps it into
    /// the running app's place. Nil when done; then the caller restarts.
    /// Refused with `inProgress` while `prepare` runs.
    public func install(_ staged: StagedUpdate) async -> UpdateFailure? {
        let failure = preparing ? .inProgress : installOnce(staged)
        await logEvent(
            "update_install",
            failure.map { ["result": .code("failed"), "failure": .code($0.rawValue)] } ?? ["result": .code("installed")])
        return failure
    }

    private func installOnce(_ staged: StagedUpdate) -> UpdateFailure? {
        guard staged.app == stagedURL else { return .installFailed }
        let manifest = staged.offer.manifest
        if let failure = recheck(manifest) { return failure }
        let runningSignature = installer.signature(of: running.url)
        if let failure = checkCandidate(staged.app, manifest: manifest, runningSignature: runningSignature) {
            installer.remove(staged.app)
            return failure
        }
        do {
            try installer.replace(running.url, with: staged.app)
        } catch {
            installer.remove(staged.app)
            return Self.failure(error, otherwise: .installFailed)
        }
        return nil
    }

    /// Removes a staged copy and the work folder ("Later", or a new check);
    /// nothing while `prepare` runs.
    public func discard() {
        guard !preparing else { return }
        installer.remove(stagedURL)
        installer.remove(workFolder)
    }

    // MARK: - Checks

    /// The manifest against the running app (version, app, system, address),
    /// and the app's own place on disk.
    private func recheck(_ manifest: UpdateManifest) -> UpdateFailure? {
        switch UpdatePolicy.evaluate(manifest, running: running, feed: feed) {
        case .available: break
        case .upToDate: return .downgrade
        case .failed(let failure): return failure
        }
        if running.isTranslocated { return .translocated }
        if !installer.canReplace(running.url) { return .notWritable }
        return nil
    }

    private func checkCandidate(_ app: URL, manifest: UpdateManifest, runningSignature: CodeSignatureFacts)
        -> UpdateFailure?
    {
        UpdateTrust.checkCandidate(
            bundle: BundleFacts.read(app), signature: installer.signature(of: app), manifest: manifest,
            running: running, runningSignature: runningSignature)
    }

    static func failure(_ error: any Error, otherwise: UpdateFailure) -> UpdateFailure {
        (error as? UpdateFailure) ?? otherwise
    }

    private func logEvent(_ kind: String, _ fields: [String: LogValue]) async {
        await log?.event(kind, fields)
    }
}
