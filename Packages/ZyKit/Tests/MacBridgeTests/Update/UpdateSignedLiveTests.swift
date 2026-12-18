import AppCore
import Foundation
import MacBridge
import Testing
import TestSupport

/// The update path with real team signatures: both versions signed with a
/// certificate from this Mac's keychain (`ZY_UPDATE_TEST_IDENTITY`, for
/// example "Developer ID Application: Name (TEAMID)" or its SHA-1), no
/// stand-in for the team. Signing may make macOS ask for keychain access,
/// so it runs only with `ZY_LIVE_TESTS=1`, when someone is at the Mac.
@Suite struct UpdateSignedLiveTests {
    static let identity = ProcessInfo.processInfo.environment["ZY_UPDATE_TEST_IDENTITY"] ?? ""

    static let ready: Bool = {
        let test = "UpdateSignedLiveTests"
        guard LiveTests.ready(test) else { return false }
        guard !identity.isEmpty else {
            printSkipped(test, reason: "set ZY_UPDATE_TEST_IDENTITY to a code signing identity of your team")
            return false
        }
        return true
    }()

    static func sign(_ app: URL) throws {
        try SampleApps.tool(
            "/usr/bin/codesign",
            ["--force", "--options", "runtime", "--timestamp=none", "--sign", identity, "--identifier",
             SampleApps.bundleID, app.path(percentEncoded: false)])
    }

    @Test(.enabled(if: ready))
    func aTeamSignedUpgradeInstallsAndAnAdHocOneIsRefused() async throws {
        let root = try SampleApps.folder("update-signed")
        defer { try? FileManager.default.removeItem(at: root) }
        let running = try SampleApps.make(in: root.appending(path: "Apps"), version: "1.0.0", sign: false)
        try Self.sign(running)
        let facts = CodeSignatureReader().facts(of: running)
        let team = try #require(facts.teamID, "the identity carries no team")
        #expect(facts.valid && facts.appleAnchoredTeam)

        let server = try await UpdateTestServer()
        defer { server.stop() }
        let signer = ReleaseSigner()
        func publish(_ app: URL, name: String) throws {
            let archive = try SampleApps.zip(app, to: root.appending(path: name))
            let url = server.url("/download/\(name)")
            server.route(url.path(), .file(archive))
            server.route("/latest.json", .file(try signer.envelope(signer.manifest(
                version: "1.1.0", url: url, size: archive.count, sha256: SampleApps.sha256(archive), team: team))))
        }
        func updater() -> Updater {
            Updater(
                feed: UpdateFeed.loopback(server.url("/latest.json"))!, keys: [signer.publicKey],
                running: RunningApp(url: running, bundleID: SampleApps.bundleID, version: UpdateVersion("1.0.0")!),
                workFolder: root.appending(path: "Data/Updates"), transport: URLSessionUpdateTransport(requestTimeout: 5),
                verifier: Ed25519UpdateVerifier(), installer: MacUpdateInstaller())
        }

        // N+1 signed ad hoc: refused.
        let adhoc = try SampleApps.make(in: root.appending(path: "adhoc"), version: "1.1.0")
        try publish(adhoc, name: "adhoc.zip")
        let first = updater()
        guard case .available(let offer) = await first.check() else {
            Issue.record("no offer")
            return
        }
        #expect(await first.prepare(offer) == .failure(.wrongTeam))
        #expect(SampleApps.version(of: running) == "1.0.0")

        // N+1 signed by the same team: installed.
        let signed = try SampleApps.make(in: root.appending(path: "signed"), version: "1.1.0", sign: false)
        try Self.sign(signed)
        try publish(signed, name: "signed.zip")
        let second = updater()
        guard case .available(let offer2) = await second.check() else {
            Issue.record("no offer")
            return
        }
        let staged = try await second.prepare(offer2).get()
        #expect(await second.install(staged) == nil)
        #expect(SampleApps.version(of: running) == "1.1.0")
        #expect(CodeSignatureReader().facts(of: running).teamID == team)
    }
}
