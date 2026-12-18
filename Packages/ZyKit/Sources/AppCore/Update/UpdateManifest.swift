// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What a release promises, signed with the release key: which app, which
/// version, for which macOS, where the archive is, and its exact size,
/// SHA-256 and developer team. Written by `scripts/release/update_manifest.py`.
public struct UpdateManifest: Equatable, Sendable {
    public static let schema = 1
    /// The download is a zip of the app (`ditto -c -k --keepParent`); at most 2 GiB.
    public static let maxArchiveSize: Int64 = 2 * 1024 * 1024 * 1024

    /// Bundle identifier of the app the release is for.
    public var app: String
    public var version: UpdateVersion
    public var minimumSystem: SystemVersion
    public var url: URL
    public var size: Int64
    /// Lowercase hex.
    public var sha256: String
    /// The Developer ID team that signed the app.
    public var teamID: String
    /// Publication date as written (`2026-12-19`), shown only.
    public var published: String
    public var notesURL: URL

    public init(
        app: String, version: UpdateVersion, minimumSystem: SystemVersion, url: URL, size: Int64, sha256: String,
        teamID: String, published: String, notesURL: URL
    ) {
        self.app = app
        self.version = version
        self.minimumSystem = minimumSystem
        self.url = url
        self.size = size
        self.sha256 = sha256
        self.teamID = teamID
        self.published = published
        self.notesURL = notesURL
    }

    static let keys: Set<String> = [
        "schema", "app", "version", "minimum_system", "url", "size", "sha256", "team_id", "published", "notes_url",
    ]

    private struct Raw: Decodable {
        var schema: Int
        var app: String
        var version: String
        var minimum_system: String
        var url: String
        var size: Int64
        var sha256: String
        var team_id: String
        var published: String
        var notes_url: String
    }

    /// Reads the signed manifest bytes. Exactly the schema 1 fields with the
    /// right types and forms; anything else is `badManifest`. Call only on
    /// bytes whose signature has been checked (`UpdateEnvelope.verifiedManifest`).
    public static func parse(_ data: Data) throws(UpdateFailure) -> UpdateManifest {
        guard UpdateEnvelope.hasExactKeys(data, keys),
            let raw = try? JSONDecoder().decode(Raw.self, from: data),
            raw.schema == schema,
            isBundleID(raw.app),
            let version = UpdateVersion(raw.version),
            let minimum = SystemVersion(raw.minimum_system),
            let url = URL(string: raw.url), url.scheme != nil, url.host() != nil,
            url.pathExtension.lowercased() == "zip",
            (1...maxArchiveSize).contains(raw.size),
            raw.sha256.count == 64, raw.sha256.allSatisfy({ $0.isASCII && ($0.isNumber || ("a"..."f").contains($0)) }),
            isTeamID(raw.team_id),
            !raw.published.isEmpty, raw.published.count <= 40,
            let notes = URL(string: raw.notes_url), notes.scheme == "https"
        else { throw .badManifest }
        return UpdateManifest(
            app: raw.app, version: version, minimumSystem: minimum, url: url, size: raw.size, sha256: raw.sha256,
            teamID: raw.team_id, published: raw.published, notesURL: notes)
    }

    /// A team identifier: ten upper-case letters and digits.
    public static func isTeamID(_ text: String) -> Bool {
        text.count == 10 && text.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
    }

    static func isBundleID(_ text: String) -> Bool {
        (1...155).contains(text.count)
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
    }
}

/// `latest.json`: the manifest's exact bytes (as a JSON string) and the
/// Ed25519 signature over `signingContext` + those bytes.
public struct UpdateEnvelope: Equatable, Sendable {
    /// Separates these signatures from anything else the key might sign.
    public static let signingContext = Data("app-update-manifest/1\n".utf8)
    /// `latest.json` is small; anything larger is refused before parsing.
    public static let maxSize = 64 * 1024

    public let manifest: Data
    public let signature: Data

    /// The bytes the signature covers.
    public var signedMessage: Data { Self.signingContext + manifest }

    private struct Raw: Decodable {
        var schema: Int
        var manifest: String
        var signature: String
    }

    public static func parse(_ data: Data) throws(UpdateFailure) -> UpdateEnvelope {
        guard data.count <= maxSize else { throw .tooLarge }
        guard hasExactKeys(data, ["schema", "manifest", "signature"]),
            let raw = try? JSONDecoder().decode(Raw.self, from: data), raw.schema == UpdateManifest.schema,
            let signature = Data(base64Encoded: raw.signature), signature.count == 64
        else { throw .badManifest }
        return UpdateEnvelope(manifest: Data(raw.manifest.utf8), signature: signature)
    }

    /// The manifest, once the signature verifies with one of `keys`. The
    /// manifest's content is not looked at before that.
    public func verifiedManifest(keys: [Data], verifier: any UpdateSignatureVerifying) throws(UpdateFailure)
        -> UpdateManifest
    {
        guard !keys.isEmpty else { throw .noKey }
        let message = signedMessage
        guard keys.contains(where: { verifier.isValid(signature: signature, message: message, publicKey: $0) }) else {
            throw .badSignature
        }
        return try UpdateManifest.parse(manifest)
    }

    static func hasExactKeys(_ data: Data, _ keys: Set<String>) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return Set(object.keys) == keys
    }
}

/// Checks an Ed25519 signature (CryptoKit in MacBridge; fakes in tests).
public protocol UpdateSignatureVerifying: Sendable {
    func isValid(signature: Data, message: Data, publicKey: Data) -> Bool
}
