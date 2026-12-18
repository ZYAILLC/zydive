import Foundation
import Synchronization

@testable import AppCore

/// A stand-in signature scheme for the pure tests (the real Ed25519 is
/// tested in MacBridgeTests): a signature is a 64-byte mix of key and
/// message, so another key or a changed message does not verify.
struct FakeSigner: UpdateSignatureVerifying {
    static func key(_ n: UInt8) -> Data { Data(repeating: n, count: 32) }

    static func sign(_ message: Data, key: Data) -> Data {
        var state: UInt64 = 0xcbf2_9ce4_8422_2325
        var out = Data()
        for byte in key + message {
            state = (state ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        for i in 0..<64 {
            state = (state ^ UInt64(i)) &* 0x0000_0100_0000_01b3
            out.append(UInt8(truncatingIfNeeded: state >> 24))
        }
        return out
    }

    func isValid(signature: Data, message: Data, publicKey: Data) -> Bool {
        Self.sign(message, key: publicKey) == signature
    }
}

/// Builds manifests and `latest.json` files.
enum UpdateSamples {
    static let bundleID = "ai.example.sample"
    static let team = "TEAMAAAA01"
    static let otherTeam = "TEAMBBBB02"
    static let sha = String(repeating: "ab", count: 32)
    static let archiveURL = "https://github.com/example/sample/releases/download/v1.1.0/Sample-1.1.0.zip"

    static func fields(
        version: String = "1.1.0", app: String = bundleID, minimumSystem: String = "26.0", url: String = archiveURL,
        size: Int = 1234, sha256: String = sha, team: String = team
    ) -> [String: Any] {
        [
            "schema": 1, "app": app, "version": version, "minimum_system": minimumSystem, "url": url, "size": size,
            "sha256": sha256, "team_id": team, "published": "2026-12-19",
            "notes_url": "https://github.com/example/sample/releases/tag/v\(version)",
        ]
    }

    static func manifestBytes(_ fields: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    }

    /// `latest.json` for `manifest`, signed with `key` (or with `signature` as given).
    static func envelope(_ manifest: Data, key: Data = FakeSigner.key(1), signature: Data? = nil) -> Data {
        let sig = signature ?? FakeSigner.sign(UpdateEnvelope.signingContext + manifest, key: key)
        let doc: [String: Any] = [
            "schema": 1, "manifest": String(decoding: manifest, as: UTF8.self), "signature": sig.base64EncodedString(),
        ]
        return try! JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys])
    }

    static func manifest(_ fields: [String: Any] = fields()) -> UpdateManifest {
        try! UpdateManifest.parse(manifestBytes(fields))
    }

    static let developerID = CodeSignatureFacts(
        valid: true, identifier: bundleID, teamID: team, adhoc: false, appleAnchoredTeam: true, developerID: true)
}

/// A scripted network: answers by address, records every request.
final class FakeTransport: UpdateTransport {
    enum Answer: Sendable {
        case data(Data)
        case failure(UpdateFailure)
    }

    struct State {
        var answers: [URL: Answer] = [:]
        /// The hash the download reports (the real hashing is tested with URLSession).
        var reportedSHA = UpdateSamples.sha
        var requests: [URL] = []
    }

    let state = Mutex(State())

    func answer(_ url: URL, _ answer: Answer) { state.withLock { $0.answers[url] = answer } }
    func reportSHA(_ hex: String) { state.withLock { $0.reportedSHA = hex } }
    var requests: [URL] { state.withLock { $0.requests } }

    private func take(_ url: URL, feed: UpdateFeed) throws -> Data {
        let answer = state.withLock { s -> Answer? in
            s.requests.append(url)
            return s.answers[url]
        }
        guard feed.permits(url) else { throw UpdateFailure.insecureAddress }
        switch answer {
        case .data(let data): return data
        case .failure(let failure): throw failure
        case nil: throw UpdateFailure.notFound
        }
    }

    func fetch(_ url: URL, limit: Int, feed: UpdateFeed) async throws -> Data {
        let data = try take(url, feed: feed)
        guard data.count <= limit else { throw UpdateFailure.tooLarge }
        return data
    }

    func download(
        _ url: URL, to file: URL, limit: Int64, feed: UpdateFeed, progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> DownloadedFile {
        let data = try take(url, feed: feed)
        guard Int64(data.count) <= limit else { throw UpdateFailure.tooLarge }
        try data.write(to: file)
        progress(Int64(data.count))
        return DownloadedFile(bytes: Int64(data.count), sha256: state.withLock { $0.reportedSHA })
    }
}

/// A network whose downloads wait until the test opens the gate.
final class GatedTransport: UpdateTransport {
    private struct State {
        var started = false
        var opened = false
        var startWaiter: CheckedContinuation<Void, Never>?
        var gate: [CheckedContinuation<Void, Never>] = []
    }

    private let inner: FakeTransport
    private let state = Mutex(State())

    init(_ inner: FakeTransport) {
        self.inner = inner
    }

    func fetch(_ url: URL, limit: Int, feed: UpdateFeed) async throws -> Data {
        try await inner.fetch(url, limit: limit, feed: feed)
    }

