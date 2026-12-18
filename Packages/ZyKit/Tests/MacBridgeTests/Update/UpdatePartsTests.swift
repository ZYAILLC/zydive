import AppCore
import CryptoKit
import Foundation
import MacBridge
import Synchronization
import Testing
import TestSupport

@Suite struct Ed25519UpdateVerifierTests {
    let verifier = Ed25519UpdateVerifier()

    @Test func onlyTheSignedBytesAndTheRightKeyVerify() throws {
        let key = Curve25519.Signing.PrivateKey()
        let message = Data("app-update-manifest/1\n{\"version\":\"1.1.0\"}".utf8)
        let signature = try key.signature(for: message)
        let raw = key.publicKey.rawRepresentation
        #expect(verifier.isValid(signature: signature, message: message, publicKey: raw))
        var changed = message
        changed[changed.count - 3] ^= 1
        #expect(!verifier.isValid(signature: signature, message: changed, publicKey: raw))
        #expect(!verifier.isValid(
            signature: signature, message: message, publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation))
        #expect(!verifier.isValid(signature: signature, message: message, publicKey: raw.prefix(31)))
        #expect(!verifier.isValid(signature: signature.prefix(63), message: message, publicKey: raw))
    }

    /// `latest.json` written by scripts/release/update_manifest.py with the
    /// RFC 8032 test key 2 (a published test key, never a release key).
    @Test func aManifestSignedByTheReleaseScriptVerifies() throws {
        let data = try Fixtures.data("update/latest.json", in: .module)
        let testKey = try #require(Data(base64Encoded: "PUAXw+hDiVqStwqnTRt+vJyYLM8uxJaMwM1V8Sr0Zgw="))
        let manifest = try UpdateEnvelope.parse(data).verifiedManifest(keys: [testKey], verifier: verifier)
        #expect(manifest.app == "ai.example.sample")
        #expect(manifest.version == UpdateVersion("1.1.0"))
        #expect(manifest.teamID == "TEAMAAAA01")
        #expect(manifest.size == 1234)
        #expect(throws: UpdateFailure.badSignature) {
            try UpdateEnvelope.parse(data).verifiedManifest(
                keys: [Curve25519.Signing.PrivateKey().publicKey.rawRepresentation], verifier: verifier)
        }
        // One character of the signed manifest changed.
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\\\"size\\\":1234", with: "\\\"size\\\":1235")
        #expect(text != String(decoding: data, as: UTF8.self))
        #expect(throws: UpdateFailure.badSignature) {
            try UpdateEnvelope.parse(Data(text.utf8)).verifiedManifest(keys: [testKey], verifier: verifier)
        }
    }

    @Test func thisBuildShipsOnlyWellFormedKeys() {
        // Every compiled-in key decodes; an empty list means "cannot verify, never check".
        #expect(UpdateKeys.decode(UpdateKeys.trusted).count == UpdateKeys.trusted.count)
    }
}

@Suite struct UpdateTransferTests {
    func serve(_ path: String, _ reply: UpdateTestServer.Reply) async throws -> (UpdateTestServer, UpdateFeed, URL) {
        let server = try await UpdateTestServer()
        server.route(path, reply)
        let feed = try #require(UpdateFeed.loopback(server.url("/latest.json")))
        return (server, feed, server.url(path))
    }

    let transport = URLSessionUpdateTransport(requestTimeout: 5)

