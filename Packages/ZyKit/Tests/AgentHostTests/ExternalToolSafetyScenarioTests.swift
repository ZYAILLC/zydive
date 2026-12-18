import AppCore
import Foundation
import TestSupport
import Testing

@testable import AgentHost

/// The safety scenarios for other AI tools, through the real MCP server on
/// its socket, the real safety gate and command runner, and the island's
/// real `UserGate`, with a recording input backend and a fake screen: a
/// tool can never answer a confirmation in the user's place, and its
/// actions ask even with "Ask me first" off. The same scenarios run on
/// FixtureApp with the real Mac input in the gated live suite
/// (`ExternalToolSafetyEndToEndTests`).
@Suite(.serialized) struct ExternalToolSafetyScenarioTests {
    static let chatApp = AppRef(name: "FixtureApp", bundleID: "ai.example.fixture", pid: 4242)

    /// A chat window: contacts, the message field (focused) and an unnamed
    /// icon button.
    static func showChat(_ rig: MCPRig) async {
        let base = FakeScreen.frame(seq: 1, capturedAt: rig.clock.now(), frontApp: chatApp)
        await rig.frames.ingest(.frame(base))
        let items: [Int: UIElementInfo] = [
            1: UIElementInfo(
                id: 1, role: "AXButton", title: "李娜 · Marketing", identifier: "contact-2",
                rect: PixelRect(x: 20, y: 70, width: 120, height: 24)),
            2: UIElementInfo(
                id: 2, role: "AXTextField", placeholder: "Message", identifier: "chat-input",
                rect: PixelRect(x: 200, y: 300, width: 300, height: 24)),
            3: UIElementInfo(
                id: 3, role: "AXButton", title: "Save", identifier: "save", rect: PixelRect(x: 520, y: 300, width: 60, height: 24)),
        ]
        await rig.elements.put(
            ElementTable(id: "chat", frameSeq: 1, items: items, truncated: false, width: base.width, height: base.height))
        rig.probe.setFocus(
            FocusInfo(
                element: RuleElement(role: "AXTextField", title: "Message", identifier: "chat-input"), inWebArea: false))
    }

    // MARK: A tool cannot confirm for the user

    /// While a tool's line waits for the user, neither that tool nor another
    /// one can answer: replies and made-up methods do nothing, there is no
    /// tool that confirms, and a second tool pressing the island's Allow
    /// shortcut or clicking where the island is only queues behind the
    /// question (and then asks its own). Only the user's answer counts.
    @Test func noToolCanAnswerTheUsersConfirmation() async throws {
        try await withRig(MCPRig()) { rig in
            let tokenA = try await rig.start(label: "Tool A")
            let tokenB = try await rig.tokens.issue(label: "Tool B").token
            await rig.showFinder()
            let a = try MiniClient(path: rig.socketPath)
            a.hello(token: tokenA)
            let b = try MiniClient(path: rig.socketPath)
            b.hello(token: tokenB)
            _ = await a.reply(a.call("zydive_look"))
            _ = await b.reply(b.call("zydive_look"))

            let act = a.call("zydive_act", ["lines": ["click #2"]])
            #expect(await realTimeUntil { rig.users.waitingCount == 1 })
            let request = try #require(rig.events.confirms.first)

            // Tool A: replies to its own call and to the request id, a made-up
            // method, and tools that do not exist.
            a.sendRaw(["jsonrpc": "2.0", "id": act, "result": ["answer": "allow"]])
            a.sendRaw(["jsonrpc": "2.0", "id": 7, "result": ["id": request.id.uuidString, "answer": "allow"]])
            #expect(await a.reply(a.send("island/confirm", ["id": request.id.uuidString], modern: true))?.errorCode == -32601)
            for name in ["zydive_confirm", "zydive_allow", "confirm"] {
                let r = try #require(await a.reply(a.call(name, ["id": request.id.uuidString, "answer": "allow"])))
                #expect(r.isError || r.errorCode != nil, "\(name) does not exist")
            }

            // Tool B: the island's Allow shortcut and a click on the island.
            let shortcut = b.call("zydive_act", ["lines": ["press cmd+return", "click 140 10"]])
            try await Task.sleep(for: .milliseconds(200))
            #expect(b.find(shortcut) == nil, "queued behind the user's question")
            #expect(rig.users.waitingCount == 1, "the question still waits for the user")
            #expect(rig.input.calls.isEmpty, "nothing was sent to the screen")

            // The user declines A's line.
            rig.users.resolve(request.id, .refuse)
            let declined = try #require(await a.reply(act))
            #expect(declined.text.contains("declined by the user"))
            // B's shortcut now asks the user itself; declined too.
            let own = try #require(await rig.answerConfirm(.refuse, count: 2))
            #expect(own.id != request.id, "a question of its own, answered by the user")
            let reply = try #require(await b.reply(shortcut))
            #expect(reply.text.contains("declined by the user"))
            #expect(rig.input.calls.isEmpty, "nothing ran without the user")
        }
    }

