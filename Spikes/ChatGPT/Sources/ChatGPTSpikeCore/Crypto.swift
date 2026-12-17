import CryptoKit
import Foundation
import Security

public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ s: String) -> Data? {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }
}

public enum RandomValue {
    public static func token(bytes: Int = 32) -> String {
        var data = Data(count: bytes)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return Base64URL.encode(data)
    }
}

/// PKCE (RFC 7636) with S256.
public struct PKCE: Sendable {
    public let verifier: String
    public let challenge: String

    public init(verifier: String = RandomValue.token(bytes: 48)) {
        self.verifier = verifier
        self.challenge = Base64URL.encode(Data(SHA256.hash(data: Data(verifier.utf8))))
    }
}

public enum IDTokenError: Error, CustomStringConvertible, Equatable {
    case malformed, unsupportedAlgorithm(String), unknownKey, badSignature
    case wrongIssuer, wrongAudience, expired, wrongNonce, missingSubject, subjectChanged

    public var code: String {
        switch self {
        case .malformed: "id_token_malformed"
        case .unsupportedAlgorithm: "id_token_bad_alg"
        case .unknownKey: "id_token_unknown_key"
        case .badSignature: "id_token_bad_signature"
        case .wrongIssuer: "id_token_wrong_issuer"
        case .wrongAudience: "id_token_wrong_audience"
        case .expired: "id_token_expired"
        case .wrongNonce: "id_token_wrong_nonce"
        case .missingSubject: "id_token_missing_sub"
        case .subjectChanged: "id_token_subject_changed"
        }
    }

    public var description: String { code }
}

public struct IDTokenClaims: Sendable {
    public let sub: String
    public let email: String?
}

/// RS256 ID-token validation against a JWKS, using the Security framework.
public enum IDTokenValidator {
    public static func validate(
        _ token: String, jwks: Data, issuer: String, clientID: String, nonce: String,
        now: Date = Date(), leeway: TimeInterval = 60
    ) throws -> IDTokenClaims {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let headerData = Base64URL.decode(String(parts[0])),
              let payloadData = Base64URL.decode(String(parts[1])),
              let signature = Base64URL.decode(String(parts[2])),
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              let payload = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
        else { throw IDTokenError.malformed }

        let alg = header["alg"] as? String ?? ""
        guard alg == "RS256" else { throw IDTokenError.unsupportedAlgorithm(alg) }
        let kid = header["kid"] as? String
        let key = try rsaKey(from: jwks, kid: kid)
        let signed = Data("\(parts[0]).\(parts[1])".utf8)
        var error: Unmanaged<CFError>?
        guard SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, &error) else {
            error?.release()
            throw IDTokenError.badSignature
        }

        guard payload["iss"] as? String == issuer else { throw IDTokenError.wrongIssuer }
        let aud: [String] = (payload["aud"] as? [String]) ?? [(payload["aud"] as? String) ?? ""]
        guard aud.contains(clientID) else { throw IDTokenError.wrongAudience }
        if aud.count > 1, let azp = payload["azp"] as? String, azp != clientID { throw IDTokenError.wrongAudience }
        guard let exp = (payload["exp"] as? NSNumber)?.doubleValue, now.timeIntervalSince1970 < exp + leeway else {
            throw IDTokenError.expired
        }
        guard payload["nonce"] as? String == nonce else { throw IDTokenError.wrongNonce }
        guard let sub = payload["sub"] as? String, !sub.isEmpty else { throw IDTokenError.missingSubject }
        return IDTokenClaims(sub: sub, email: payload["email"] as? String)
    }

    static func rsaKey(from jwks: Data, kid: String?) throws -> SecKey {
        guard let obj = try? JSONSerialization.jsonObject(with: jwks) as? [String: Any],
              let keys = obj["keys"] as? [[String: Any]] else { throw IDTokenError.unknownKey }
        let candidates = keys.filter { k in
            (k["kty"] as? String) == "RSA"
                && ((k["alg"] as? String) ?? "RS256") == "RS256"
                && ((k["use"] as? String) ?? "sig") == "sig"
                && (kid == nil || (k["kid"] as? String) == kid)
        }
        guard candidates.count == 1 || (kid != nil && !candidates.isEmpty),
              let jwk = candidates.first,
              let n = (jwk["n"] as? String).flatMap(Base64URL.decode),
              let e = (jwk["e"] as? String).flatMap(Base64URL.decode)
        else { throw IDTokenError.unknownKey }
        let der = DER.sequence([DER.unsignedInteger(n), DER.unsignedInteger(e)])
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, &error) else {
            error?.release()
            throw IDTokenError.unknownKey
        }
        return key
    }
}

/// Just enough DER to build a PKCS#1 RSAPublicKey.
enum DER {
    static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func unsignedInteger(_ data: Data) -> Data {
        var bytes = Array(data.drop(while: { $0 == 0 }))
        if bytes.isEmpty { bytes = [0] }
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return Data([0x02] + length(bytes.count) + bytes)
    }

    static func sequence(_ items: [Data]) -> Data {
        let body = items.reduce(Data(), +)
        return Data([0x30] + length(body.count)) + body
    }
}
