import Foundation
import Testing

@testable import AppCore

@Suite struct AskAndPlanTests {
    @Test func askWithAndWithoutOptions() throws {
        #expect(command(#"ask "Which account?" "Work" "Home""#) == .ask(question: "Which account?", options: ["Work", "Home"]))
        #expect(command(#"ask "Send it now?""#) == .ask(question: "Send it now?", options: []))
        #expect(command(#"- ask: "发给谁？" "小王" "小李" "老张" "大刘""#)
            == .ask(question: "发给谁？", options: ["小王", "小李", "老张", "大刘"]))
        let p = try #require(CommandParser.parse(#"ask  "Which  file?",  "a.txt" , "b.txt""#, width: nil, height: nil)?.parsed)
        #expect(p.canonical == #"ask "Which file?" "a.txt" "b.txt""#)
        #expect(p.source == #"ask  "Which  file?",  "a.txt" , "b.txt""#)
    }

    @Test func askLimits() {
        #expect(rejection(#"ask "Which?" "only one""#) == "ask takes no options or 2-4 options")
        #expect(rejection(#"ask "Which?" "a" "b" "c" "d" "e""#) == "ask takes no options or 2-4 options")
        #expect(rejection(#"ask "Which?" "a" "a""#) == "ask options must differ")
        #expect(rejection(#"ask "Which?" "a" """#) == "ask options must be 1-60 printable chars on one line")
        #expect(rejection("ask \"" + String(repeating: "q", count: 301) + "\"")
            == "ask question must be 1-300 printable chars on one line")
        #expect(rejection(#"ask which file"#)
            == "ask needs quoted text: ask \"question\" or ask \"question\" \"option 1\" \"option 2\"")
        #expect(rejection(#"ask "Which file?"#) == "unterminated quoted string")
        #expect(rejection(#"ask "Please enter your password" "OK" "Cancel""#)
            == "ask text asks for a password or code: \(Brand.appName) never asks for one")
    }

    @Test func planSteps() {
        #expect(command(#"plan "Open Safari" "Search for cats" "Open the first result""#)
            == .plan(steps: ["Open Safari", "Search for cats", "Open the first result"]))
        #expect(command(#"plan "打开 Safari" "搜索猫""#) == .plan(steps: ["打开 Safari", "搜索猫"]))
        // 40 width units: 20 CJK characters fit, 21 do not; 40 ASCII fit, 41 do not.
        let cjk20 = String(repeating: "猫", count: 20)
        #expect(command("plan \"\(cjk20)\"") == .plan(steps: [cjk20]))
        #expect(rejection("plan \"\(cjk20)猫\"")?.hasPrefix("plan steps must be short") == true)
        #expect(command("plan \"\(String(repeating: "a", count: 40))\"") != nil)
        #expect(rejection("plan \"\(String(repeating: "a", count: 41))\"")?.hasPrefix("plan steps must be short") == true)
        #expect(rejection(#"plan "1" "2" "3" "4" "5" "6" "7""#) == "plan takes 1-6 steps")
        #expect(rejection(#"plan """#)?.hasPrefix("plan steps must be short") == true)
        #expect(rejection("plan open safari") == "plan needs quoted steps: plan \"step 1\" \"step 2\"")
    }

    @Test func theCompatibleLayerDoesNotKnowAskOrPlan() {
        #expect(CommandParser.parseCompatible(#"ask "Which?" "a" "b""#, width: nil, height: nil) == nil)
        #expect(CommandParser.parseCompatible(#"plan "one""#, width: nil, height: nil) == nil)
    }

    @Test func taskDoneMarksAPlanStep() {
        #expect(command("task done 2") == .task(.done(2)))
    }
}

@Suite struct GridTests {
    func parser(_ w: Int, _ h: Int) throws -> LineParser {
        try LineParser(width: w, height: h, space: .norm1000)
    }