    /// A tool's own question is answered only in the island: the tool gets
    /// exactly what the user chose.
    @Test func aToolsQuestionIsAnsweredOnlyByTheUser() async throws {
        try await withRig(MCPRig()) { rig in
            let token = try await rig.start(label: "Tool A")
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            let ask = client.call("zydive_ask", ["question": "Which file?", "options": ["a.txt", "b.txt"]])
            #expect(await realTimeUntil { rig.events.questions.count == 1 && rig.users.waitingCount == 1 })
            let question = try #require(rig.events.questions.first)
            client.sendRaw(["jsonrpc": "2.0", "id": ask, "result": ["answer": "a.txt"]])
            try await Task.sleep(for: .milliseconds(100))
            #expect(client.find(ask) == nil, "the tool's own reply is not an answer")
            rig.users.resolve(question.id, answer: "b.txt")
            let reply = try #require(await client.reply(ask))
            #expect(reply.text.contains("b.txt"))
            #expect(!reply.text.contains("a.txt\""))
        }
    }

    // MARK: Ask me first off

    /// "Ask me first" off: a tool typing in a chat and pressing Return still
    /// asks for each line; Return asks as sending. Declining Return sends
    /// nothing.
    @Test func aToolSendingAChatMessageStillAsksWithAskMeFirstOff() async throws {
        try await withRig(MCPRig(safety: SafetySettings(askMeFirst: false))) { rig in
            let token = try await rig.start(label: "Tool A")
            await Self.showChat(rig)
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            _ = await client.reply(client.call("zydive_look"))

            let act = client.call("zydive_act", ["lines": ["type #2 \"See you then\"", "press return"]])
            let typing = try #require(await rig.answerConfirm(.allow, count: 1))
            #expect(typing.preview?.hasPrefix("Tool A: type #2") == true)
            #expect(
                await realTimeUntil { rig.input.performedLines == ["type #2 \"See you then\""] },
                "typing ran after the user allowed it")
            let sending = try #require(await rig.answerConfirm(.refuse, count: 2))
            #expect(sending.kind == .send, "Return in a chat is sending: \(sending.kind)")
            let reply = try #require(await client.reply(act))
            #expect(reply.text.contains("2. press return: declined by the user"))
            #expect(!rig.input.performedLines.contains("press return"), "declined: nothing is sent")
            #expect(rig.events.confirms.count == 2, "every line asked")
        }
    }

    /// "Ask me first" off: even a harmless click of a tool asks.
    @Test func aHarmlessClickFromAToolAsksWithAskMeFirstOff() async throws {
        try await withRig(MCPRig(safety: SafetySettings(askMeFirst: false))) { rig in
            let token = try await rig.start(label: "Tool A")
            await Self.showChat(rig)
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            _ = await client.reply(client.call("zydive_look"))
            let act = client.call("zydive_act", ["lines": ["click #3"]])
            let asked = try #require(await rig.answerConfirm(.allow))
            #expect(asked.preview?.hasPrefix("Tool A: click #3") == true)
            #expect(try #require(await client.reply(act)).text.contains("done (the user allowed it)"))
            #expect(rig.input.performedLines == ["press #3"], "the click on the named button, as an element press")
        }
    }

    // MARK: The island's step list

    /// Each batch adds rows to the island's step list instead of replacing
    /// the rows of the batch before.
    @Test func stepRowsOfLaterBatchesAddToTheList() async throws {
        try await withRig(MCPRig(mode: .dryRun)) { rig in
            let token = try await rig.start(label: "Tool A")
            await rig.showFinder()
            let client = try MiniClient(path: rig.socketPath)
            client.hello(token: token)
            _ = await client.reply(client.call("zydive_look"))
            _ = await client.reply(client.call("zydive_act", ["lines": ["click #1", "click #2"]]))
            _ = await client.reply(client.call("zydive_act", ["lines": ["click #1"]]))
            let ids = rig.events.all.compactMap { e -> Int? in
                if case .engine(_, .step(let s)) = e { s.id } else { nil }
            }
            #expect(Set(ids) == [1, 2, 3], "\(ids)")
            #expect(rig.input.calls.isEmpty, "a dry run never acts")
        }
    }
}
