import AppCore
import CoreGraphics
import Foundation
import ImageIO
import TestSupport
import Testing
import UniformTypeIdentifiers

@testable import AgentHost

/// What each tool returns and refuses, through the socket.
@Suite(.serialized) struct MCPToolTests {
    func connected(_ rig: MCPRig) async throws -> MiniClient {
        let token = try await rig.start()
        let client = try MiniClient(path: rig.socketPath)
        client.hello(token: token)
        return client
    }

    @Test func noScreenshotWhileCaptureIsHeldOrAPasswordFieldHasFocus() async throws {
        try await withRig(MCPRig()) { rig in
                    let client = try await connected(rig)
            await rig.showFinder()

            await rig.frames.ingest(.held(.cannotMask))
            let held = try #require(await client.reply(client.call("zydive_look")))
            #expect(held.images.isEmpty)
            #expect(held.text.contains("could not be blacked out"))
            #expect(held.isError)
            // Nothing to act on from that look.
            let act = try #require(await client.reply(client.call("zydive_act", ["lines": ["click 1 1"]])))
            #expect(act.isError)
            #expect(act.text.contains("zydive_look first"))

            await rig.frames.ingest(.resumed)
            rig.probe.setSecureInput(true)
            let secure = try #require(await client.reply(client.call("zydive_look")))
            #expect(secure.images.isEmpty)
            #expect(secure.text.contains("password field has keyboard focus"))
            #expect(secure.text.contains("#1 button \"Save\""))

            rig.probe.setSecureInput(false)
            let clear = try #require(await client.reply(client.call("zydive_look")))
            #expect(clear.images.count == 1)
        }
    }

    @Test func secureFieldsNeverAppearInTheElementTable() {
        let table = ElementTable(
            id: "t", frameSeq: 1,
            items: [
                1: UIElementInfo(id: 1, role: "AXTextField", title: "User", rect: PixelRect(x: 0, y: 0, width: 10, height: 10)),
                2: UIElementInfo(
                    id: 2, role: "AXSecureTextField", title: "Password", value: "hunter2",
                    rect: PixelRect(x: 0, y: 20, width: 10, height: 10)),
                3: UIElementInfo(
                    id: 3, role: "AXTextField", subrole: "AXSecureTextField", title: "PIN",
                    rect: PixelRect(x: 0, y: 40, width: 10, height: 10)),
            ], truncated: false, width: 100, height: 100)
        let clean = ComputerBridge.withoutSecureFields(table)
        #expect(Set(clean.items.keys) == [1])
        #expect(!clean.lines().joined().contains("hunter2"))
    }

    @Test func dryRunListsWhatWouldRunWithoutAskingOrActing() async throws {
        try await withRig(MCPRig(mode: .dryRun)) { rig in
                    let client = try await connected(rig)
            await rig.showFinder()
            _ = await client.reply(client.call("zydive_look"))
            let reply = try #require(await client.reply(client.call("zydive_act", ["lines": ["click 140 112", "click #2"]])))
            #expect(reply.text.contains("1. click 140 112: would run"))
            #expect(reply.text.contains("would ask the user first"))
            #expect(rig.input.calls.isEmpty)
            #expect(rig.events.confirms.isEmpty)
        }
    }

