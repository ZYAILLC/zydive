import AppCore
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// No login item, no system shortcuts.
@MainActor
final class QuietSystem: SettingsSystem {
    var opensAtLogin: Bool { false }
    func setOpensAtLogin(_ on: Bool) -> Bool { false }
    func shortcutState() -> SystemShortcutState { SystemShortcutState(symbolicHotKeys: nil, keyboardSources: 1) }
}

/// Hands the "other AI tools" effect to the service, as the app's effect
/// router does; records the calls it started so a test can wait for them.
@MainActor
final class OtherToolsSink: SettingsEffectSink {
    var tools: OtherToolsModel?
    private(set) var pending: [Task<Void, Never>] = []

    func apply(_ effect: SettingsEffect) -> [ShortcutNotice] {
        if case .otherAITools(let on) = effect, let tools {
            pending.append(Task { await tools.apply(enabled: on) })
        }
        return []
    }

    func settle() async {
        for t in pending { await t.value }
    }
}

/// "Other AI tools" in Safety and privacy, through the settings model to
/// the real MCP service on its socket.
@MainActor @Suite(.serialized) struct OtherToolsSettingsTests {
    @MainActor struct Page {
        let rig: MCPRig
        let sink: OtherToolsSink
        let settings: SettingsModel
        let tools: OtherToolsModel

        init() async {
            rig = MCPRig()
            await rig.runner.attachStopSwitch()
            await rig.host.attach(rig.stopSwitch)
            sink = OtherToolsSink()
            tools = OtherToolsModel(host: rig.host, helperPath: "/Applications/Example.app/Contents/MacOS/helper")
            sink.tools = tools
            settings = SettingsModel(
                store: SettingsStore(backend: MemorySettingsBackend()), reactor: SettingsReactor(sink: sink),
                system: QuietSystem())
            await sink.settle()
        }
    }

    /// Runs `body` on a fresh page and always shuts the service down after.
    func withPage(_ body: (Page) async throws -> Void) async throws {
        let page = await Page()
        do {
            try await body(page)
        } catch {
            await page.rig.finish()
            throw error
        }
        await page.rig.finish()
    }

    @Test func offByDefaultAndTurningOnNeedsTheNoticeFirst() async throws {
        try await withPage { page in
            let rig = page.rig
            #expect(!page.settings.settings.otherAIToolsEnabled)
            #expect(!page.tools.enabled)
            #expect(await !rig.host.isListening, "nothing listens until the user turns it on")
            // Turning on shows what the tools can do first; nothing changes yet.
            guard case .needsConfirmation(let lines) = page.settings.setOtherAIToolsEnabled(true) else {
                Issue.record("turning on applied without the notice")
                return
            }
            #expect(lines == OtherAITools.onNotice)
            #expect(lines.map(\.key).contains("settings.safety.otherTools.onNotice.asks"))
            await page.sink.settle()
            #expect(await !rig.host.isListening)
            // The user's own "Turn on": saved, and the service listens.
            page.settings.confirmOtherAIToolsOn()
            await page.sink.settle()
            #expect(page.settings.store.current.otherAIToolsEnabled)
            #expect(page.tools.enabled)
            #expect(await rig.host.isListening)
        }
    }

    @Test func aTokenMadeOnThePageConnectsAToolUntilItIsRevoked() async throws {
        try await withPage { page in
            let rig = page.rig
            page.settings.confirmOtherAIToolsOn()
            await page.sink.settle()
            let made = try #require(await page.tools.issue(name: "Claude Code"))
            #expect(made.token.hasPrefix(AccessTokens.prefix))
            #expect(page.tools.newToken == made, "shown once, right after it was made")
            #expect(made.configuration.contains(made.token))
            #expect(made.configuration.contains("/Applications/Example.app/Contents/MacOS/helper"))
            #expect(made.configuration.contains(MCPProtocol.tokenVariable))
            #expect(!page.tools.configuration().contains(made.token), "the page's own entry has a placeholder")
            page.tools.dismissNewToken()
            #expect(page.tools.newToken == nil)
            #expect(page.tools.tokens.map(\.label) == ["Claude Code"])
            #expect(!(rig.vault.storedBytes.range(of: Data(made.token.utf8)) != nil), "only a digest is kept")

            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: made.token)
            let list = await client.reply(client.send("tools/list", modern: true))
            #expect(list?.result != nil)
            await page.tools.refresh()
            #expect(page.tools.clients.map(\.label) == ["Claude Code"], "listed while connected")

            await page.tools.revoke(made.info.id)
            #expect(page.tools.tokens.isEmpty)
            #expect(await realTimeUntil { @Sendable in client.ended }, "a revoked token's tool is cut off")
            let again = try MiniClient(path: rig.socketPath)
            again.hello(token: made.token)
            let refused = await again.reply(again.send("tools/list", modern: true))
            #expect(refused?.result == nil, "a revoked token is refused")
        }
    }

    @Test func turningItOffCutsConnectedToolsOff() async throws {
        try await withPage { page in
            let rig = page.rig
            page.settings.confirmOtherAIToolsOn()
            await page.sink.settle()
            let made = try #require(await page.tools.issue(name: "Codex"))
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: made.token)
            #expect(await client.reply(client.send("tools/list", modern: true))?.result != nil)
            #expect(page.settings.setOtherAIToolsEnabled(false) == .applied, "turning off needs no notice")
            await page.sink.settle()
            #expect(!page.tools.enabled)
            #expect(await realTimeUntil { @Sendable in client.ended })
            #expect(await !rig.host.isListening)
            #expect(page.tools.tokens.map(\.label) == ["Codex"], "tokens stay for next time")
        }
    }

    @Test func aBadNameIsRefusedAndSaid() async throws {
        try await withPage { page in
            #expect(await page.tools.issue(name: "   ") == nil)
            #expect(page.tools.problem == .badName)
            #expect(await page.tools.issue(name: String(repeating: "x", count: 41)) == nil)
            #expect(page.tools.tokens.isEmpty)
        }
    }

    @Test func theEntryToPasteIsValidJSONWithTheHelperAndTheTokenVariable() throws {
        let text = OtherToolsModel.configuration(helperPath: "/x/helper", token: "zyd_abc")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let servers = try #require(object["mcpServers"] as? [String: Any])
        let entry = try #require(servers[Brand.slug] as? [String: Any])
        #expect(entry["command"] as? String == "/x/helper")
        #expect((entry["env"] as? [String: String])?[MCPProtocol.tokenVariable] == "zyd_abc")
    }
}