    func download(
        _ url: URL, to file: URL, limit: Int64, feed: UpdateFeed, progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> DownloadedFile {
        await withCheckedContinuation { continuation in
            let (waiter, go) = state.withLock { s -> (CheckedContinuation<Void, Never>?, Bool) in
                s.started = true
                let waiter = s.startWaiter
                s.startWaiter = nil
                if !s.opened { s.gate.append(continuation) }
                return (waiter, s.opened)
            }
            waiter?.resume()
            if go { continuation.resume() }
        }
        return try await inner.download(url, to: file, limit: limit, feed: feed, progress: progress)
    }

    /// Returns once a download is waiting at the gate.
    func downloadStarted() async {
        await withCheckedContinuation { continuation in
            let now = state.withLock { s -> Bool in
                if s.started { return true }
                s.startWaiter = continuation
                return false
            }
            if now { continuation.resume() }
        }
    }

    func open() {
        let waiting = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.opened = true
            defer { s.gate = [] }
            return s.gate
        }
        for continuation in waiting { continuation.resume() }
    }
}

/// A scripted disk: the archive "contains" an app with the given
/// Info.plist; signatures are looked up by role; replace really swaps
/// folders in a temporary directory.
final class FakeInstaller: UpdateInstalling {
    struct State {
        var archiveApp: BundleFacts? = BundleFacts(bundleID: UpdateSamples.bundleID, version: UpdateVersion("1.1.0")!)
        var archiveAppName = "Sample.app"
        var running = UpdateSamples.developerID
        var candidate = UpdateSamples.developerID
        /// A different signature for the staged copy (changed after the first check).
        var staged: CodeSignatureFacts?
        var writable = true
        var replaceFails = false
        var replaced = 0
        var extracted = 0
    }

    let state = Mutex(State())
    let runningURL: URL

    init(runningURL: URL) {
        self.runningURL = runningURL
    }

    func set(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
    var snapshot: State { state.withLock { $0 } }

    func signature(of app: URL) -> CodeSignatureFacts {
        state.withLock { s in
            if app == runningURL { return s.running }
            if app.lastPathComponent.hasPrefix(".") { return s.staged ?? s.candidate }
            return s.candidate
        }
    }

    func extractApp(from archive: URL, into folder: URL) async throws -> URL {
        let (facts, name) = state.withLock { s -> (BundleFacts?, String) in
            s.extracted += 1
            return (s.archiveApp, s.archiveAppName)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let facts else { throw UpdateFailure.badArchive }
        let app = folder.appending(path: name)
        try writeBundle(at: app, facts: facts)
        return app
    }

    func stage(_ app: URL, at destination: URL) async throws {
        try FileManager.default.copyItem(at: app, to: destination)
    }

    func replace(_ running: URL, with staged: URL) throws {
        let fails = state.withLock { s -> Bool in
            if !s.replaceFails { s.replaced += 1 }
            return s.replaceFails
        }
        if fails { throw UpdateFailure.installFailed }
        _ = try FileManager.default.replaceItemAt(running, withItemAt: staged)
    }

    func canReplace(_ running: URL) -> Bool { state.withLock { $0.writable } }

    func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }
}

/// Writes a minimal bundle: `Contents/Info.plist` with the identifier and version.
func writeBundle(at app: URL, facts: BundleFacts) throws {
    let contents = app.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let info: [String: Any] = [
        "CFBundleIdentifier": facts.bundleID, "CFBundleShortVersionString": facts.version.description,
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appending(path: "Info.plist"))
}

/// A temporary folder holding a "running" app at version 1.0.0.
struct UpdateRig {
    let root: URL
    let appURL: URL
    let work: URL
    let transport = FakeTransport()
    let installer: FakeInstaller
    let feed = UpdateFeed.github
    var keys = [FakeSigner.key(1)]

    init(runningVersion: String = "1.0.0", system: SystemVersion = SystemVersion(major: 26)) throws {
        root = FileManager.default.temporaryDirectory.appending(
            path: "zk-update-\(UUID().uuidString)", directoryHint: .isDirectory)
        appURL = root.appending(path: "Apps/Sample.app", directoryHint: .isDirectory)
        work = root.appending(path: "Data/Updates", directoryHint: .isDirectory)
        try writeBundle(
            at: appURL, facts: BundleFacts(bundleID: UpdateSamples.bundleID, version: UpdateVersion(runningVersion)!))
        installer = FakeInstaller(runningURL: appURL)
        running = RunningApp(
            url: appURL, bundleID: UpdateSamples.bundleID, version: UpdateVersion(runningVersion)!, system: system)
    }

    var running: RunningApp

    func updater() -> Updater {
        Updater(
            feed: feed, keys: keys, running: running, workFolder: work, transport: transport, verifier: FakeSigner(),
            installer: installer)
    }

    /// Serves a signed manifest (and the archive bytes at its address).
    func publish(_ fields: [String: Any] = UpdateSamples.fields(), key: Data = FakeSigner.key(1), archive: Data? = nil) {
        transport.answer(feed.manifestURL, .data(UpdateSamples.envelope(UpdateSamples.manifestBytes(fields), key: key)))
        if let url = (fields["url"] as? String).flatMap(URL.init(string:)) {
            let size = fields["size"] as? Int ?? 0
            transport.answer(url, .data(archive ?? Data(repeating: 7, count: size)))
        }
    }

    /// The running app's version on disk now.
    var installedVersion: String? { BundleFacts.read(appURL)?.version.description }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }
}
