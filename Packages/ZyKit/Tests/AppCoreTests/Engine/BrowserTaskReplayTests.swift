import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppCore

/// A replay of a real failed run: "open Chrome, open example.com, find the GEO
/// product and see what it costs". The earlier loop clicked Chrome in the
/// Dock, pressed cmd+L, typed the address and pressed Return; with no focus
/// information that Return asked, the answer was given in a terminal that
/// then took the focus, the keys after it failed, and the next round
/// repeated the same four steps. Here the model opens the address directly,
/// the focus is known, the one confirmation is answered in the island
/// without moving the focus, and no step repeats. Fake model, fake screen;
/// the judge sees the price only on the frame that shows it.
@Suite struct BrowserTaskReplayTests {
    static let chrome = AppRef(name: "Google Chrome", bundleID: "com.google.Chrome", pid: 300)
    static let task = "打开 chrome 浏览器，打开 example.com，找到 geo 产品，看下多少钱"

    static let replies: [FakeReply] = [
        .lines(
            "plan \"Open example.com in Chrome\" \"Find the GEO product\" \"Read the price\"",
            "open \"https://example.com\""),
        .lines("task done 1", "type #2 \"GEO\"", "press return"),
        .lines("press #4"),
        .lines("press #5"),
        .lines("task done 2", "task done 3", "say \"GEO 产品：¥299/月\"", "done \"GEO 产品价格是 ¥299/月\""),
    ]

    /// The sequence number of the frame that first shows the price.
    final class PriceFrame: Sendable {
        let seq = Mutex<UInt32>(.max)
    }

    /// A judge that sees the price only on the frame that shows it.
    static func judge(priceShownFrom price: PriceFrame, riskyLine: String) -> EngineJudge {
        let judge = EngineJudge()
        judge.state.withLock { s in
            s.risk = { action in JudgeAnswer(score: action.contains(riskyLine) ? 0.7 : 0.1, kind: .other) }
            s.doneByFrame = { frame in
                let shown = price.seq.withLock { $0 }
                return (frame?.seq ?? 0) >= shown ? 0.92 : 0.1
            }
        }
        return judge
    }

    func replay(mode: RunMode, replies: [FakeReply] = Self.replies) async throws -> (Harness, EngineEnd?) {
        let price = PriceFrame()
        let judge = Self.judge(priceShownFrom: price, riskyLine: "#5")
        let users = ScriptedUsers(.answer(.allow))
        // The early completion check stays on, as in the app.
        let h = try await Harness(replies, judge: judge, users: users, earlyDone: true)
        let chrome = Self.chrome
        let search = el(2, "AXSearchField", title: "Search products", x: 500, y: 200)
        h.probe.set { $0.openApps["https://example.com"] = chrome }
        h.input.onPerformed { line in
            switch line.command {
            case .open, .click:  // `click` is the Dock icon in the original reply
                h.probe.set { $0.front = chrome }
                await h.show(
                    front: chrome, windows: 2,
                    elements: [el(1, "AXTextField", title: "Address and search bar", x: 200, y: 40), search])
            case .typeElement:
                h.probe.set { $0.focus = FocusInfo(element: RuleElement(search), inWebArea: true) }
                await h.show(changed: PixelRect(x: 500, y: 200, width: 80, height: 24), front: chrome, windows: 2)
            case .press(let keys) where keys == ["return"]:
                await h.show(front: chrome, windows: 2, elements: [el(4, "AXLink", title: "GEO 产品", x: 300, y: 400)])
            case .pressElement(let e) where e.number == 4:
                await h.show(front: chrome, windows: 2, elements: [el(5, "AXButton", title: "查看价格", x: 600, y: 500)])
            case .pressElement(let e) where e.number == 5:
                let f = await h.show(
                    changed: PixelRect(x: 560, y: 520, width: 200, height: 60), front: chrome, windows: 2)
                price.seq.withLock { $0 = f.seq }
            default:
                await h.show(changed: Harness.small, front: chrome, windows: 2)
            }
        }
        await h.show()  // Finder in front, as in the original run
        await h.start(Self.task, mode: mode)
        let end = await h.finish()
        return (h, end)
    }

