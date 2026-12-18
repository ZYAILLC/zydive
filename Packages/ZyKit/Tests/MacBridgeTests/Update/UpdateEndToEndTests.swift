import AppCore
import Foundation
import MacBridge
import Testing

/// The whole update path against a local test server: a signed
/// `latest.json`, a real zip of a real signed app, URLSession, CryptoKit's
/// Ed25519 and SHA-256, ditto, the Security framework's signature check and
/// the bundle swap, all in a temporary folder (never /Applications).
@Suite struct UpdateEndToEndTests {
    /// Version N of the app "running" in a temporary Apps folder, version
    /// N+1 published on the test server.
    final class Rig {
        let root: URL
        let server: UpdateTestServer
        let signer = ReleaseSigner()
        let runningApp: URL
        let archive: Data
        let archiveURL: URL
        var running: RunningApp
        var teams = ["1.0.0": SampleApps.team, "1.1.0": SampleApps.team, "1.2.0": SampleApps.team]

        init(runningVersion: String = "1.0.0", newVersion: String = "1.1.0", tamper: Bool = false) async throws {
            root = try SampleApps.folder("update-e2e")
            runningApp = try SampleApps.make(in: root.appending(path: "Apps"), version: runningVersion)
            let build = root.appending(path: "build", directoryHint: .isDirectory)
            let new = try SampleApps.make(in: build, version: newVersion)
            if tamper {
                // Changed after signing: the code signature no longer matches.
                try Data("changed".utf8).write(to: new.appending(path: "Contents/MacOS/Sample"))
            }
            archive = try SampleApps.zip(new, to: build.appending(path: "Sample-\(newVersion).zip"))
            server = try await UpdateTestServer()
            archiveURL = server.url("/download/Sample-\(newVersion).zip")
            server.route(archiveURL.path(), .file(archive))
            running = RunningApp(
                url: runningApp, bundleID: SampleApps.bundleID, version: UpdateVersion(runningVersion)!,
                system: .current)
        }

        func publish(_ manifest: Data, signer: ReleaseSigner? = nil) throws {
            server.route("/latest.json", .file(try (signer ?? self.signer).envelope(manifest)))
        }

        /// Publishes a correct manifest for the archive at `version`.
        func publishRelease(version: String = "1.1.0", team: String = SampleApps.team) throws {
            try publish(
                signer.manifest(
                    version: version, url: archiveURL, size: archive.count, sha256: SampleApps.sha256(archive),
                    team: team))
        }

        func updater() -> Updater {
            Updater(
                feed: UpdateFeed.loopback(server.url("/latest.json"))!, keys: [signer.publicKey], running: running,
                workFolder: root.appending(path: "Data/Updates", directoryHint: .isDirectory),
                transport: URLSessionUpdateTransport(requestTimeout: 5), verifier: Ed25519UpdateVerifier(),
                installer: TeamOverlayInstaller(teams: teams))
        }

        var installedVersion: String? { SampleApps.version(of: runningApp) }
        var downloads: Int { server.requests.filter { $0.path.hasPrefix("/download/") }.count }
        var stagedExists: Bool {
            FileManager.default.fileExists(
                atPath: Updater.stagedURL(nextTo: runningApp).path(percentEncoded: false))
        }

        func offer(_ updater: Updater) async -> UpdateOffer? {
            if case .available(let offer) = await updater.check() { return offer }
            return nil
        }

        func cleanUp() {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test func aRealUpgradeFromNToNPlusOneSucceeds() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        try rig.publishRelease()
        let updater = rig.updater()
        let offer = try #require(await rig.offer(updater))
        #expect(offer.manifest.version == UpdateVersion("1.1.0"))
        let staged = try await updater.prepare(offer).get()
        #expect(rig.installedVersion == "1.0.0")
        #expect(await updater.install(staged) == nil)

        // The app in place is N+1, its real signature verifies, and it runs.
        #expect(rig.installedVersion == "1.1.0")
        let facts = CodeSignatureReader().facts(of: rig.runningApp)
        #expect(facts.valid)
        #expect(facts.identifier == SampleApps.bundleID)
        let run = Process()
        run.executableURL = rig.runningApp.appending(path: "Contents/MacOS/Sample")
        try run.run()
        run.waitUntilExit()
        #expect(run.terminationStatus == 0)
        // Nothing left behind: no staged copy, no download, no unpacked app.
        #expect(!rig.stagedExists)
        #expect(!FileManager.default.fileExists(atPath: rig.root.appending(path: "Data/Updates").path(percentEncoded: false)))
        let apps = try FileManager.default.contentsOfDirectory(atPath: rig.root.appending(path: "Apps").path(percentEncoded: false))
        #expect(apps == ["Sample.app"])
        // What the requests carried: nothing identifying.
        for request in rig.server.requests {
            #expect(request.headers["user-agent"] == URLSessionUpdateTransport.userAgent)
            #expect(request.headers["accept-language"] == "en")
            #expect(request.headers["cookie"] == nil)
            #expect(request.headers["authorization"] == nil)
        }
        #expect(rig.server.requests.map(\.path) == ["/latest.json", "/download/Sample-1.1.0.zip"])
    }

    @Test func aForgedManifestIsRefused() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let manifest = rig.signer.manifest(
            version: "1.1.0", url: rig.archiveURL, size: rig.archive.count, sha256: SampleApps.sha256(rig.archive))
        try rig.publish(manifest, signer: ReleaseSigner())
        #expect(await rig.updater().check() == .failed(.badSignature))
        #expect(rig.downloads == 0)
        #expect(rig.installedVersion == "1.0.0")
    }

