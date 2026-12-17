// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing
import TestSupport

@testable import AppCore

func instant(
    _ text: String, app: String? = nil, last: LastScroll? = nil, now: Double? = nil,
    resolver: (any OpenNameResolver)? = nil
) -> InstantIntent? {
    Instant.match(
        text,
        context: InstantContext(lastScroll: last, now: now, app: app.map { InstantApp(name: $0) }, resolver: resolver))
}

func planned(_ intent: InstantIntent?, _ w: Int, _ h: Int, _ pointer: (x: Int, y: Int)? = nil) -> [String]? {
    guard let intent else { return nil }
    return try? Instant.plan(intent, width: w, height: h, pointer: pointer)
}

@Suite struct EnglishInstantGrammarTests {
    static let matches: [(String, InstantIntent)] = [
        ("scroll down", .scroll(dx: 0, dy: 360)),
        ("Scroll up 5", .scroll(dx: 0, dy: -600)),
        ("scroll down by 2 notches", .scroll(dx: 0, dy: 240)),
        ("scroll down a bit", .scroll(dx: 0, dy: 120)),
        ("scroll up a lot", .scroll(dx: 0, dy: -960)),
        ("please scroll down.", .scroll(dx: 0, dy: 360)),
        ("Scroll down a full page", .scrollPages(1.0)),
        ("scroll down a page", .scrollPages(1.0)),
        ("scroll up one whole screen", .scrollPages(-1.0)),
        ("scroll down 2 pages", .scrollPages(2.0)),
        ("scroll down three pages", .scrollPages(3.0)),
        ("scroll up half a page", .scrollPages(-0.5)),
        ("page down", .scrollPages(1.0)),
        ("Page up.", .scrollPages(-1.0)),
        ("Another page, please", .scrollPages(1.0)),
        ("one more page", .scrollPages(1.0)),
        ("next tab", .press(["control", "tab"])),
        ("go to the previous tab", .press(["control", "shift", "tab"])),
        ("zoom in", .press(["cmd", "="])),
        ("zoom out", .press(["cmd", "-"])),
        ("press cmd+t", .press(["cmd", "t"])),
        // Any whitespace after the verb, not just a literal space: pasted
        // text with a tab or nonbreaking space is still this command.
        ("press\tcmd+t", .press(["cmd", "t"])),
        ("press\u{00A0}cmd+t", .press(["cmd", "t"])),
        ("press command shift t", .press(["cmd", "shift", "t"])),
        ("press return", .press(["return"])),
        ("click", .click(button: .left, count: 1)),
        ("double click", .click(button: .left, count: 2)),
        ("double\tclick", .click(button: .left, count: 2)),
        ("right-click here", .click(button: .right, count: 1)),
        ("right\u{00A0}click", .click(button: .right, count: 1)),
        // A run of whitespace between the modifier and "click" is still that click.
        ("double  click", .click(button: .left, count: 2)),
        ("right  click", .click(button: .right, count: 1)),
        ("double\u{00A0}\u{00A0}click", .click(button: .left, count: 2)),
        ("right \t click", .click(button: .right, count: 1)),
        ("double \u{00A0} click", .click(button: .left, count: 2)),
        ("right\u{2003}click", .click(button: .right, count: 1)),
        ("type hello world", .type("hello world")),
        (#"type "see you at 5, ok""#, .type("see you at 5, ok")),
        ("type\thello", .type("hello")),
        ("type\u{00A0}hello", .type("hello")),
        ("open Safari", .open("Safari")),
        ("open\tSafari", .open("Safari")),
        ("open\u{00A0}Safari", .open("Safari")),
        ("open the Downloads folder", .open("Downloads")),
        ("open System Settings", .open("System Settings")),
        ("open ~/Projects", .open("~/Projects")),
        ("stop", .stop),
        ("Cancel that.", .stop),
    ]

    @Test(arguments: matches.indices)
    func grammarMatches(_ i: Int) {
        let (text, expected) = Self.matches[i]
        #expect(instant(text) == expected, "\(text)")
    }

    @Test(arguments: [
        "find the cheapest flight to Lisbon",
        "open settings and turn on dark mode",
        "open the file in Preview",
        "type a reply to Anna",
        "type thanks, see you then",
        "press the blue button",
        "scroll down and click buy",
        "scroll down 500",
        "click the Send button",
        "again",  // no scroll yet
        "a little more",
        "",
        "   ",
        "type",
        "open",
        "stop sharing my screen",
        "cancel my subscription",
    ])
    func everythingElseGoesToTheModel(_ text: String) {
        #expect(instant(text) == nil, "\(text)")
    }

    @Test(arguments: [" \t\u{00A0}", String(repeating: " ", count: 600)])
    func stripOnlyTheSeparatorsOfTrailingWords(_ gap: String) {
        #expect(instant("open my Rain  Notes\(gap)APP,\(gap)Please.!") == .open("Rain  Notes"))
        #expect(instant("open the Downloads\(gap)folder\(gap)application") == .open("Downloads"))
        #expect(instant("press the ctrl+t\(gap)keys\(gap)please") == .press(["control", "t"]))
        #expect(instant("type \"hello  there\"\(gap)please") == .type("hello  there"))
        #expect(instant("scroll down,,\(gap)please!") == nil)
    }

    @Test func paddedRequestsMatchOrFallThroughPromptly() {
        // Pasted columns can contain long runs of spaces. Best of three, to
        // tolerate a busy machine.
        let gap = String(repeating: " ", count: 1900)
        var elapsed: [Double] = []
        for _ in 0..<3 {
            let start = DispatchTime.now().uptimeNanoseconds
            #expect(instant("type \"A\(gap)B\"") == .type("A\(gap)B"))
            #expect(instant("press ctrl\(gap)t") == .press(["control", "t"]))
            #expect(instant("open Downloads\(gap)folder") == .open("Downloads"))
            #expect(instant("open Notes\(gap)and type hello") == nil)
            #expect(instant("scroll down,\(gap)please continue") == nil)
            elapsed.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
        }
        #expect(elapsed.min()! < 0.05, "\(elapsed)")
    }

    @Test func againAndALittleMoreOnlyWithin15SecondsOfAScroll() {
        // Time comes from the controllable clock, as the router will supply it.
        let clock = ManualClock(start: 100)
        var memory = InstantMemory()
        memory.recordExecuted(.scroll(x: 1, y: 1, dx: 0, dy: 360), at: clock.now())
        memory.recordExecuted(.press(keys: ["cmd", "t"]), at: clock.now())  // not a scroll: ignored
        clock.advance(by: 14.9)
        let again = instant("again", last: memory.lastScroll, now: clock.now())
        #expect(again == .repeatScroll(dx: 0, dy: 360, scale: 1.0))
        let more = instant("a little more", last: memory.lastScroll, now: 101)
        #expect(more == .repeatScroll(dx: 0, dy: 360, scale: 0.5))
        #expect(planned(more, 200, 100) == ["scroll 100 50 0 180"])
        #expect(planned(again, 200, 100) == ["scroll 100 50 0 360"])
        clock.advance(by: 0.2)
        #expect(instant("again", last: memory.lastScroll, now: clock.now()) == nil)
        #expect(instant("keep going", last: LastScroll(at: 0, dx: 0, dy: -120), now: 3) == .repeatScroll(
            dx: 0, dy: -120, scale: 1.0))
        // Half of a one-line scroll is still one line, same direction.
        #expect(planned(instant("a bit more", last: LastScroll(at: 0, dx: 0, dy: -40), now: 1), 10, 10)
            == ["scroll 5 5 0 -40"])
        memory.forget()
        #expect(instant("again", last: memory.lastScroll, now: clock.now()) == nil)
    }

    @Test func aPageIsMostOfTheFrameHeightAndAnotherPageRepeatsIt() {
        #expect(planned(instant("Scroll down a full page"), 1280, 800) == ["scroll 640 400 0 680"])  // 85% of 800
        #expect(planned(instant("scroll up 2 pages"), 1280, 800) == ["scroll 640 400 0 -1360"])
        #expect(planned(instant("scroll down half a page"), 1280, 800, (10, 20)) == ["scroll 10 20 0 340"])
        // Within 15 s of a scroll, "another page" repeats that scroll, direction included.
        let up = instant("Another page, please", last: LastScroll(at: 100, dx: 0, dy: -680), now: 105)
        #expect(up == .repeatScroll(dx: 0, dy: -680, scale: 1.0))
        #expect(planned(up, 1280, 800) == ["scroll 640 400 0 -680"])
        // Later than that, or with no scroll before, it is one page down.
        #expect(instant("another page", last: LastScroll(at: 100, dx: 0, dy: -680), now: 130) == .scrollPages(1.0))
        #expect(instant("another one", last: LastScroll(at: 100, dx: 0, dy: 680), now: 101) == .repeatScroll(
            dx: 0, dy: 680, scale: 1.0))
        for text in [
            "another", "another one", "scroll down 40 pages", "scroll down a page and click the link",
            "go to the next page of results", "another tab",
        ] {
            #expect(instant(text) == nil, "\(text)")
        }
    }

    @Test func planLinesParseAsCommands() throws {
        var lines: [String] = []
        for text in ["scroll down", "next tab", "zoom in", "press cmd+t", "type hi", "open Safari"] {
            lines += planned(instant(text), 640, 400) ?? []
        }
        #expect(lines == [
            "scroll 320 200 0 360", "press control+tab", "press cmd+=", "press cmd+t", #"type "hi""#, #"open "Safari""#,
        ])
        let parsed = lines.map { CommandParser.parse($0, width: 640, height: 400)?.parsed?.command }
        #expect(parsed == [
            .scroll(x: 320, y: 200, dx: 0, dy: 360), .press(keys: ["control", "tab"]), .press(keys: ["cmd", "="]),
            .press(keys: ["cmd", "t"]), .type("hi"), .open("Safari"),
        ])
        // The click needs the pointer; outside the frame it is refused.
        let click = try #require(instant("click"))
        #expect(planned(click, 640, 400, (10, 20)) == ["click 10 20"])
        #expect(planned(instant("right click"), 640, 400, (10, 20)) == ["click 10 20 right"])
        #expect(planned(instant("double click"), 640, 400, (10, 20)) == ["double 10 20"])
        #expect(throws: InstantError.pointerNotOnScreen) { try Instant.plan(click, width: 640, height: 400) }
        #expect(throws: InstantError.pointerNotOnScreen) {
            try Instant.plan(click, width: 640, height: 400, pointer: (700, 20))
        }
        #expect(throws: InstantError.noFrame) { try Instant.plan(.scroll(dx: 0, dy: 120), width: 0, height: 400) }
        // Scrolls land at the pointer when it is over the frame.
        #expect(planned(instant("scroll up"), 640, 400, (5, 6)) == ["scroll 5 6 0 -360"])
        // `commands` hands the runner parsed lines, checked against the frame.
        let cmds = try Instant.commands(.press(["cmd", "z"]), width: 640, height: 400)
        #expect(cmds.map(\.command) == [.press(keys: ["cmd", "z"])])
        #expect(try Instant.plan(.stop, width: 640, height: 400).isEmpty)
    }

    @Test func openLinesAreOrdinaryOpenCommands() throws {
        #expect(CommandParser.parse(#"open "Safari""#, width: nil, height: nil)?.parsed?.command == .open("Safari"))
        #expect(CommandParser.parse(#"open """#, width: nil, height: nil)?.rejected != nil)
        // Typed text is still quoted for the parser, escapes and all.
        let typed = try #require(planned(instant(#"type 15" screen\now"#), 10, 10))
        #expect(typed == [#"type "15\" screen\\now""#])
        #expect(CommandParser.parse(typed[0], width: 10, height: 10)?.parsed?.command == .type(#"15" screen\now"#))
    }

    @Test(arguments: [
        ("open Nonexistent App", #"open "Nonexistent""#),
        ("open example.com", #"open "https://example.com""#),
        // An app name with a spoken full stop stays an app; a host keeps its https link.
        ("Open Notes.", #"open "Notes""#),
        ("Open Amazon.com.", #"open "https://Amazon.com""#),
        ("open YouTube", #"open "YouTube""#),
        ("open budget.csv", #"open "budget.csv""#),
        ("open Notes.app", #"open "Notes.app""#),
        ("open https://example.com/a?b=1", #"open "https://example.com/a?b=1""#),
    ])
    func openNamesAndLinks(_ text: String, _ line: String) {
        #expect(planned(instant(text), 100, 100) == [line])
    }

    @Test func openRefusesSchemesItCannotOpen() throws {
        let file = try #require(instant("open file:///etc/passwd"))
        #expect(file == .open("file:///etc/passwd"))
        #expect(throws: InstantError.openRefused(LinkCheck.refused)) { try Instant.plan(file, width: 10, height: 10) }
        #expect(InstantError.openRefused(LinkCheck.refused).code == "open_scheme_refused")
        let long = InstantIntent.open("https://example.com/" + String(repeating: "a", count: 200))
        #expect(throws: InstantError.openTooLong) { try Instant.plan(long, width: 10, height: 10) }
    }

    @Test func pointerMapsThroughTheFrameMapping() {
        let display = DisplayGeometry(id: 7, x: 100, y: 50, widthPt: 64, heightPt: 48, scale: 2)
        let mapping = Mapping(shotW: 128, shotH: 96, display: display)
        #expect(Instant.pointer(globalX: 110, globalY: 60, mapping: mapping)! == (20, 20))
        #expect(Instant.pointer(globalX: 99, globalY: 60, mapping: mapping) == nil)
        #expect(Instant.pointer(globalX: .nan, globalY: 1, mapping: mapping) == nil)
        #expect(Instant.pointer(globalX: .infinity, globalY: 60, mapping: mapping) == nil)
    }
}
