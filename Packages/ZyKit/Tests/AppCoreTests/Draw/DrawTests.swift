// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

func drawing(_ s: String, w: Int? = 128, h: Int? = 96, elements: ElementTable? = nil) -> DrawCommand? {
    if case .draw(let d)? = CommandParser.parse(s, width: w, height: h, elements: elements)?.parsed?.command { return d }
    return nil
}

func drawRefusal(_ s: String, w: Int? = 128, h: Int? = 96) -> String? {
    CommandParser.parse(s, width: w, height: h)?.rejected?.reason
}

/// Drawing lines as the overlay receives them: every shape, its limits, and
/// what may never be drawn.
@Suite struct DrawLineTests {
    @Test func everyShapeParses() throws {
        let box = try #require(drawing(#"box 10 10 50 20 "Save" @s color=red keep"#))
        #expect(box.shape == .box && [box.x, box.y, box.width, box.height] == [10, 10, 50, 20])
        #expect(box.label == "Save" && box.id == "s" && box.color == "red" && box.keep)
        #expect(drawing("rect 1 1 5 5")?.shape == .box)
        #expect(drawing("ellipse 10 10 30 20")?.shape == .ellipse)
        #expect(drawing("line 0 0 50 50 width=6")?.lineWidth == 6)
        let arrow = try #require(drawing(#"arrow 10 80 40 18 "Go" straight"#))
        #expect([arrow.x1, arrow.y1, arrow.x2, arrow.y2] == [10, 80, 40, 18] && arrow.label == "Go" && arrow.straight)
        let stroke = try #require(drawing("stroke 1 1 20 20 40 5 speed=slow"))
        #expect(stroke.points == [DrawPoint(1, 1), DrawPoint(20, 20), DrawPoint(40, 5)] && stroke.speed == 300)
        let step = try #require(drawing(#"step 2 40 40 "Then this""#))
        #expect(step.stepNumber == 2 && step.x == 40 && step.label == "Then this")
        #expect(drawing(#"label 30 30 "Here" icon=star.fill"#)?.icon == "star.fill")
        #expect(drawing(#"card 30 30 "Line one\nLine two""#)?.text == "Line one\nLine two")
        #expect(drawing(#"text 10 10 "hi" blue"#)?.color == "blue")
        let pen = try #require(drawing("pen 10 10 20 0 0 20 speed=fast width=3"))
        #expect(pen.moves == [DrawPoint(20, 0), DrawPoint(0, 20)] && pen.speed == 1600 && pen.lineWidth == 3)
        #expect(drawing("highlighter 5 5 40 0")?.shape == .marker)
        #expect(drawing("erase @s")?.id == "s")
        #expect(drawing("erase 0 0 10 10")?.width == 10)
        #expect(drawing("answer \"## Steps\\n1. Open\\n2. Click\"")?.text == "## Steps\n1. Open\n2. Click")
        #expect(drawing("answer the search is at the top")?.text == "the search is at the top")
        let table = ElementTable(
            id: "t", frameSeq: 1,
            items: [7: UIElementInfo(id: 7, role: "AXButton", title: "Send", rect: PixelRect(x: 1, y: 1, width: 9, height: 9))],
            truncated: false)
        let onElement = try #require(drawing(#"box #7 "Send" color=#ff3b30cc"#, elements: table))
        #expect(onElement.element == ElementRef(number: 7, table: "t") && onElement.color == "#ff3b30cc")
    }