    @Test func aWrongHashIsRefused() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        // Same size, different content than what the server sends.
        let other = Data(repeating: 0x5a, count: rig.archive.count)
        try rig.publish(
            rig.signer.manifest(
                version: "1.1.0", url: rig.archiveURL, size: rig.archive.count, sha256: SampleApps.sha256(other)))
        let updater = rig.updater()
        let offer = try #require(await rig.offer(updater))
        #expect(await updater.prepare(offer) == .failure(.hashMismatch))
        #expect(rig.downloads == 1)
        #expect(!rig.stagedExists)
        #expect(rig.installedVersion == "1.0.0")
    }

    @Test func aDownloadLargerThanSignedIsCutOff() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        try rig.publish(
            rig.signer.manifest(
                version: "1.1.0", url: rig.archiveURL, size: rig.archive.count - 100,
                sha256: SampleApps.sha256(rig.archive)))
        let updater = rig.updater()
        let offer = try #require(await rig.offer(updater))
        #expect(await updater.prepare(offer) == .failure(.tooLarge))
        #expect(rig.installedVersion == "1.0.0")
    }

    @Test func aDowngradeIsRefused() async throws {
        let rig = try await Rig(runningVersion: "1.2.0", newVersion: "1.1.0")
        defer { rig.cleanUp() }
        try rig.publishRelease(version: "1.1.0")
        let updater = rig.updater()
        #expect(await updater.check() == .upToDate)
        // Handed the older release anyway, it downloads nothing and installs nothing.
        let manifest = try UpdateManifest.parse(
            rig.signer.manifest(
                version: "1.1.0", url: rig.archiveURL, size: rig.archive.count, sha256: SampleApps.sha256(rig.archive)))
        let offer = UpdateOffer(manifest: manifest, current: UpdateVersion("1.2.0")!)
        #expect(await updater.prepare(offer) == .failure(.downgrade))
        #expect(rig.downloads == 0)
        #expect(rig.installedVersion == "1.2.0")
    }

    @Test func anOlderAppUnderANewerVersionNumberIsRefused() async throws {
        // The manifest promises 1.3.0, the zip holds a 1.1.0 build.
        let rig = try await Rig(runningVersion: "1.2.0", newVersion: "1.1.0")
        defer { rig.cleanUp() }
        try rig.publishRelease(version: "1.3.0")
        let updater = rig.updater()
        let offer = try #require(await rig.offer(updater))
        #expect(await updater.prepare(offer) == .failure(.bundleMismatch))
        #expect(rig.installedVersion == "1.2.0")
    }

    @Test func aWrongTeamIsRefused() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        rig.teams["1.1.0"] = SampleApps.otherTeam
        try rig.publishRelease()
        let updater = rig.updater()
        let offer = try #require(await rig.offer(updater))
        #expect(await updater.prepare(offer) == .failure(.wrongTeam))
        #expect(!rig.stagedExists)
        #expect(rig.installedVersion == "1.0.0")
    }

    @Test func aManifestNamingAnotherTeamIsRefusedBeforeDownloading() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        try rig.publishRelease(team: SampleApps.otherTeam)
        let updater = rig.updater()
        let offer = try #require(await rig.offer(updater))
        #expect(await updater.prepare(offer) == .failure(.wrongTeam))
        #expect(rig.downloads == 0)
    }

    @Test func anAppChangedAfterSigningIsRefused() async throws {
        let rig = try await Rig(tamper: true)
        defer { rig.cleanUp() }
        try rig.publishRelease()
        let updater = rig.updater()
        let offer = try #require(await rig.offer(updater))
        #expect(await updater.prepare(offer) == .failure(.signatureBroken))
        #expect(rig.installedVersion == "1.0.0")
    }

    @Test func anUnsignedRunningBuildDoesNotUpdate() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        rig.teams["1.0.0"] = nil  // plain ad hoc, as a local build is
        try rig.publishRelease()
        let updater = rig.updater()
        let offer = try #require(await rig.offer(updater))
        #expect(await updater.prepare(offer) == .failure(.runningUnsigned))
        #expect(rig.downloads == 0)
    }

    @Test func redirectsMayOnlyStayOnAllowedHosts() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        // Allowed: a redirect on the same host, as GitHub sends to its CDN.
        let hop = rig.server.url("/download/hop.zip")
        rig.server.route(hop.path(), .redirect(rig.archiveURL.absoluteString))
        try rig.publish(
            rig.signer.manifest(
                version: "1.1.0", url: hop, size: rig.archive.count, sha256: SampleApps.sha256(rig.archive)))
        let updater = rig.updater()
        let offer = try #require(await rig.offer(updater))
        let staged = try await updater.prepare(offer).get()
        await updater.discard()
        #expect(!FileManager.default.fileExists(atPath: staged.app.path(percentEncoded: false)))
        // Refused: a redirect to another port (another server).
        let away = rig.server.url("/download/away.zip")
        rig.server.route(away.path(), .redirect("http://127.0.0.1:\(Int(rig.server.port) + 1)/Sample.zip"))
        try rig.publish(
            rig.signer.manifest(
                version: "1.1.0", url: away, size: rig.archive.count, sha256: SampleApps.sha256(rig.archive)))
        let second = rig.updater()
        let offer2 = try #require(await rig.offer(second))
        #expect(await second.prepare(offer2) == .failure(.insecureAddress))
        #expect(rig.installedVersion == "1.0.0")
    }
}