    @Test func aFetchSendsNothingIdentifying() async throws {
        let (server, feed, url) = try await serve("/latest.json", .file(Data("{}".utf8)))
        defer { server.stop() }
        #expect(try await transport.fetch(url, limit: 100, feed: feed) == Data("{}".utf8))
        let request = try #require(server.requests.first)
        #expect(request.headers["user-agent"] == URLSessionUpdateTransport.userAgent)
        #expect(request.headers["accept-language"] == "en")
        #expect(request.headers["cookie"] == nil)
        #expect(request.headers["authorization"] == nil)
        #expect(Set(request.headers.keys).isSubset(of: [
            "host", "user-agent", "accept", "accept-language", "accept-encoding", "connection", "cache-control",
        ]))
        #expect(request.headers["cache-control"] == "no-cache")
    }

    @Test func answersAreMappedToCodes() async throws {
        let server = try await UpdateTestServer()
        defer { server.stop() }
        let feed = try #require(UpdateFeed.loopback(server.url("/latest.json")))
        server.route("/limited", UpdateTestServer.Reply(status: 429))
        server.route("/broken", UpdateTestServer.Reply(status: 500))
        server.route("/big", .file(Data(repeating: 1, count: 2000)))
        for (path, failure) in [
            ("/missing", UpdateFailure.notFound), ("/limited", .rateLimited), ("/broken", .server), ("/big", .tooLarge),
        ] {
            await #expect(throws: failure, "\(path)") {
                try await transport.fetch(server.url(path), limit: 1000, feed: feed)
            }
        }
        // An address outside the feed is never requested.
        let before = server.requests.count
        await #expect(throws: UpdateFailure.insecureAddress) {
            try await transport.fetch(URL(string: "https://example.com/latest.json")!, limit: 1000, feed: feed)
        }
        await #expect(throws: UpdateFailure.insecureAddress) {
            try await transport.fetch(URL(string: "http://127.0.0.1:1/latest.json")!, limit: 1000, feed: feed)
        }
        #expect(server.requests.count == before)
    }

    @Test func aDownloadIsHashedAndWrittenPrivately() async throws {
        let body = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let (server, feed, url) = try await serve("/a.zip", .file(body))
        defer { server.stop() }
        let folder = try SampleApps.folder("transfer")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.zip")
        let seen = Mutex<Int64>(0)
        let got = try await transport.download(url, to: file, limit: Int64(body.count), feed: feed) { n in
            seen.withLock { $0 = n }
        }
        #expect(got.bytes == Int64(body.count))
        #expect(got.sha256 == SampleApps.sha256(body))
        #expect(try Data(contentsOf: file) == body)
        #expect(seen.withLock { $0 } == Int64(body.count))
        let mode = (try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.posixPermissions]
            as? NSNumber)?.intValue
        #expect(mode == 0o600)
    }

    @Test func aDownloadPastItsSizeIsStoppedAndDeleted() async throws {
        let (server, feed, url) = try await serve("/a.zip", .file(Data(repeating: 9, count: 5000)))
        defer { server.stop() }
        let folder = try SampleApps.folder("transfer")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.zip")
        await #expect(throws: UpdateFailure.tooLarge) {
            try await transport.download(url, to: file, limit: 4999, feed: feed) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        // An existing file is never overwritten or followed.
        try Data("keep".utf8).write(to: file)
        await #expect(throws: UpdateFailure.installFailed) {
            try await transport.download(url, to: file, limit: 5000, feed: feed) { _ in }
        }
        #expect(try Data(contentsOf: file) == Data("keep".utf8))
    }
}

@Suite struct CodeSignatureReaderTests {
    let reader = CodeSignatureReader()

    @Test func anAdHocSignatureVerifiesButNamesNoTeam() throws {
        let folder = try SampleApps.folder("sig")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try SampleApps.make(in: folder, version: "1.0.0")
        let facts = reader.facts(of: app)
        #expect(facts.valid)
        #expect(facts.adhoc)
        #expect(facts.identifier == SampleApps.bundleID)
        #expect(facts.teamID == nil)
        #expect(!facts.appleAnchoredTeam)
        #expect(!facts.developerID)
        // As the running app it cannot vouch for an update.
        #expect(UpdateTrust.checkRunning(facts, manifestTeamID: SampleApps.team) == .runningUnsigned)
    }

    @Test func changesAfterSigningAndMissingSignaturesAreCaught() throws {
        let folder = try SampleApps.folder("sig")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try SampleApps.make(in: folder.appending(path: "a"), version: "1.0.0")
        try Data("other".utf8).write(to: app.appending(path: "Contents/MacOS/Sample"))
        #expect(!reader.facts(of: app).valid)
        let plist = try SampleApps.make(in: folder.appending(path: "b"), version: "1.0.0")
        let info = plist.appending(path: "Contents/Info.plist")
        var dict = try #require(NSDictionary(contentsOf: info) as? [String: Any])
        dict["CFBundleShortVersionString"] = "9.0.0"
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: info)
        #expect(!reader.facts(of: plist).valid)
        // The bundle was never signed (its executable is a copy of an Apple tool).
        let unsigned = try SampleApps.make(in: folder.appending(path: "c"), version: "1.0.0", sign: false)
        #expect(!reader.facts(of: unsigned).valid)
        #expect(reader.facts(of: unsigned).teamID == nil)
        #expect(reader.facts(of: folder.appending(path: "missing.app")) == .unsigned)
    }

    @Test func requirementsTakeOnlyRealTeamIdentifiers() {
        #expect(CodeSignatureReader.teamRequirement(team: "TEAMAAAA01")
            == "anchor apple generic and certificate leaf[subject.OU] = \"TEAMAAAA01\"")
        #expect(CodeSignatureReader.developerIDRequirement(team: "TEAMAAAA01")?.contains("1.2.840.113635.100.6.1.13") == true)
        for bad in ["", "TEAM\" or 1", "teamaaaa01", "TEAMAAAA0", "TEAMAAAA011"] {
            #expect(CodeSignatureReader.teamRequirement(team: bad) == nil, "\(bad)")
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/System/Applications/Calculator.app")))
    func anAppleSignedAppVerifiesWithoutATeam() {
        let facts = reader.facts(of: URL(fileURLWithPath: "/System/Applications/Calculator.app"))
        #expect(facts.valid)
        #expect(!facts.adhoc)
        #expect(!facts.developerID)
    }
}