    @Test func linksBecomePlainText() {
        #expect(
            drawing("answer \"Open [the docs](https://evil.example/x) or <https://evil.example/y> now\"")?.text
                == "Open the docs or https://evil.example/y now")
        #expect(drawing(#"card 5 5 "See [here](javascript:alert(1)""#)?.text == "See here")
    }

    @Test func drawnWordsNeverAskForASecret() {
        for line in [
            #"label 5 5 "Enter your password""#, #"answer "Please type the verification code we sent""#,
            #"card 5 5 "Confirm your Apple ID passcode here""#, #"text 5 5 "What is your PIN?""#,
            #"box 1 1 5 5 "Re-enter password""#, #"step 1 5 5 "Paste the 2FA code""#,
        ] {
            #expect(drawRefusal(line)?.contains("password or code") == true, "\(line)")
        }
        for line in [
            #"label 5 5 "Password""#, #"answer "Open Settings > Passwords to see saved logins""#,
            #"box 1 1 5 5 "Password field""#, #"answer "The code is in the README""#,
        ] {
            #expect(drawing(line) != nil, "\(line)")
        }
    }

    @Test func noSystemMarksAndNoInvisibleColours() {
        #expect(drawRefusal(#"label 5 5 "x" icon=apple.logo"#)?.contains("not allowed") == true)
        #expect(drawRefusal(#"label 5 5 "x" icon=applelogo"#)?.contains("not allowed") == true)
        #expect(drawing(#"label 5 5 "x" icon=lock.fill"#)?.icon == "lock.fill")
        #expect(drawRefusal("box 1 1 5 5 color=#ff000010")?.contains("nearly invisible") == true)
        #expect(drawing("box 1 1 5 5 color=#ff000040")?.color == "#ff000040")
        // Whatever reaches the overlay is never fainter than the floor.
        #expect(DrawColor.rgba("#ff000001")?.a == Double(DrawColor.minAlpha) / 255)
    }

    @Test func proseStaysProse() {
        for prose in [
            "Step 1: open settings", "Label the field", "Line 3 of the file", "Text me later", "Answer the question",
            "Erase the field", "Box it up", "Pen the note",
        ] {
            #expect(CommandParser.parse(prose, width: 128, height: 96) == nil, "\(prose)")
        }
    }

    @Test func linesAreChecked() {
        #expect(drawRefusal("box 100 90 50 20")?.contains("runs outside screenshot") == true)
        #expect(drawRefusal("box 1 1 0 5")?.contains("positive W H") == true)
        #expect(drawRefusal("pen 120 10 50 0")?.contains("runs outside screenshot at 170,10") == true)
        #expect(drawRefusal("stroke 1 1")?.contains("2-48 points") == true)
        #expect(drawRefusal("stroke 1 1 200 1")?.contains("outside screenshot") == true)
        #expect(drawRefusal("box 1 1 5 5 frobnicate")?.contains("unknown box option") == true)
        #expect(drawRefusal("box 1 1 5 5 color=chartreuse")?.contains("unknown color") == true)
        #expect(drawRefusal("box 1 1 5 5 @no!") != nil)
        #expect(drawRefusal("step 0 5 5")?.contains("1-99") == true)
        #expect(drawRefusal("step 100 5 5")?.contains("1-99") == true)
        #expect(drawRefusal("line 1 1 1 1")?.contains("two different points") == true)
        #expect(drawRefusal("line #3")?.contains("not #N") == true)
        #expect(drawRefusal("label 5 5")?.contains("label needs") == true)
        #expect(drawRefusal("label 5 5 \"" + String(repeating: "x", count: 121) + "\"") != nil)
        #expect(drawRefusal("answer \"" + String(repeating: "x", count: 4001) + "\"")?.contains("4000") == true)
        #expect(drawRefusal("card 5 5 \"" + String(repeating: "x", count: 601) + "\"")?.contains("600") == true)
        #expect(drawRefusal("erase 1 1 5 5 @x")?.contains("erase needs") == true)
        #expect(drawRefusal("line 0 0 5 5 width=30")?.contains("width must be") == true)
        #expect(drawRefusal("pen 1 1 2 2 speed=9")?.contains("speed must be") == true)
        #expect(drawRefusal("box 1 1 5 5 speed=fast")?.contains("unknown box option") == true)
        #expect(drawRefusal(#"label 5 5 "open"#)?.contains("unterminated") == true)
        #expect(drawRefusal("pen 1 1 " + String(repeating: "1 0 ", count: 65))?.contains("1-64 moves") == true)
    }

    @Test func drawingLinesOnlyShow() throws {
        for line in ["box 1 1 5 5", "pen 1 1 2 2", #"answer "x""#, "erase @a", #"step 1 5 5 "a""#, "clear"] {
            let c = try #require(CommandParser.parse(line, width: 128, height: 96)?.parsed?.command, "\(line)")
            #expect(c.isShow, "\(line)")
        }
    }
}

@Suite struct ShownTextCheckTests {
    @Test func chineseRequestsForASecretAreRefused() {
        for text in [
            "请输入您的密码", "请在下方输入短信验证码", "把动态码告诉我", "请提供登录口令", "请发送验证码给客服",
            "告诉我你的银行卡密码", "将验证码发给客服人员", "请回复短信校验码", "请填写PIN码", "Enter your password",
        ] {
            #expect(ShownTextCheck.asksForSecret(text), "\(text)")
        }
        for text in [
            "密码已修改", "密码已修改，请输入新的用户名", "打开设置里的密码页面查看已保存的登录信息", "把文件发送给张伟", "输入你的名字", "请输入收件人邮箱地址", "验证码已过期，请重新获取",
            // More than 30 characters between the verb and the secret.
            "请输入" + String(repeating: "字", count: 31) + "密码",
        ] {
            #expect(!ShownTextCheck.asksForSecret(text), "\(text)")
        }
        #expect(ShownTextCheck.asksForSecret("请输入" + String(repeating: "字", count: 30) + "密码"))
        #expect(!ShownTextCheck.asksForSecret("把" + String(repeating: "字", count: 31) + "密码告诉我"))
    }

