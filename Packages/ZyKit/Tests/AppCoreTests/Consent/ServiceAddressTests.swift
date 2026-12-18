import AppCore
import Foundation
import Testing

/// The address rule: https everywhere, plain http only to this Mac, and
/// one normal form per service.
@Suite struct ServiceAddressTests {
    @Test(arguments: [
        "https://api.openai.com/v1",
        "https://my-proxy.example.com:8443/openai",
        "http://localhost:11434/v1",
        "http://127.0.0.1:1234/v1",
        "http://[::1]:8080",
        "HTTP://LOCALHOST/v1",
        "  https://api.deepseek.com  ",
    ])
    func acceptsHTTPSAndLocalPlainHTTP(raw: String) throws {
        _ = try ServiceAddress(raw)
    }

    @Test(arguments: [
        ("http://api.openai.com/v1", ServiceAddress.Problem.plainHTTPNotLocal),
        ("http://192.168.1.20:11434/v1", .plainHTTPNotLocal),
        ("http://127.0.0.2/v1", .plainHTTPNotLocal),
        ("http://localhost.example.com/v1", .plainHTTPNotLocal),
        ("http://127.0.0.1.nip.io/v1", .plainHTTPNotLocal),
        ("http://[::ffff:127.0.0.1]/v1", .plainHTTPNotLocal),
        ("http://0x7f000001/v1", .plainHTTPNotLocal),
        ("http://localhost@evil.example.com/v1", .hasCredentials),
        ("https://user:pass@api.example.com/v1", .hasCredentials),
        ("https://api.example.com/v1?key=abc", .hasQueryOrFragment),
        ("https://api.example.com/v1#x", .hasQueryOrFragment),
        ("ftp://api.example.com/v1", .unsupportedScheme),
        ("ws://localhost/v1", .unsupportedScheme),
        ("file:///etc/passwd", .unsupportedScheme),
        ("api.openai.com/v1", .notAnAddress),
        ("https:///v1", .missingHost),
        ("", .empty),
        ("   ", .empty),
    ])
    func refusesEverythingElse(raw: String, problem: ServiceAddress.Problem) {
        #expect(throws: problem) { try ServiceAddress(raw) }
    }

    @Test func oneNormalFormPerService() throws {
        let forms = [
            "https://API.OpenAI.com/v1", "https://api.openai.com/v1/", "https://api.openai.com:443/v1",
            "https://api.openai.com/v1//",
        ]
        let normalized = try Set(forms.map { try ServiceAddress($0).normalized })
        #expect(normalized == ["https://api.openai.com/v1"])
        #expect(try ServiceAddress("http://[::1]:80/v1").normalized == "http://[::1]/v1")
        #expect(try ServiceAddress("https://api.openai.com:8443/v1").normalized == "https://api.openai.com:8443/v1")
        #expect(try ServiceAddress("https://api.openai.com/v1") != ServiceAddress("https://api.openai.com/v2"))
    }

    @Test func knowsWhatStaysOnThisMac() throws {
        #expect(try ServiceAddress("http://localhost:11434/v1").isOnThisMac)
        #expect(try ServiceAddress("https://[::1]/v1").isOnThisMac)
        #expect(try !ServiceAddress("https://api.openai.com/v1").isOnThisMac)
    }

    @Test func containsOnlyAddressesBelowItsPath() throws {
        let base = try ServiceAddress("https://api.openai.com/v1")
        let inside = ["https://api.openai.com/v1", "https://api.openai.com/v1/responses", "https://API.openai.com:443/v1/models?x=1"]
        for raw in inside { #expect(base.contains(URL(string: raw)!), "\(raw)") }
        let outside = [
            "https://api.openai.com/v10/models", "https://api.openai.com/admin", "http://api.openai.com/v1/models",
            "https://api.openai.com:8443/v1/models", "https://api.openai.com.evil.example/v1/models",
            "https://evil.example/v1/models", "https://api.openai.com/v1/../admin", "https://api.openai.com/v1/%2e%2e/admin",
            "https://api.openai.com/v1/x%2f..%2fadmin", "https://user@api.openai.com/v1/models",
        ]
        for raw in outside { #expect(!base.contains(URL(string: raw)!), "\(raw)") }
        let root = try ServiceAddress("https://api.deepseek.com")
        #expect(root.contains(URL(string: "https://api.deepseek.com/chat/completions")!))
        #expect(!root.contains(URL(string: "https://api.deepseek.com.evil.example/chat/completions")!))
    }
}
