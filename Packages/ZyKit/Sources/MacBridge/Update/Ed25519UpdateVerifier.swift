import AppCore
import CryptoKit
import Foundation

/// Checks update manifest signatures with CryptoKit's Ed25519.
public struct Ed25519UpdateVerifier: UpdateSignatureVerifying {
    public init() {}

    public func isValid(signature: Data, message: Data, publicKey: Data) -> Bool {
        guard signature.count == 64, let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else {
            return false
        }
        return key.isValidSignature(signature, for: message)
    }
}
