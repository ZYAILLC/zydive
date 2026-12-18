import Foundation

/// An API key or token, opaque everywhere outside this module.
///
/// The app can make one from what the user typed and hand it to
/// `KeychainStore`, and it can show `hint` (the last four characters), but
/// there is no public way to read the value back: no copy, no export, no
/// display. Printing, interpolating, dumping or mirroring a secret gives
/// `<secret>`. Inside this module only the keychain store (to save it) and
/// the provider transport (to put it in the auth header) read
/// `unprotectedValue`; a source check in the tests keeps it that way.
public struct Secret: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public enum Problem: String, Error, Hashable, Sendable {
        case empty
        /// Spaces or line breaks inside the key: likely pasted with other text.
        case whiteSpaceInside = "white_space_inside"
        /// Anything outside printable ASCII; keys and tokens never have it,
        /// and HTTP headers cannot carry it.
        case notPlainText = "not_plain_text"
        case tooLong = "too_long"
    }

    /// The value itself. Read it only to store it or to send it.
    let unprotectedValue: String

    public static let maxLength = 8192

    /// A secret from what the user typed or pasted; surrounding white space
    /// is dropped.
    public init(_ typed: String) throws(Problem) {
        let value = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw .empty }
        guard value.utf8.count <= Self.maxLength else { throw .tooLong }
        for byte in value.utf8 {
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { throw .whiteSpaceInside }
            if byte < 0x21 || byte > 0x7E { throw .notPlainText }
        }
        unprotectedValue = value
    }

    /// What may be shown of it.
    public var hint: KeyHint { KeyHint(of: unprotectedValue) }

    public var description: String { "<secret>" }
    public var debugDescription: String { "<secret>" }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// The part of a key that may be shown: its last four characters, and only
/// for keys long enough that four characters give little away.
public struct KeyHint: Hashable, Sendable, CustomStringConvertible {
    /// nil for keys shorter than `minimumLength`.
    public let lastFour: String?

    public static let minimumLength = 12

    init(of value: String) {
        lastFour = value.count >= Self.minimumLength ? String(value.suffix(4)) : nil
    }

    init(lastFour: String?) {
        self.lastFour = lastFour.flatMap { $0.count == 4 ? $0 : nil }
    }

    /// `••••abcd`, or `••••` when the key is too short to show any of it.
    public var masked: String { "••••" + (lastFour ?? "") }

    public var description: String { masked }
}
