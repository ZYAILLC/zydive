import AppCore
import CryptoKit
import Foundation
import MacBridge

/// Real, tiny app bundles for the update tests: an Info.plist and a copy of
/// `/usr/bin/true` as the executable, signed ad hoc with `codesign` (no
/// keychain, no prompt), packed with `ditto` like a release.
enum SampleApps {
    static let bundleID = "ai.example.sample"
    static let team = "TEAMAAAA01"
    static let otherTeam = "TEAMBBBB02"

    /// A fresh temporary folder.
    static func folder(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(
            path: "zk-\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `<folder>/Sample.app` at `version`, signed ad hoc unless `sign` is false.
    @discardableResult
    static func make(in folder: URL, version: String, bundleID: String = bundleID, sign: Bool = true) throws -> URL {
        let app = folder.appending(path: "Sample.app", directoryHint: .isDirectory)
        let macOS = app.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appending(path: "Sample"))
        let info: [String: Any] = [
            "CFBundleIdentifier": bundleID, "CFBundleExecutable": "Sample", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version, "CFBundleVersion": "1", "LSMinimumSystemVersion": "26.0",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appending(path: "Contents/Info.plist"))
        if sign { try signAdHoc(app, identifier: bundleID) }
        return app
    }

    static func signAdHoc(_ app: URL, identifier: String) throws {
        try tool("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", identifier, app.path(percentEncoded: false)])
    }

    /// The release format: `ditto -c -k --keepParent`.
    static func zip(_ app: URL, to archive: URL) throws -> Data {
        try tool("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path(percentEncoded: false), archive.path(percentEncoded: false)])
        return try Data(contentsOf: archive)
    }

    /// Zips the contents of `folder` (no parent folder in the archive).
    static func zipContents(of folder: URL, to archive: URL) throws {
        try tool("/usr/bin/ditto", ["-c", "-k", folder.path(percentEncoded: false), archive.path(percentEncoded: false)])
    }

    struct ToolFailed: Error, CustomStringConvertible {
        let description: String
    }

    static func tool(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ToolFailed(description: "\(path) exited \(process.terminationStatus)")
        }
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func version(of app: URL) -> String? {
        BundleFacts.read(app)?.version.description
    }
}

/// Signs `latest.json` files with a CryptoKit key, as the release script
/// does with the releaser's key.
struct ReleaseSigner {
    let key = Curve25519.Signing.PrivateKey()
    var publicKey: Data { key.publicKey.rawRepresentation }

    func manifest(
        version: String, url: URL, size: Int, sha256: String, team: String = SampleApps.team,
        app: String = SampleApps.bundleID
    ) -> Data {
        let fields: [String: Any] = [
            "schema": 1, "app": app, "version": version, "minimum_system": "26.0", "url": url.absoluteString,
            "size": size, "sha256": sha256, "team_id": team, "published": "2026-12-19",
            "notes_url": "https://github.com/example/sample/releases/tag/v\(version)",
        ]
        return (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data()
    }

    func envelope(_ manifest: Data) throws -> Data {
        let signature = try key.signature(for: UpdateEnvelope.signingContext + manifest)
        let doc: [String: Any] = [
            "schema": 1, "manifest": String(decoding: manifest, as: UTF8.self),
            "signature": signature.base64EncodedString(),
        ]
        return try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys])
    }
}

/// The real disk side with one stand-in: the team.
///
/// Ad-hoc signatures carry no team, and a Developer ID key cannot be used
/// by automated tests (the keychain would ask). So for a bundle whose real
/// signature verifies ad hoc, this reports the team chosen for its version
/// as if an Apple-issued Developer ID certificate had signed it. Whether
/// the signature verifies, the signing identifier, and tampering all come
/// from the real Security check; unpacking, staging and the swap are real.
struct TeamOverlayInstaller: UpdateInstalling {
    let base = MacUpdateInstaller()
    /// Version -> team for bundles signed ad hoc.
    let teams: [String: String]

    func signature(of app: URL) -> CodeSignatureFacts {
        var facts = base.signature(of: app)
        guard facts.valid, facts.adhoc, let version = SampleApps.version(of: app), let team = teams[version] else {
            return facts
        }
        facts.adhoc = false
        facts.teamID = team
        facts.appleAnchoredTeam = true
        facts.developerID = true
        return facts
    }

    func extractApp(from archive: URL, into folder: URL) async throws -> URL {
        try await base.extractApp(from: archive, into: folder)
    }

    func stage(_ app: URL, at destination: URL) async throws { try await base.stage(app, at: destination) }
    func replace(_ running: URL, with staged: URL) throws { try base.replace(running, with: staged) }
    func canReplace(_ running: URL) -> Bool { base.canReplace(running) }
    func remove(_ url: URL) { base.remove(url) }
}
