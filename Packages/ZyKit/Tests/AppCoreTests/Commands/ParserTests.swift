// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

func command(_ s: String, w: Int? = nil, h: Int? = nil, elements: ElementTable? = nil) -> Command? {
    CommandParser.parse(s, width: w, height: h, elements: elements)?.parsed?.command
}

func rejection(_ s: String, w: Int? = nil, h: Int? = nil, elements: ElementTable? = nil) -> String? {
    CommandParser.parse(s, width: w, height: h, elements: elements)?.rejected?.reason
}

let notesTable = ElementTable(
    id: "e7", frameSeq: 3,
    items: [
        1: UIElementInfo(id: 1, role: "AXTextField", title: "Search", rect: PixelRect(x: 10, y: 10, width: 200, height: 20)),
        2: UIElementInfo(
            id: 2, role: "AXButton", title: "Archive", rect: PixelRect(x: 10, y: 40, width: 40, height: 20), enabled: false),
        3: UIElementInfo(id: 3, role: "AXButton", help: "  Move to Trash ", rect: PixelRect(x: 60, y: 40, width: 20, height: 20)),
    ], truncated: false)

@Suite struct ParserTests {
    @Test func basicVerbs() {
        #expect(command("move 10 20") == .move(x: 10, y: 20))
        #expect(command("click 10 20") == .click(x: 10, y: 20, button: .left, count: 1))
        #expect(command("click 10 20 right x2") == .click(x: 10, y: 20, button: .right, count: 2))
        #expect(command("double 5 6") == .double(x: 5, y: 6))
        #expect(command("drag 1 2 3 4") == .drag(x1: 1, y1: 2, x2: 3, y2: 4))
        #expect(command("scroll 100 200 0 -120") == .scroll(x: 100, y: 200, dx: 0, dy: -120))
        #expect(command(#"type "Jev""#) == .type("Jev"))
        #expect(command("press cmd+shift+t") == .press(keys: ["cmd", "shift", "t"]))
        #expect(command("press Enter") == .press(keys: ["return"]))
        #expect(command("press cmd+shift+/") == .press(keys: ["cmd", "shift", "/"]))
        #expect(command("press cmd+,") == .press(keys: ["cmd", ","]))
        #expect(command("hold shift") == .hold(key: "shift"))
        #expect(command("release all") == .releaseAll)
        #expect(command("hold mouse right") == .holdMouse(.right))
        #expect(command("release mouse") == .releaseMouse(.left))
        #expect(command("wait 250") == .wait(milliseconds: 250))
        #expect(command("inspect 1 2 30 40") == .inspect(x: 1, y: 2, width: 30, height: 40))
        #expect(command("copy 1 2 30 40") == .copy(x: 1, y: 2, width: 30, height: 40))
        #expect(command(#"say "on it""#) == .say("on it"))
        #expect(command(#"done "searched""#) == .done("searched"))
        #expect(command(#"task add "buy milk""#) == .task(.add("buy milk")))
        #expect(command("task activate 3") == .task(.activate(3)))
        #expect(command("task done 2") == .task(.done(2)))
        #expect(command(#"note "remember this""#) == .note("remember this"))
        #expect(command(#"open "Safari""#) == .open("Safari"))
        #expect(command(#"point 5 6 "here""#) == .pointAt(x: 5, y: 6, label: "here"))
    }

    @Test func lenientForms() {
        let click = Command.click(x: 10, y: 20, button: .left, count: 1)
        #expect(command("- click 10, 20") == click)
        #expect(command("1. click 10 20") == click)
        #expect(command("`click 10 20`") == click)
        #expect(command("click(10, 20)") == click)
        #expect(command("click(10, 20);") == click)
        #expect(command("type “smart quotes”") == .type("smart quotes"))
        #expect(command("doubleclick 3 4") == .double(x: 3, y: 4))
        #expect(command("rightclick 3 4") == .click(x: 3, y: 4, button: .right, count: 1))
        #expect(command("hotkey cmd+c") == .press(keys: ["cmd", "c"]))
        #expect(command("click 10.6 20.4") == .click(x: 11, y: 20, button: .left, count: 1))
        #expect(command("move 2.5 3.5") == .move(x: 2, y: 4))  // ties to even, as Python
        #expect(command(#"type "a\nb""#) == .type("a\nb"))
        #expect(command("press cmd++") == .press(keys: ["cmd", "+"]))
        // Digits of any script read as Python reads them.
        #expect(command("click ١٢ ٣٤") == .click(x: 12, y: 34, button: .left, count: 1))
    }