    @Test(arguments: [RunMode.takeover, RunMode.background])
    func theMorningTaskCompletes(mode: RunMode) async throws {
        let (h, end) = try await replay(mode: mode)
        #expect(end?.outcome.state == .done)
        #expect(end?.reason == .done)
        #expect(end?.stepsDone == 3)
        #expect(end?.outcome.summary == "GEO 产品价格是 ¥299/月")

        let performed = h.recording.performed.map(\.line.command)
        #expect(performed.count == 5)
        // The address is opened directly: no Dock click, no cmd+L, no typed address.
        #expect(performed.first == .open("https://example.com"))
        #expect(!performed.contains { if case .click = $0 { true } else { false } })
        #expect(!performed.contains(.press(keys: ["cmd", "l"])))
        #expect(!performed.contains(.type("https://example.com")))
        // Nothing ran twice.
        let lines = h.recording.performedLines
        #expect(Set(lines).count == lines.count)

        // Return in the search field did not ask: the focus was known.
        // Only the web button the judge found risky asked, in the island,
        // and nothing had to be brought back to the front afterwards.
        #expect(h.users.confirms.count == 1)
        #expect(h.users.confirms.first?.reason == .judged(.other))
        #expect(h.probe.activations.isEmpty)
        #expect(h.log.states.contains(.confirming))
        #expect(h.log.said == ["GEO 产品：¥299/月"])
        #expect(h.fake.requests.count == 5)
        #expect(!h.contexts.joined().contains("exactly the same actions"))
    }

    @Test func theOriginalFirstReplyCannotSendKeysToTheWrongApp() async throws {
        // The model starts with the very reply of the failed run. Clicking
        // the Dock brings Chrome forward: a big change, so cmd+L, the address
        // and Return planned on the old screen do not run. The next request
        // says so and lists what ran, and the model opens the address directly.
        let original = FakeReply.lines(
            "click 529 792", "press cmd+l", "type \"https://example.com\"", "press return", "wait 5000")
        let (h, end) = try await replay(mode: .takeover, replies: [original] + Self.replies)
        #expect(end?.outcome.state == .done)
        #expect(end?.outcome.summary == "GEO 产品价格是 ¥299/月")
        let lines = h.recording.performedLines
        #expect(lines.first == "click 529 792")
        #expect(!lines.contains("press cmd+l"))
        #expect(!lines.contains("type \"https://example.com\""))
        #expect(lines.contains("open \"https://example.com\""))
        #expect(Set(lines).count == lines.count)
        let second = h.context(1)
        #expect(second.contains("changed a lot"))
        #expect(second.contains("click 529 792: ok"))
        #expect(h.users.confirms.count == 1)
        #expect(h.probe.activations.isEmpty)
    }

    @Test func keysStillReachTheBrowserWhenAConfirmationLeftAnotherAppInFront() async throws {
        // The original failure: after the confirmation a terminal was in
        // front, and the keys went nowhere. The runner brings the target
        // back once before typing.
        let judge = EngineJudge(done: 0.92)
        judge.state.withLock { s in
            s.risk = { action in JudgeAnswer(score: action.contains("#1") ? 0.7 : 0.1, kind: .other) }
        }
        let users = ScriptedUsers(.answer(.allow))
        let terminal = AppRef(name: "Terminal", bundleID: "com.apple.Terminal", pid: 400)
        let h = try await Harness(
            [.lines("press #1", "type \"GEO\""), .lines("done \"searched\"")], judge: judge, users: users,
            front: Self.chrome)
        h.input.onPerformed { line in
            if case .pressElement = line.command { h.probe.set { $0.frontOnce = terminal } }
            await h.show(changed: Harness.small, front: Self.chrome)
        }
        await h.show(front: Self.chrome, elements: [el(1, "AXButton", title: "Search", x: 300, y: 200)])
        await h.start("search for GEO", mode: .takeover)
        let end = await h.finish()
        #expect(users.confirms.count == 1)
        #expect(h.recording.performedLines == ["press #1", "type \"GEO\""])
        #expect(h.probe.activations == ["Google Chrome"])
        #expect(end?.outcome.state == .done)
    }
}