    @Test func gridCoordinatesBecomeFramePixels() throws {
        var p = try parser(1280, 800)
        let out = p.feed("click 500 500\nmove 1000 1000\ndrag 0 0 999 999\ninspect 100 100 500 250\n")
        let lines = out.compactMap(\.parsed)
        #expect(lines.map(\.command) == [
            .click(x: 640, y: 400, button: .left, count: 1),
            .move(x: 1278, y: 799),  // 1000 is read as 999, as Freefall does
            .drag(x1: 0, y1: 0, x2: 1278, y2: 799),
            .inspect(x: 128, y: 80, width: 640, height: 200),
        ])
        // Everything after the parser sees pixels; the written line is kept.
        #expect(lines[0].canonical == "click 640 400 left")
        #expect(lines[0].asWritten == "click 500 500")
    }

    @Test func gridConversionRule() {
        // min(size - 1, Int(v / 1000 * size)), with v clamped to 0...999 first.
        #expect(Grid.toPixels(0, size: 1280) == 0)
        #expect(Grid.toPixels(1, size: 1280) == 1)
        #expect(Grid.toPixels(999, size: 1280) == 1278)
        #expect(Grid.toPixels(1000, size: 1280) == 1278)
        #expect(Grid.toPixels(1000, size: 1000) == 999)
        #expect(Grid.toPixels(-5, size: 1280) == 0)
        #expect(Grid.lengthToPixels(0, size: 800) == 1)
        #expect(Grid.lengthToPixels(1000, size: 800) == 800)
    }

    @Test func gridLinesAreCheckedOnTheGridFirst() throws {
        var p = try parser(1280, 800)
        let out = p.feed("click 1001 5\nclick -1 5\n")
        #expect(out.compactMap(\.rejected).map(\.reason) == ["point 1001,5 outside screenshot", "point -1,5 outside screenshot"])
    }

    @Test func gridDrawingsAndRejections() throws {
        var p = try parser(100, 100)
        let out = p.feed("box 100 100 500 500\narrow 0 0 5 5\npen 500 500 1 1\n")
        guard case .draw(let box)? = out[0].parsed?.command else { Issue.record("no box"); return }
        #expect(box.x == 10 && box.y == 10 && box.width == 50 && box.height == 50)
        #expect(out[0].parsed?.canonical == "box 10 10 50 50")
        // Two grid points that land on the same pixel.
        #expect(out[1].rejected?.reason == "arrow needs two different points in pixels")
        #expect(out[2].rejected?.reason == "pen needs a path longer than one pixel")
    }

    @Test func gridNeedsTheFrameSize() {
        #expect(throws: LineParser.SetupError.gridNeedsFrameSize) {
            try LineParser(width: nil, height: 800, space: .norm1000)
        }
        #expect(throws: LineParser.SetupError.gridNeedsFrameSize) {
            try LineParser(width: 0, height: 800, space: .norm1000)
        }
    }
}

@Suite struct LineParserTests {
    @Test func linesComeOutAsSoonAsTheyEnd() throws {
        var p = try LineParser(width: 1280, height: 800)
        var got: [Command] = []
        for chunk in ["Sure.\n```\ncli", "ck 10 20\ntype \"J", "ev\"\n``", "`\npress ret", "urn"] {
            got += p.feed(chunk).compactMap(\.parsed?.command)
        }
        #expect(got == [.click(x: 10, y: 20, button: .left, count: 1), .type("Jev")])
        #expect(p.pending == "press return")
        got += p.flush().compactMap(\.parsed?.command)
        #expect(got.last == .press(keys: ["return"]))
        #expect(p.prose == ["Sure."])
        #expect(p.count == 3)
    }

    @Test func indexesCountCommandsAndRejections() throws {
        var p = try LineParser(width: 100, height: 100)
        let out = p.feed("click 1 1\nsome prose\nclick 500 1\nask \"Which?\" \"a\" \"b\"\n")
        #expect(out.map(\.index) == [0, 1, 2])
        #expect(out[1].rejected != nil)
        #expect(out[2].parsed?.command == .ask(question: "Which?", options: ["a", "b"]))
    }

    @Test func aFenceWithACommandOnItsLineIsRead() throws {
        var p = try LineParser(width: 100, height: 100)
        let out = p.feed("```click 1 2```\n```python\nwait 5\n```\n")
        #expect(out.compactMap(\.parsed?.command) == [.click(x: 1, y: 2, button: .left, count: 1), .wait(milliseconds: 5)])
    }

    @Test func theCompatibleGrammarSkipsAskAndPlan() throws {
        var p = try LineParser(width: 100, height: 100, grammar: .compatible)
        #expect(p.feed("plan \"a\"\n").isEmpty)
        #expect(p.prose == ["plan \"a\""])
    }
}
