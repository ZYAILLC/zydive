import Foundation
import Testing

/// The consent gate cannot be bypassed by construction: only the transport
/// can make a `ClearedRequest`, a wire sends nothing else, only the wire
/// file touches the network, and only the keychain and the transport read
/// a key's value. These checks read the sources, so a new adapter that
/// opens its own connection fails the tests.
@Suite struct SingleExitTests {
    static let sources = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Sources")

    /// Network APIs that send requests.
    static let networkPattern = try! NSRegularExpression(
        pattern: #"\bURLSession\b|\bNSURLConnection\b|\bNWConnection\s*\(|\bCFStream|\bCFHTTPMessage|\bURLSessionWebSocketTask\b|\.webSocketTask\b"#)
    static let clearedPattern = try! NSRegularExpression(pattern: #"\bClearedRequest\s*\("#)
    static let secretPattern = try! NSRegularExpression(pattern: #"\bunprotectedValue\b"#)

    /// `(file, line)` of every match outside comments in the Swift files under `folder`.
    static func uses(_ pattern: NSRegularExpression, under folder: String) throws -> [String] {
        let root = sources.appending(path: folder)
        var found: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        for file in files {
            let rel = String(file.path.dropFirst(root.path.count + 1))
            for (n, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                let code = stripComment(line)
                if pattern.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil {
                    found.append("\(rel):\(n + 1)")
                }
            }
        }
        return found.sorted()
    }

    /// The line without a `//` comment outside string literals.
    static func stripComment(_ line: String) -> String {
        var inString = false
        var previous: Character = " "
        var out = ""
        var iterator = line.makeIterator()
        while let c = iterator.next() {
            if c == "\"" && previous != "\\" { inString.toggle() }
            if !inString && c == "/" && previous == "/" {
                out.removeLast()
                return out
            }
            out.append(c)
            previous = c
        }
        return out
    }

    @Test func theScannerFindsCodeAndIgnoresComments() {
        let code = "let s = URLSession.shared // and URLSession in a comment"
        #expect(Self.networkPattern.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil)
        #expect(Self.stripComment("/// Uses URLSession.shared") == "")
        #expect(Self.stripComment("let x = \"a//b\" // c") == "let x = \"a//b\" ")
    }

    @Test func onlyTheWireTouchesTheNetwork() throws {
        let providers = try Self.uses(Self.networkPattern, under: "Providers")
        #expect(!providers.isEmpty, "the scan found the wire itself")
        #expect(providers.allSatisfy { $0.hasPrefix("Vendors/URLSessionWire.swift:") }, "\(providers)")
        #expect(try Self.uses(Self.networkPattern, under: "AgentHost").isEmpty)
        #expect(try Self.uses(Self.networkPattern, under: "AppCore").isEmpty)
    }

    @Test func onlyTheTransportClearsRequests() throws {
        let found = try Self.uses(Self.clearedPattern, under: "Providers")
        #expect(!found.isEmpty)
        #expect(found.allSatisfy { $0.hasPrefix("Vendors/ProviderTransport.swift:") }, "\(found)")
        #expect(try Self.uses(Self.clearedPattern, under: "AgentHost").isEmpty)
    }

    @Test func onlyTheKeychainAndTheTransportReadAKey() throws {
        let allowed = ["Keychain/Secret.swift:", "Keychain/KeychainStore.swift:", "Vendors/ProviderTransport.swift:"]
        let found = try Self.uses(Self.secretPattern, under: "Providers")
        #expect(found.allSatisfy { use in allowed.contains { use.hasPrefix($0) } }, "\(found)")
        #expect(try Self.uses(Self.secretPattern, under: "AgentHost").isEmpty)
    }
}
