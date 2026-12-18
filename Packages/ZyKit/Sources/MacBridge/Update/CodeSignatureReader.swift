// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation
import Security

/// Reads a bundle's code signature with the Security framework.
public struct CodeSignatureReader: Sendable {
    public init() {}

    /// Strict validation (every architecture, all nested code), then the
    /// signing identifier, team and flags, then whether the signature chains
    /// to an Apple-issued certificate of that team, and whether that is a
    /// Developer ID Application certificate.
    public func facts(of bundle: URL) -> CodeSignatureFacts {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code else {
            return .unsigned
        }
        let valid = Self.satisfies(code, requirement: nil)
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
            let dict = info as? [String: Any]
        else { return .unsigned }
        let identifier = dict[kSecCodeInfoIdentifier as String] as? String
        let team = (dict[kSecCodeInfoTeamIdentifier as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let flags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let adhoc = flags & SecCodeSignatureFlags.adhoc.rawValue != 0
        var anchored = false
        var developerID = false
        if valid, !adhoc, let team, let text = Self.teamRequirement(team: team) {
            anchored = Self.satisfies(code, requirement: text)
            if anchored, let did = Self.developerIDRequirement(team: team) {
                developerID = Self.satisfies(code, requirement: did)
            }
        }
        return CodeSignatureFacts(
            valid: valid, identifier: identifier, teamID: team, adhoc: adhoc, appleAnchoredTeam: anchored,
            developerID: developerID)
    }

    /// An Apple-issued certificate whose subject's organizational unit is
    /// `team`. Nil for anything but a 10-character team identifier, so
    /// nothing can be injected into the requirement text.
    public static func teamRequirement(team: String) -> String? {
        guard UpdateManifest.isTeamID(team) else { return nil }
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// A Developer ID Application certificate (Developer ID intermediate and
    /// leaf markers) of `team`.
    public static func developerIDRequirement(team: String) -> String? {
        guard let base = teamRequirement(team: team) else { return nil }
        return base + " and certificate 1[field.1.2.840.113635.100.6.2.6] "
            + "and certificate leaf[field.1.2.840.113635.100.6.1.13]"
    }

    static func satisfies(_ code: SecStaticCode, requirement text: String?) -> Bool {
        var requirement: SecRequirement?
        if let text {
            guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return false }
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