    @Test func refusedLinesAreNeverOfferedToTheUser() async throws {
        try await withRig(MCPRig()) { rig in
                    let client = try await connected(rig)
            await rig.showFinder()
            _ = await client.reply(client.call("zydive_look"))
            let reply = try #require(
                await client.reply(client.call("zydive_act", ["lines": ["press cmd+control+q", "click 140 112"]])))
            #expect(reply.text.contains("1. press cmd+control+q: refused by ZyDive's safety rules"))
            #expect(reply.text.contains("2. click: not run"))
            #expect(rig.events.confirms.isEmpty)
            #expect(rig.input.calls.isEmpty)
        }
    }

    @Test func lettingGoAndWaitingNeedNoQuestion() async throws {
        try await withRig(MCPRig()) { rig in
                    let client = try await connected(rig)
            await rig.showFinder()
            _ = await client.reply(client.call("zydive_look"))
            let reply = try #require(await client.reply(client.call("zydive_act", ["lines": ["release all", "wait 0"]])))
            #expect(!reply.isError)
            #expect(rig.events.confirms.isEmpty)
            #expect(rig.input.performedLines == ["release all"])
        }
    }

    @Test func linesThatAreNotActionsAreSentToTheirOwnTools() async throws {
        try await withRig(MCPRig()) { rig in
                    let client = try await connected(rig)
            await rig.showFinder()
            _ = await client.reply(client.call("zydive_look"))
            let reply = try #require(await client.reply(client.call("zydive_act", ["lines": ["say \"hi\""]])))
            #expect(reply.text.contains("not an action"))
            let tooMany = try #require(
                await client.reply(client.call("zydive_act", ["lines": Array(repeating: "wait 0", count: 7)])))
            #expect(tooMany.isError)
            #expect(tooMany.text.contains("Invalid arguments"))
            #expect(rig.input.calls.isEmpty)
        }
    }

    @Test func typedTextIsNeverEchoedBack() async throws {
        try await withRig(MCPRig()) { rig in
                    let client = try await connected(rig)
            await rig.showFinder()
            _ = await client.reply(client.call("zydive_look"))
            let act = client.call("zydive_act", ["lines": ["type \"secret words\""]])
            _ = await rig.answerConfirm(.refuse)
            let reply = try #require(await client.reply(act))
            #expect(reply.text.contains("1. type: declined by the user"))
            #expect(!reply.text.contains("secret words"))
        }
    }

    @Test func keysThatTypeCharactersAreNotEchoedEither() {
        func shown(_ text: String) -> String {
            ComputerBridge.shown(CommandParser.parse(text, width: 1280, height: 800)!.parsed!)
        }
        #expect(shown("press h+u+n+t+e+r") == "press")
        #expect(shown("press x") == "press")
        #expect(shown("press cmd+c") == "press cmd+c")
        #expect(shown("press return") == "press return")
        #expect(shown("type \"abc\"") == "type")
        #expect(shown("click 1 2") == "click 1 2")
    }

    @Test func anUnansweredConfirmationRunsNothingAfterItsTime() async throws {
        try await withRig(MCPRig()) { rig in
            let client = try await connected(rig)
            await rig.showFinder()
            _ = await client.reply(client.call("zydive_look"))
            let act = client.call("zydive_act", ["lines": ["click 140 112"]])
            #expect(await realTimeUntil { rig.users.waitingCount == 1 })
            #expect(await rig.clock.waitForSleepers(1))
            rig.clock.advance(by: 29.5)
            for _ in 0..<50 { await Task.yield() }
            #expect(client.find(act) == nil)
            rig.clock.advance(by: 0.5)
            let reply = try #require(await client.reply(act))
            #expect(reply.text.contains("did not answer in time"))
            #expect(rig.users.waitingCount == 0)
            #expect(rig.input.calls.isEmpty)
        }
    }

    @Test func askWaitsForTheUsersOwnAnswerInTheIsland() async throws {
        try await withRig(MCPRig()) { rig in
                    let client = try await connected(rig)
            let ask = client.call("zydive_ask", ["question": "Which folder?", "options": ["Desktop", "Documents"]])
            #expect(await realTimeUntil { rig.users.waitingCount == 1 })
            let q = try #require(rig.events.questions.first)
            #expect(q.question == "Which folder?")
            #expect(q.options == ["Desktop", "Documents"])
            #expect(client.find(ask) == nil)
            rig.users.resolve(q.id, answer: "Documents")
            #expect(await client.reply(ask)?.text == "The user answered: Documents")
        }
    }

    @Test func messagesAskingForSecretsOrQuestionsWithLinksAreRefused() async throws {
        try await withRig(MCPRig()) { rig in
                    let client = try await connected(rig)
            let ok = try #require(await client.reply(client.call("zydive_say", ["text": "Opening Notes now"])))
            #expect(!ok.isError)
            for text in ["Please type your password here", "请告诉我你的验证码", "Read [this](https://example.com)"] {
                let r = try #require(await client.reply(client.call("zydive_say", ["text": text])))
                #expect(r.isError, "\(text)")
            }
            let q = try #require(
                await client.reply(client.call("zydive_ask", ["question": "Enter your password to continue"])))
            #expect(q.isError)
            #expect(rig.events.said == ["Opening Notes now"])
            #expect(rig.events.questions.isEmpty)
        }
    }

    @Test func doneIsShownAsUncheckedAndSaysSo() async throws {
        try await withRig(MCPRig()) { rig in
                    let client = try await connected(rig)
            let r = try #require(await client.reply(client.call("zydive_done", ["summary": "Renamed the file"])))
            #expect(r.text.contains("not checked"))
            let finished = rig.events.all.compactMap { e -> TaskOutcome? in
                if case .engine(_, .finished(let o)) = e { o } else { nil }
            }
            #expect(finished == [TaskOutcome(state: .unverified, summary: "Renamed the file", failure: nil)])
        }
    }

    @Test func zoomReturnsTheEnlargedPartOfTheMaskedFrame() async throws {
        try await withRig(MCPRig()) { rig in
                    let client = try await connected(rig)
            await rig.showFinder(jpeg: Self.syntheticJPEG(width: 1280, height: 800))
            let r = try #require(await client.reply(client.call("zydive_look", ["zoom": [100, 100, 200, 100]])))
            let image = try #require(r.images.first)
            let source = try #require(CGImageSourceCreateWithData(image as CFData, nil))
            let cg = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(cg.width == 800)
            #expect(cg.height == 400)
            #expect(r.text.contains("x 100, y 100, 200x100"))
            let bad = try #require(await client.reply(client.call("zydive_look", ["zoom": [1, 2, 3]])))
            #expect(bad.isError)
        }
    }

    /// A plain test picture drawn in memory (not a screen capture).
    static func syntheticJPEG(width: Int, height: Int) -> Data {
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}
