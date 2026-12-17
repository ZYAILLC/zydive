import Foundation

/// Access to the shared `Tests/fixtures` folder, which SwiftPM copies into
/// every test bundle. Pass the test target's own `Bundle.module`.
public enum Fixtures {
    public struct Missing: Error, CustomStringConvertible {
        public let path: String
        public var description: String { "fixture not found: \(path)" }
    }

    /// The `fixtures` folder inside `bundle`.
    public static func directory(in bundle: Bundle) throws -> URL {
        guard let url = bundle.url(forResource: "fixtures", withExtension: nil) else {
            throw Missing(path: "fixtures")
        }
        return url
    }

    /// A file or folder below `fixtures`, for example `"l10n"` or `"gate.json"`.
    public static func url(_ relativePath: String, in bundle: Bundle) throws -> URL {
        let url = try directory(in: bundle).appending(path: relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { throw Missing(path: relativePath) }
        return url
    }

    public static func data(_ relativePath: String, in bundle: Bundle) throws -> Data {
        try Data(contentsOf: url(relativePath, in: bundle))
    }
}

/// Prints a clearly visible SKIPPED line for tests that cannot run here (for
/// example without Screen Recording permission). Use together with a
/// disabled trait so the test is reported as skipped, never as passed.
public func printSkipped(_ test: String, reason: String) {
    print("SKIPPED \(test): \(reason)")
}
