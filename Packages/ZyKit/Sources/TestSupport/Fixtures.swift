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

/// Tests that open windows, post real mouse or keyboard events, or capture
/// the screen get in the way of whoever is using the Mac, so they run only
/// when `ZY_LIVE_TESTS=1` is set on purpose (for example
/// `ZY_LIVE_TESTS=1 scripts/e2e.sh`). Having the permissions is not enough.
public enum LiveTests {
    public static let switchName = "ZY_LIVE_TESTS"

    /// Whether live tests were asked for in this test process.
    public static var allowed: Bool {
        ProcessInfo.processInfo.environment[switchName] == "1"
    }

    /// The reason a live test is skipped, or nil when live tests may run.
    public static var offReason: String? {
        allowed ? nil : "live tests are off (set \(switchName)=1 to run tests that open windows, post input or capture the screen)"
    }

    /// True when live tests may run; otherwise prints a SKIPPED line for `test`.
    public static func ready(_ test: String) -> Bool {
        if let reason = offReason {
            printSkipped(test, reason: reason)
            return false
        }
        return true
    }
}
