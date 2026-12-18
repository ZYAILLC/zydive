import CryptoKit
import Foundation
import Security

/// Base64url without padding (RFC 4648 §5), as OAuth and JWTs use it.
enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// nil for text outside the base64url alphabet.
    static func decode(_ text: String) -> Data? {
        guard text.utf8.allSatisfy({ isAlphabet($0) }) else { return nil }
        var b = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }

    private static func isAlphabet(_ c: UInt8) -> Bool {
        (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) || c == 0x2D || c == 0x5F
    }
}

/// Fresh random values for `state`, `nonce` and the PKCE verifier.
enum RandomValue {
    /// `bytes` random bytes from the system generator, base64url.
    static func token(bytes: Int = 32) -> String {
        var data = Data(count: bytes)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        // Without a working random generator no sign-in may start.
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return Base64URL.encode(data)
    }
}

/// PKCE (RFC 7636) with S256, the only method the sign-in server supports.
struct PKCE: Sendable {
    let verifier: String
    let challenge: String

    /// 48 random bytes: a 64-character verifier (43–128 allowed).
    init(verifier: String = RandomValue.token(bytes: 48)) {
        self.verifier = verifier
        challenge = Self.challenge(for: verifier)
    }

    static func challenge(for verifier: String) -> String {
        Base64URL.encode(Data(SHA256.hash(data: Data(verifier.utf8))))
    }
}

/// Form encoding (`application/x-www-form-urlencoded`) and URL queries with
/// every character outside the unreserved set percent-encoded.
enum FormEncoding {
    static let unreserved: CharacterSet = {
        var s = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        s.insert(charactersIn: "-._~")
        return s
    }()

    static func encode(_ fields: [(String, String)]) -> String {
        fields.map { name, value in
            // Encoding to the unreserved set never fails for valid strings.
            "\(name.addingPercentEncoding(withAllowedCharacters: unreserved)!)=\(value.addingPercentEncoding(withAllowedCharacters: unreserved)!)"
        }.joined(separator: "&")
    }
}
