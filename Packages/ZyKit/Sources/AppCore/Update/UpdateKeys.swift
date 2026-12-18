import Foundation

/// The public keys that may sign update manifests, compiled into the app.
///
/// The private key stays with the releaser, in a file outside the
/// repository (`scripts/release/update_manifest.py keygen`). With no key
/// listed, the app cannot verify updates, so it never looks for them and
/// sends nothing.
public enum UpdateKeys {
    /// Base64 Ed25519 public keys (32 bytes each). A second entry lets a new
    /// key take over: releases signed with either verify.
    public static let trusted: [String] = []

    /// The keys as raw bytes; entries that are not 32-byte base64 are left out.
    public static func decode(_ list: [String]) -> [Data] {
        list.compactMap { Data(base64Encoded: $0) }.filter { $0.count == 32 }
    }
}
