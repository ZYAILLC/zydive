// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// An app version as released: MAJOR.MINOR.PATCH and nothing else (no "v",
/// no suffix, no leading zeros, at most six digits each).
public struct UpdateVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(_ text: String) {
        guard let parts = Self.numbers(text, count: 3...3, digits: 6) else { return nil }
        self.init(major: parts[0], minor: parts[1], patch: parts[2])
    }

    public static func < (a: UpdateVersion, b: UpdateVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    /// Dot-separated decimal numbers without signs, spaces or leading zeros.
    static func numbers(_ text: String, count: ClosedRange<Int>, digits: Int) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard count.contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= digits, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                part == "0" || !part.hasPrefix("0"), let n = Int(part)
            else { return nil }
            numbers.append(n)
        }
        return numbers
    }
}

/// A macOS version such as `26.0` or `26.1.2` (missing parts count as 0).
public struct SystemVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int = 0, patch: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(_ text: String) {
        guard let parts = UpdateVersion.numbers(text, count: 1...3, digits: 3) else { return nil }
        self.init(major: parts[0], minor: parts.count > 1 ? parts[1] : 0, patch: parts.count > 2 ? parts[2] : 0)
    }

    /// The macOS this process runs on.
    public static var current: SystemVersion {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return SystemVersion(major: v.majorVersion, minor: v.minorVersion, patch: v.patchVersion)
    }

    public static func < (a: SystemVersion, b: SystemVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }

    public var description: String { "\(major).\(minor).\(patch)" }
}