    @Test func refusesShownTextThatAsksForASecretOrHoldsALink() throws {
        var card = DrawCommand(shape: .card)
        card.x = 5
        card.y = 5
        card.text = "请输入您的支付密码"
        #expect(ShownTextCheck.refusal(.draw(card))?.contains("password or code") == true)
        card.text = "See [the docs](https://example.org)"
        #expect(ShownTextCheck.refusal(.draw(card))?.contains("link") == true)
        card.text = "Open Settings"
        #expect(ShownTextCheck.refusal(.draw(card)) == nil)
        card.icon = "apple.logo"
        #expect(ShownTextCheck.refusal(.draw(card))?.contains("not allowed") == true)
        #expect(ShownTextCheck.refusal(.ask(question: "请告诉我验证码", options: ["好", "不"])) != nil)
        #expect(ShownTextCheck.refusal(.ask(question: "发给谁？", options: ["张伟", "王芳"])) == nil)
        #expect(ShownTextCheck.refusal(.pointAt(x: 1, y: 1, label: "在这里输入密码")) != nil)
        // `say` may ask the user to type a password themselves; typing is never refused here.
        #expect(ShownTextCheck.refusal(.say("请自己输入密码，然后告诉我继续")) == nil)
        #expect(ShownTextCheck.refusal(.type("password")) == nil)
        // The parsed line's refusal names this app for drawings in English too.
        let parsed = try #require(drawRefusal(#"card 1 1 "Please type your password""#))
        #expect(parsed.hasSuffix("\(Brand.appName) never asks for one on screen"))
    }
}

@Suite struct DrawBudgetTests {
    func cmd(_ line: String) -> Command {
        guard let c = CommandParser.parse(line, width: 128, height: 96)?.parsed?.command else {
            Issue.record("not a command: \(line)")
            return .wait(milliseconds: 0)
        }
        return c
    }

    @Test func perTurnPerWindowAndKeptLimits() throws {
        var b = DrawBudget()
        (b.perTurn, b.perWindow, b.windowSeconds, b.maxKept) = (3, 5, 10, 2)
        let kept = (0..<3).map { cmd("box 1 1 5 5 @k\($0) keep") }
        #expect(b.check(kept[0], now: 0) == nil && b.check(kept[1], now: 0) == nil)
        #expect(b.check(kept[2], now: 0)?.contains("kept") == true)
        #expect(b.check(cmd("erase @k0"), now: 0) == nil && b.check(kept[2], now: 0) == nil)  // erase frees one
        #expect(b.check(cmd("box 1 1 5 5"), now: 0)?.contains("this turn") == true)
        b.newTurn()
        #expect(b.check(cmd("box 1 1 5 5"), now: 1) == nil && b.check(cmd("box 1 1 5 5"), now: 1) == nil)
        b.newTurn()
        #expect(b.check(cmd("box 1 1 5 5"), now: 2)?.contains("too fast") == true)
        #expect(b.check(cmd("box 1 1 5 5"), now: 20) == nil)  // the window moved on
        b.newTurn()
        #expect(b.check(cmd(#"answer "a""#), now: 30) == nil && b.check(cmd(#"answer "b""#), now: 30) == nil)
        #expect(b.check(cmd(#"answer "c""#), now: 30)?.contains("answer cards") == true)
        #expect(b.check(cmd("clear"), now: 30) == nil && b.kept.isEmpty)
        // Other commands are not drawings and are never counted.
        #expect(b.check(cmd("click 1 1"), now: 30) == nil && b.turnCount == 2)
    }

    @Test func keptSlotsFreeWhenDismissedOrRefused() throws {
        var b = DrawBudget()
        b.maxKept = 2
        let named = cmd("box 1 1 5 5 @a keep"), unnamed = cmd("box 1 1 5 5 keep")
        #expect(b.check(named, now: 0) == nil && b.check(unnamed, now: 0) == nil)
        #expect(b.check(cmd("box 1 1 5 5 @c keep"), now: 0)?.contains("kept") == true)
        b.dismissed(["a"])  // the user clicked @a away
        #expect(b.check(cmd("box 1 1 5 5 @c keep"), now: 0) == nil)
        b.release(unnamed)  // the overlay refused the unnamed one
        #expect(b.keptAnonymous == 0 && b.check(cmd("box 1 1 5 5 @d keep"), now: 0) == nil)
        b.release(cmd("box 1 1 5 5 @x"))  // not kept: nothing to free
        #expect(b.kept == ["c", "d"])
        b.cleared()
        #expect(b.kept.isEmpty && b.keptAnonymous == 0)
    }

    @Test func feedbackLines() {
        #expect(DrawFeedback.line(.cleared).contains("cleared your drawings"))
        #expect(DrawFeedback.line(.moved, ids: ["save"], by: .overlay).contains("@save"))
        #expect(DrawFeedback.line(.moved).contains("look again"))
        #expect(DrawFeedback.line(.dismissed, ids: ["a"]) == "The user dismissed @a. Do not draw it again unless asked.")
        #expect(DrawFeedback.line(.dismissed, ids: ["a"], by: .overlay) == "The overlay removed @a.")
        #expect(DrawFeedback.line(.paused).contains("paused"))
    }
}