@Suite struct MacUpdateInstallerTests {
    let installer = MacUpdateInstaller()

    func archive(_ build: (URL) throws -> Void) throws -> (folder: URL, zip: URL) {
        let folder = try SampleApps.folder("extract")
        let content = folder.appending(path: "content", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        try build(content)
        let zip = folder.appending(path: "a.zip")
        try SampleApps.zipContents(of: content, to: zip)
        return (folder, zip)
    }

    @Test func aReleaseZipUnpacksToItsApp() async throws {
        let (folder, zip) = try archive { try SampleApps.make(in: $0, version: "1.1.0") }
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try await installer.extractApp(from: zip, into: folder.appending(path: "out"))
        #expect(app.lastPathComponent == "Sample.app")
        #expect(SampleApps.version(of: app) == "1.1.0")
        #expect(installer.signature(of: app).valid)
    }

    @Test func archivesWithoutExactlyOneRealAppAreRefused() async throws {
        let cases: [(URL) throws -> Void] = [
            { try Data("x".utf8).write(to: $0.appending(path: "readme.txt")) },
            { content in
                try SampleApps.make(in: content.appending(path: "one"), version: "1.1.0")
                try SampleApps.make(in: content.appending(path: "two"), version: "1.1.0")
                try FileManager.default.moveItem(at: content.appending(path: "one/Sample.app"), to: content.appending(path: "A.app"))
                try FileManager.default.moveItem(at: content.appending(path: "two/Sample.app"), to: content.appending(path: "B.app"))
                try FileManager.default.removeItem(at: content.appending(path: "one"))
                try FileManager.default.removeItem(at: content.appending(path: "two"))
            },
        ]
        for build in cases {
            let (folder, zip) = try archive(build)
            defer { try? FileManager.default.removeItem(at: folder) }
            await #expect(throws: UpdateFailure.badArchive) {
                try await installer.extractApp(from: zip, into: folder.appending(path: "out"))
            }
        }
        let folder = try SampleApps.folder("extract")
        defer { try? FileManager.default.removeItem(at: folder) }
        // A link named like an app, stored as a link (zip -y).
        let content = folder.appending(path: "content", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        let real = try SampleApps.make(in: folder.appending(path: "real"), version: "1.1.0")
        try FileManager.default.createSymbolicLink(at: content.appending(path: "Sample.app"), withDestinationURL: real)
        let linkZip = folder.appending(path: "link.zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-qy", linkZip.path(percentEncoded: false), "Sample.app"]
        zip.currentDirectoryURL = content
        try zip.run()
        zip.waitUntilExit()
        try #require(zip.terminationStatus == 0)
        await #expect(throws: UpdateFailure.badArchive) {
            try await installer.extractApp(from: linkZip, into: folder.appending(path: "link-out"))
        }
        let notZip = folder.appending(path: "a.zip")
        try Data("not a zip".utf8).write(to: notZip)
        await #expect(throws: UpdateFailure.badArchive) {
            try await installer.extractApp(from: notZip, into: folder.appending(path: "out"))
        }
    }

    @Test func aFolderThatCannotBeWrittenIsReported() throws {
        let folder = try SampleApps.folder("ro")
        defer {
            chmod(folder.appending(path: "Apps").path(percentEncoded: false), 0o755)
            try? FileManager.default.removeItem(at: folder)
        }
        let app = try SampleApps.make(in: folder.appending(path: "Apps"), version: "1.0.0")
        #expect(installer.canReplace(app))
        chmod(folder.appending(path: "Apps").path(percentEncoded: false), 0o555)
        #expect(!installer.canReplace(app))
    }

    @Test func relaunchingWaitsForThisProcessAndKeepsPathsOutOfTheScript() {
        let app = URL(fileURLWithPath: "/tmp/odd \"name\"; rm -rf ~/x.app")
        let args = AppRelauncher.arguments(waitingFor: 4242, app: app)
        #expect(args.count == 5)
        #expect(args[0] == "-c")
        #expect(!args[1].contains("odd"))
        #expect(args[1].contains("kill -0 \"$1\""))
        #expect(args[1].hasSuffix("/usr/bin/open \"$2\""))
        #expect(args[3] == "4242")
        #expect(args[4] == app.path(percentEncoded: false))
    }
}
