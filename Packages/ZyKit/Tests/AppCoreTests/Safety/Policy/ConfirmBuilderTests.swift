import Foundation
import Testing

@testable import AppCore

@Suite struct ConfirmBuilderTests {
    static let marker = "ZQXMODEL"

    /// Every way a model's words can reach a confirmation: typed text, a web
    /// address, a line the judge rated, and the model's own explanation.
    @Test func titlesNeverContainModelText() async {
        let m = Self.marker
        let gate = Kit.gate(ScriptedJudge(.score(0.9, .send)))
        let message = Kit.focus("AXTextArea", title: "Message")
        let cases: [(String, PolicyContext)] = [
            (#"type "\#(m) wire the money now""#, Kit.context(focus: message)),
            (#"type "\#(m) line one\nline two""#, Kit.context(focus: message)),
            (#"type "\#(m)""#, Kit.context(focus: Kit.focus("AXTextField", title: "Password", subrole: "AXSecureTextField"))),
            (#"open "https://\#(m.lowercased())-site.com/?q=\#(m)""#, Kit.context(task: "read the news")),
            ("press return", Kit.context(app: Kit.chrome, focus: Kit.focus(
                "AXTextField", identifier: "urlbar-input", value: "https://\(m.lowercased()).com/?d=\(m)"))),
            (#"type "\#(m)""#, Kit.context(focus: Kit.focus("AXTextField", title: "Amount"))),
        ]
        for (text, ctx) in cases {
            let v = await gate.assess(Kit.line(text), context: ctx)
            #expect(v.asks, "\(text)")
            guard let r = ConfirmBuilder.request(for: v, appName: ctx.app?.name, now: 0, timeout: 30, aiNote: "\(m) says it is safe")
            else { continue }
            for t in [r.title, r.consequence, r.allowLabel, r.refuseLabel] {
                #expect(!t.key.uppercased().contains(m), "\(text)")
                #expect(!t.args.contains { $0.uppercased().contains(m) }, "\(text): \(t.args)")
            }
            // The model's explanation is kept apart, marked as AI written.
            #expect(r.aiNote?.contains(m) == true)
        }
    }

    @Test func titleIsChosenByKindAndNamesTheElementAndApp() async {
        let gate = Kit.gate()
        let v = await gate.assess(Kit.line("press #3"), context: Kit.context())
        let r = ConfirmBuilder.request(for: v, appName: "Mail", now: 5, timeout: 30)
        #expect(r?.title == LocalizedText("island.confirm.send.title", ["Send", "Mail"]))
        #expect(r?.consequence.key == "island.confirm.send.consequence")
        #expect(r?.allowLabel.key == "island.confirm.send.allow" && r?.refuseLabel.key == "island.confirm.send.refuse")
        #expect(r?.kind == .send && r?.target == "Send" && r?.appName == "Mail")
        #expect(r?.deadline == 35 && r?.timeout == 30)
        // No element name: the app only; nothing at all: a bare title.
        let quit = await gate.assess(Kit.line("press cmd+q"), context: Kit.context())
        #expect(ConfirmBuilder.request(for: quit, appName: "Mail", now: 0, timeout: 30)?.title
            == LocalizedText("island.confirm.quit.titleInApp", ["Mail"]))
        #expect(ConfirmBuilder.request(for: quit, appName: nil, now: 0, timeout: 30)?.title
            == LocalizedText("island.confirm.quit.titleBare"))
    }

    @Test func eachKindHasItsOwnWording() async {
        let gate = Kit.gate()
        let expect: [(String, PolicyContext, ConfirmBuilder.Variant)] = [
            ("press #3", Kit.context(), .send),
            ("press cmd+delete", Kit.context(), .delete),
            ("press #4", Kit.context(), .deleteForever),
            ("press #9", Kit.context(), .pay),
            ("press cmd+w", Kit.context(), .quit),
            (#"type "x""#, Kit.context(secureInput: true), .password),
            (#"open "https://new-site.com""#, Kit.context(), .site),
            ("press return", Kit.context(focus: nil), .other),
        ]
        // A new site asks when the judge finds it risky.
        let strict = Kit.gate(ScriptedJudge(.score(0.9, .other)))
        for (text, ctx, variant) in expect {
            let v = await (variant == .site ? strict : gate).assess(Kit.line(text), context: ctx)
            let r = ConfirmBuilder.request(for: v, appName: "Mail", now: 0, timeout: 15)
            #expect(r?.title.key.hasPrefix("island.confirm.\(variant.rawValue).") == true, "\(text)")
        }
        let login = await gate.assess(
            Kit.line("click 100 200"), context: Kit.context(pointHit: Kit.hit(100, 200, role: "AXButton", title: "Sign in")))
        #expect(ConfirmBuilder.request(for: login, appName: "Mail", now: 0, timeout: 15)?.title.key
            == "island.confirm.credential.title")
    }

    @Test func previewShowsAtMost200Characters() async {
        let long = String(repeating: "长", count: 150) + String(repeating: "a", count: 150)
        let gate = Kit.gate(ScriptedJudge(.score(0.9, .send)))
        let v = await gate.assess(Kit.line("type \(CommandParser.quote(long))"), context: Kit.context(focus: Kit.focus("AXTextArea", title: "Body")))
        let r = ConfirmBuilder.request(for: v, appName: "Mail", now: 0, timeout: 30)
        #expect(r?.preview?.count == 200)
        #expect(r?.preview?.hasPrefix(String(repeating: "长", count: 150)) == true)
        let short = await gate.assess(Kit.line(#"type "see you at 5""#), context: Kit.context(focus: Kit.focus("AXTextArea", title: "Body")))
        #expect(ConfirmBuilder.request(for: short, appName: "Mail", now: 0, timeout: 30)?.preview == "see you at 5")
    }

    @Test func passwordTypingNeverShowsTheText() async {
        let gate = Kit.gate()
        let secure = Kit.focus("AXTextField", title: "Password", subrole: "AXSecureTextField")
        for ctx in [Kit.context(focus: secure), Kit.context(secureInput: true)] {
            let v = await gate.assess(Kit.line(#"type "hunter2""#), context: ctx)
            let r = ConfirmBuilder.request(for: v, appName: "Mail", now: 0, timeout: 30)
            #expect(r?.preview == nil)
            #expect(r?.kind == .credential && r?.reason == .secureField)
            #expect(r.map { !"\($0.title)\($0.target)".contains("hunter2") } == true)
        }
    }

    @Test func aNewSiteShowsTheHostAndAddressButNotInTheTitle() async {
        let gate = Kit.gate(ScriptedJudge(.score(0.9, .other)))
        let v = await gate.assess(Kit.line(#"open "https://new-site.com/a?b=c""#), context: Kit.context(task: "check the weather"))
        let r = ConfirmBuilder.request(for: v, appName: "Safari", now: 0, timeout: 30)
        #expect(r?.title == LocalizedText("island.confirm.site.titleInApp", ["Safari"]))
        #expect(r?.target == "new-site.com")
        #expect(r?.preview == "https://new-site.com/a?b=c")
    }

    @Test func namesAreCleanedForTheTitle() {
        #expect(ConfirmBuilder.clean("  Send\nnow\u{202E}  ") == "Send now")
        let long = String(repeating: "x", count: 100)
        #expect(ConfirmBuilder.clean(long).count == ConfirmBuilder.maxName)
    }

    @Test func allowedLinesNeedNoConfirmation() async {
        let v = await Kit.gate().assess(Kit.line("move 1 1"), context: Kit.context())
        #expect(ConfirmBuilder.request(for: v, appName: "Mail", now: 0, timeout: 30) == nil)
    }

    /// The interface text exists in English and Chinese for every key the
    /// policy can hand out, with matching placeholders.
    @Test func everyKeyHasEnglishAndChineseText() {
        let wanted = ConfirmBuilder.allKeys + AskMeFirst.offNotice.map { ($0.key, $0.args.count) }
        #expect(Set(wanted.map(\.key)) == Set(ConfirmCopy.text.keys))
        for (key, args) in wanted {
            guard let copy = ConfirmCopy.text[key] else { continue }
            #expect(!copy.en.isEmpty && !copy.zh.isEmpty, "\(key)")
            #expect(Self.placeholders(copy.en) == args, "\(key) en")
            #expect(Self.placeholders(copy.zh) == args, "\(key) zh")
            #expect(copy.zh.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }, "\(key) zh is Chinese")
            #expect(key.hasPrefix("island.") || key.hasPrefix("settings."), "\(key) names its string table")
        }
    }

    static func placeholders(_ s: String) -> Int {
        let ns = s as NSString
        let re = try! NSRegularExpression(pattern: #"%(\d+\$)?@"#)
        return Set(re.matches(in: s, range: NSRange(location: 0, length: ns.length)).enumerated().map { i, m in
            m.range(at: 1).location == NSNotFound ? "\(i + 1)" : ns.substring(with: m.range(at: 1)).dropLast().description
        }).count
    }
}
