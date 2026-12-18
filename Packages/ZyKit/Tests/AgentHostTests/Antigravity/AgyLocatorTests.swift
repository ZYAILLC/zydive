import AppCore
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// Finding agy and asking whether the user is signed in (with the fake agy).
@Suite(.serialized) struct AgyLocatorTests {
    static let home = URL(filePath: "/Users/someone")

    @Test func theUsersPathComesFirstThenTheUsualFolders() {
        let l = AgyLocator(home: Self.home, userPath: "/custom/agy", isExecutable: { _ in false }, shellLookup: { nil })
        #expect(l.candidates == ["/custom/agy", "/Users/someone/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"])
        #expect(AgyLocator(home: Self.home, userPath: "relative/agy", isExecutable: { _ in false }, shellLookup: { nil })
            .candidates.first == "/Users/someone/.local/bin/agy")
    }

    @Test func theFirstExecutableWinsAndTheLoginShellIsAskedLast() async {
        let asked = Locked(0)
        let found = AgyLocator(
            home: Self.home, userPath: nil, isExecutable: { $0 == "/opt/homebrew/bin/agy" || $0 == "/usr/local/bin/agy" },
            shellLookup: {
                asked.withLock { $0 += 1 }
                return "/elsewhere/agy"
            })
        #expect(await found.locate() == "/opt/homebrew/bin/agy")
        #expect(asked.withLock { $0 } == 0)

        let fromShell = AgyLocator(
            home: Self.home, userPath: nil, isExecutable: { $0 == "/elsewhere/agy" }, shellLookup: { "/elsewhere/agy" })
        #expect(await fromShell.locate() == "/elsewhere/agy")
    }

    @Test func theShellsAnswerMustBeAnExecutableNamedAgy() async {
        for answer in ["/bin/sh", "agy", "/missing/agy", ""] as [String] {
            let l = AgyLocator(
                home: Self.home, userPath: nil, isExecutable: { $0 == "/bin/sh" }, shellLookup: { answer })
            #expect(await l.locate() == nil, "\(answer)")
        }
    }

    @Test func signedInSignedOutAndNoAnswer() async throws {
        let fake = try FakeAgyHome()
        defer { fake.remove() }
        var env = fake.environment
        env["FAKE_AGY_LOGIN"] = "in"
        #expect(await AgyLocator.loginStatus(agy: fake.agy, environment: env) == .signedIn)
        env["FAKE_AGY_LOGIN"] = "out"
        #expect(await AgyLocator.loginStatus(agy: fake.agy, environment: env) == .signedOut)
        env["FAKE_AGY_LOGIN"] = "hang"
        #expect(await AgyLocator.loginStatus(agy: fake.agy, environment: env, timeout: 0.5) == .unknown)
        #expect(await AgyLocator.loginStatus(agy: fake.root.appending(path: "none").path, environment: env) == .unknown)
        #expect(fake.records("login").count == 3)
    }

    @Test func prepareFindsAgyAndChecksTheSignIn() async throws {
        let fake = try FakeAgyHome()
        defer { fake.remove() }
        let rig = MCPRig()
        defer { Task { await rig.finish() } }
        let locator = AgyLocator(home: fake.home, userPath: fake.agy)
        let host = AgyHost(options: fake.options(rig: rig), access: rig.host)
        #expect(await host.prepare(locator) == .success(fake.agy))
        var out = fake.options(rig: rig)
        out.environment["FAKE_AGY_LOGIN"] = "out"
        #expect(await AgyHost(options: out, access: rig.host).prepare(locator) == .failure(.signedOut))
        let none = AgyLocator(home: fake.home, userPath: nil, isExecutable: { _ in false }, shellLookup: { nil })
        #expect(await host.prepare(none) == .failure(.notInstalled))
    }
}
