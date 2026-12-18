import Foundation
import Security

/// Why an ID token was not accepted. Codes only: never the token.
public enum IDTokenProblem: String, Error, Hashable, Sendable {
    case malformed
    /// Not RS256 (`none`, HS256, ES256 ... are all refused).
    case algorithm
    /// No `kid`, or no RSA signing key with that `kid` in the key set.
    case unknownKey = "unknown_key"
    /// The key is shorter than 2048 bits.
    case weakKey = "weak_key"
    case signature
    case issuer
    case audience
    case expired
    /// `iat` missing, or later than now.
    case issuedAt = "issued_at"
    case nonce
    case subject
    /// `sid` present but not a non-empty string.
    case session
}

/// The claims the app uses from a validated ID token.
struct IDTokenClaims: Hashable, Sendable {
    let subject: String
    let email: String?
}

/// Validates an ID token from the sign-in server: RS256 only, signature by
/// the key whose `kid` the header names, taken from the server's published
/// key set (never from a URL inside the token); then `iss` equal to the
/// issuer, `aud` containing the client id (and `azp` equal to it when there
/// are several audiences), `exp`, `iat`, the attempt's `nonce`, and a
/// non-empty `sub`.
enum IDTokenVerifier {
    /// Clock drift allowed for `exp` and `iat`, in seconds.
    static let leeway: TimeInterval = 60

    static func verify(
        _ token: String, keySet: Data, issuer: String, clientID: String, nonce: String, now: Date
    ) throws(IDTokenProblem) -> IDTokenClaims {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
            let headerData = Base64URL.decode(String(parts[0])),
            let payloadData = Base64URL.decode(String(parts[1])),
            let signature = Base64URL.decode(String(parts[2])), !signature.isEmpty,
            let header = (try? JSONSerialization.jsonObject(with: headerData)) as? [String: Any],
            let payload = (try? JSONSerialization.jsonObject(with: payloadData)) as? [String: Any]
        else { throw .malformed }

        guard header["alg"] as? String == "RS256" else { throw .algorithm }
        guard let kid = header["kid"] as? String, !kid.isEmpty else { throw .unknownKey }
        let key = try publicKey(in: keySet, kid: kid)
        let signed = Data("\(parts[0]).\(parts[1])".utf8)
        var error: Unmanaged<CFError>?
        guard SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, &error)
        else {
            error?.release()
            throw .signature
        }

        guard payload["iss"] as? String == issuer else { throw .issuer }
        let audiences: [String]
        if let list = payload["aud"] as? [String] {
            audiences = list
        } else if let one = payload["aud"] as? String {
            audiences = [one]
        } else {
            throw .audience
        }
        guard audiences.contains(clientID) else { throw .audience }
        if audiences.count > 1, payload["azp"] as? String != clientID { throw .audience }
        guard let exp = number(payload["exp"]), now.timeIntervalSince1970 < exp + leeway else { throw .expired }
        guard let iat = number(payload["iat"]), iat <= now.timeIntervalSince1970 + leeway else { throw .issuedAt }
        guard payload["nonce"] as? String == nonce else { throw .nonce }
        guard let sub = payload["sub"] as? String, !sub.isEmpty else { throw .subject }
        if let sid = payload["sid"], (sid as? String)?.isEmpty ?? true { throw .session }
        return IDTokenClaims(subject: sub, email: payload["email"] as? String)
    }

    /// The `sub` of a token without checking anything: only to compare a
    /// token from a refresh with the record it would go into.
    static func unverifiedSubject(_ token: String) -> String? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let data = Base64URL.decode(String(parts[1])),
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return payload["sub"] as? String
    }

    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }

    /// The RSA signing key with `kid` from a JWKS document.
    static func publicKey(in keySet: Data, kid: String) throws(IDTokenProblem) -> SecKey {
        guard let object = (try? JSONSerialization.jsonObject(with: keySet)) as? [String: Any],
            let keys = object["keys"] as? [[String: Any]]
        else { throw .unknownKey }
        let matches = keys.filter { k in
            k["kid"] as? String == kid && k["kty"] as? String == "RSA"
                && (k["use"] == nil || k["use"] as? String == "sig")
                && (k["alg"] == nil || k["alg"] as? String == "RS256")
        }
        guard matches.count == 1, let jwk = matches.first,
            let n = (jwk["n"] as? String).flatMap(Base64URL.decode),
            let e = (jwk["e"] as? String).flatMap(Base64URL.decode)
        else { throw .unknownKey }
        let der = DER.sequence([DER.unsignedInteger(n), DER.unsignedInteger(e)])
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error) else {
            error?.release()
            throw .unknownKey
        }
        guard SecKeyGetBlockSize(key) * 8 >= 2048 else { throw .weakKey }
        return key
    }
}

/// Just enough DER to build a PKCS#1 `RSAPublicKey` from a JWK's `n` and `e`.
enum DER {
    static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 {
            bytes.insert(UInt8(v & 0xFF), at: 0)
            v >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func unsignedInteger(_ data: Data) -> Data {
        var bytes = Array(data.drop { $0 == 0 })
        if bytes.isEmpty { bytes = [0] }
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return Data([0x02] + length(bytes.count) + bytes)
    }

    static func sequence(_ items: [Data]) -> Data {
        let body = items.reduce(Data(), +)
        return Data([0x30] + length(body.count)) + body
    }
}