    @Test func canonicalAndWrittenForms() throws {
        let p = try #require(CommandParser.parse("- click(10, 20)", width: nil, height: nil)?.parsed)
        #expect(p.canonical == "click 10, 20")
        #expect(p.source == nil)
        let e = try #require(CommandParser.parse("Click #1", width: nil, height: nil, elements: notesTable)?.parsed)
        #expect(e.canonical == "press #1")
        #expect(e.asWritten == "Click #1")
    }

    @Test func proseIsIgnored() {
        for line in [
            "I will click the search field now", "Type the query into the box", "Move the mouse to the button",
            "# comment", "   ", "click1 2", "Label the field", "Step 1: open it", "Ask the user which file",
            "Plan: open Safari first",
        ] {
            #expect(CommandParser.parse(line, width: 100, height: 100) == nil, "\(line)")
        }
    }

    @Test func rejections() {
        #expect(rejection("click 2000 10", w: 1280, h: 800) == "point 2000,10 outside screenshot")
        #expect(rejection("click 10 20 x5") == "unknown click option 'x5'")
        #expect(rejection("click 10 20 sideways") == "unknown click option 'sideways'")
        #expect(rejection("wait 99999") == "wait must be 0-10000 ms")
        #expect(rejection("wait " + String(repeating: "9", count: 500)) == "wait needs MS")
        #expect(rejection("scroll 0 0 0 2147483648") == "scroll needs X Y DX DY")
        #expect(rejection("press cmd+banana") == "unknown key in 'cmd+banana'")
        #expect(rejection("drag 1 2 3") == "drag needs X1 Y1 X2 Y2")
        #expect(rejection("inspect 1 2 0 5") == "inspect needs positive W H")
        #expect(rejection("copy 1 2 7 50") == "copy needs W and H of at least 8")
        #expect(rejection("task activate x") == "task activate needs a numeric ID")
        #expect(rejection(#"type """#) == "type needs text")
        #expect(rejection(#"type "half a line"#) == "unterminated quoted string")
        #expect(rejection("type \"" + String(repeating: "a", count: 2001) + "\"") == "type text longer than 2000 chars")
        #expect(rejection(#"open "file:///etc/passwd""#) == LinkCheck.refused)
        #expect(rejection(#"open "https://user@example.org""#) == LinkCheck.invalid)
        #expect(command(#"open "https://example.org/a?b=c""#) == .open("https://example.org/a?b=c"))
        #expect(command(#"open "mailto:a@example.org?subject=Hi""#) == .open("mailto:a@example.org?subject=Hi"))
    }

    @Test func typeLengthCountsUnicodeScalarsNotCharacters() {
        // "e" + combining acute is one Character but two scalars.
        let accented = String(repeating: "e\u{301}", count: 1000)
        #expect(command("type \"\(accented)\"") == .type(accented))
        #expect(rejection("type \"\(accented)x\"") == "type text longer than 2000 chars")
    }

    @Test func canonicallyEquivalentTextIsNotAKeyName() {
        // U+037E GREEK QUESTION MARK is canonically equivalent to ";" (Swift
        // String equality says equal); Python and this parser do not.
        #expect(Keys.normalize("\u{37E}") == nil)
        #expect(Keys.normalize(";") == ";")
        #expect(rejection("press \u{37E}") != nil)
    }

    @Test func elementLines() {
        let t = notesTable
        let search = ElementRef(number: 1, table: "e7")
        #expect(command("press #1", elements: t) == .pressElement(search))
        #expect(command("click #1", elements: t) == .pressElement(search))
        #expect(command(#"type #1 "cats""#, elements: t) == .typeElement(search, text: "cats"))
        #expect(command("focus #2", elements: t) == .focusElement(ElementRef(number: 2, table: "e7")))
        // The element's own name is shown when no label is given.
        #expect(command("point #3", elements: t) == .pointElement(ElementRef(number: 3, table: "e7"), label: "Move to Trash"))
        #expect(command(#"point #3 "bin""#, elements: t) == .pointElement(ElementRef(number: 3, table: "e7"), label: "bin"))
        #expect(rejection("press #2", elements: t) == "element #2 is disabled")
        #expect(rejection("press #9", elements: t) == "no element #9 in the table")
        #expect(rejection("press #1") == "no element table this turn; use coordinates")
        #expect(rejection("press #0", elements: t) == "no element #0 in the table")
        #expect(rejection("press #1 right", elements: t)
            == "press #N takes no options; use coordinates for right or multiple clicks")
        #expect(rejection("rightclick #1", elements: t)
            == "press #N takes no options; use coordinates for right or multiple clicks")
        #expect(rejection("type #1 cats", elements: t) == "type #N needs quoted text: type #N \"text\"")
        #expect(rejection("focus the field", elements: t) == "focus needs #N (an element id from the table)")
    }

    @Test func drawingLines() throws {
        let p = try #require(CommandParser.parse(#"rect 10 20 30 40 "Search" red keep"#, width: 100, height: 100)?.parsed)
        guard case .draw(let d) = p.command else { Issue.record("not a drawing"); return }
        #expect(d.shape == .box && d.x == 10 && d.y == 20 && d.width == 30 && d.height == 40)
        #expect(d.label == "Search" && d.color == "red" && d.keep)
        #expect(p.canonical == #"box 10 20 30 40 "Search" color=red keep"#)
        #expect(p.asWritten == #"rect 10 20 30 40 "Search" red keep"#)
        #expect(rejection("box 90 90 30 30", w: 100, h: 100) == "box 90,90 30x30 runs outside screenshot")
        #expect(rejection(#"label 1 1 "Enter your password here""#, w: 100, h: 100)?.hasSuffix("never asks for one on screen") == true)
        #expect(command("clear") == .clearDrawings)
        #expect(command(#"answer "The menu is [here](https://example.org)""#)
            == .draw({ var d = DrawCommand(shape: .answer); d.text = "The menu is here"; return d }()))
    }

    @Test func secretRefusalsNameThisApp() throws {
        let reason = try #require(rejection(#"card 1 1 "Please type your password""#, w: 100, h: 100))
        #expect(reason == "card text asks for a password or code: \(Brand.appName) never asks for one on screen")
        // The compatible layer keeps the reference text.
        let compatible = CommandParser.parseCompatible(#"card 1 1 "Please type your password""#, width: 100, height: 100)
        #expect(compatible?.rejected?.reason.hasSuffix("Freefall never asks for one on screen") == true)
    }

    @Test func asksForSecret() {
        let yes = [
            "Enter your password", "please TYPE the PIN", "What's the verification code?", "re-enter passcode",
            "Read out the one-time code", "send me your 2FA codes", "Paste the SMS code here",
            "enter the pa\u{17F}\u{17F}word",  // long s folds to s, as in Python
            "\u{130}nput your password",  // İ folds to i
        ]
        for t in yes { #expect(CommandParser.asksForSecret(t), "\(t)") }
        let no = [
            "Your password was changed", "Enter the room. The password is on the board", "spin the wheel",
            "enteryour password", "say hello to the passwordless sign-in",
            // More than 30 characters between the verb and the noun.
            "type " + String(repeating: "x", count: 29) + " password",
        ]
        for t in no { #expect(!CommandParser.asksForSecret(t), "\(t)") }
        #expect(CommandParser.asksForSecret("type " + String(repeating: "x", count: 28) + " password"))
    }

    @Test func letterFoldingIsPythons() throws {
        // Python's IGNORECASE matches for each letter, as the gate data records them.
        let fold = ParityFixtures.gate["fold"].object
        for letter in "abcdefghijklmnopqrstuvwxyz".unicodeScalars {
            let want = Set(fold[String(letter)]!.array.flatMap { r in (UInt32(r[0].int!)...UInt32(r[1].int!)) })
            var got = Set<UInt32>()
            for cp in UInt32(0)...0x1FFFF {
                if let c = Unicode.Scalar(cp), Py.foldMatch(letter, c) { got.insert(cp) }
            }
            #expect(got == want, "\(letter)")
        }
    }

    @Test func pythonTextOperations() {
        #expect(Py.strip("\u{1C} a \u{85}".scalars) == ["a"])
        #expect(Py.split("a\u{1F}b  c".scalars) == [["a"], ["b"], ["c"]])
        #expect(!Py.isPrintable("a\u{200B}".scalars))
        #expect(Py.lower("A\u{1C89}B".scalars) == "a\u{1C89}b".scalars)  // new in Unicode 16: Python keeps it
        #expect(Py.lower("\u{130}".scalars) == "i\u{307}".scalars)
        #expect(Py.lower("A\u{3A3}".scalars) == "a\u{3C2}".scalars)
        #expect(Py.lower("\u{3A3}A".scalars) == "\u{3C3}a".scalars)
        #expect(Py.lower("\u{212A}".scalars) == "k".scalars)
        #expect(Py.repr("a'b") == "\"a'b\"")
        #expect(Py.repr("a'b\"") == "'a\\'b\"'")
        #expect(Py.repr("x\u{200B}\u{1C}\u{E9}\u{10FFFF}") == "'x\\u200b\\x1c\u{E9}\\U0010ffff'")
        #expect(Py.round(2.5) == 2 && Py.round(3.5) == 4 && Py.round(-0.5) == 0)
        #expect(Py.float("-١٢.5".scalars) == -12.5)
    }
}
