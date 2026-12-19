import Foundation
import Testing

@testable import AppCore

/// The pieces this app adds to the ported rules: extra risk words, vague
/// names, Return in address bars and chat apps, the new-site check and
/// other agents.
@Suite struct PolicyRulesTests {
    // MARK: words

    @Test func everyExtraRiskWordIsRisky() {
        let words = """
            群发 转发 撤回 注销 清空 抹掉 格式化 卸载 解散 退出群聊 拉黑 授权
            确认收货 结算 充值 提现 打款 红包 立即购买 提交订单 确认订单 去支付 开通 续费
            永久删除 彻底删除 移到废纸篓 删除会话 发表 签署 同意并继续
            """.split(whereSeparator: \.isWhitespace).map(String.init)
        #expect(Set(words) == Set(PolicyWords.extraRiskWords.map(\.word)))
        for w in words {
            #expect(PolicyWords.risky(w), "\(w)")
            #expect(PolicyWords.risky("点击\(w)按钮"), "\(w) inside a name")
        }
        // Fullwidth and zero-width tricks still match.
        #expect(PolicyWords.risky("清\u{200B}空"))
        #expect(!PolicyWords.risky("清单"))
        #expect(!PolicyWords.risky("Archive"))
    }

    @Test func extraWordsKnowTheirKind() {
        #expect(PolicyWords.kind(["立即购买"]) == .pay)
        #expect(PolicyWords.kind(["群发"]) == .send)
        #expect(PolicyWords.kind(["彻底删除"]) == .delete)
        #expect(PolicyWords.kind(["授权"]) == .credential)
        #expect(PolicyWords.kind(["Send payment"]) == .pay)
        #expect(PolicyWords.kind(["签署"]) == .other)
        #expect(PolicyWords.permanent(["彻底删除"]) && PolicyWords.permanent(["Delete Immediately"]))
        #expect(!PolicyWords.permanent(["Move to Trash"]))
    }

    @Test func vagueNamesAreAmbiguous() {
        for name in PolicyWords.ambiguousNames + ["ok", "OK.", "继续…", " Done "] {
            #expect(PolicyWords.ambiguous(name), "\(name)")
        }
        for word in PolicyWords.ambiguousWords {
            #expect(PolicyWords.ambiguous(word) && PolicyWords.ambiguous("\(word)评论"), "\(word)")
        }
        #expect(Set(PolicyWords.ambiguousWords) == ["回复", "上传", "申请", "发起"])
        for name in ["Archive", "Open Settings", "Go Back", "OK Google"] {
            #expect(!PolicyWords.ambiguous(name), "\(name)")
        }
    }

    // MARK: Return

    @Test func addressBarsAreRecognised() {
        let chrome = Kit.chrome
        // The identifiers and English names Freefall knows.
        #expect(ReturnRule.isAddressBar(Kit.focus("AXTextField", identifier: "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD"), app: chrome))
        #expect(ReturnRule.isAddressBar(Kit.focus("AXTextField", identifier: "urlbar-input"), app: chrome))
        #expect(ReturnRule.isAddressBar(Kit.focus("AXTextField", title: "Address and search bar"), app: chrome))
        #expect(ReturnRule.isAddressBar(Kit.focus("AXComboBox", title: "Search or enter address"), app: chrome))
        // Chinese names (unverified list), only in a browser.
        #expect(ReturnRule.isAddressBar(Kit.focus("AXTextField", title: "地址和搜索栏"), app: chrome))
        #expect(!ReturnRule.isAddressBar(Kit.focus("AXTextField", title: "地址和搜索栏"), app: Kit.wechat))
        // Structure: a single-line field in a browser's toolbar, not in the page.
        #expect(ReturnRule.isAddressBar(Kit.focus("AXTextField", inWeb: false, toolbar: true, value: "x"), app: chrome))
        #expect(!ReturnRule.isAddressBar(Kit.focus("AXTextField", inWeb: false, toolbar: false), app: chrome))
        // The structural rule needs the field known to be outside the page.
        #expect(!ReturnRule.isAddressBar(Kit.focus("AXTextField", inWeb: nil, toolbar: true), app: chrome))
        #expect(!ReturnRule.isAddressBar(Kit.focus("AXTextField", inWeb: true, toolbar: true), app: chrome))
        #expect(!ReturnRule.isAddressBar(Kit.focus("AXTextField", inWeb: false, toolbar: true), app: Kit.mail))
        #expect(!ReturnRule.isAddressBar(Kit.focus("AXTextArea", title: "Address and search bar"), app: chrome))
    }

    @Test func chatAppsAreRecognised() {
        for app in [
            Kit.wechat, AppRef(name: "Slack", bundleID: "com.tinyspeck.slackmacgap", pid: 1),
            AppRef(name: "飞书", bundleID: nil, pid: 2), AppRef(name: "钉钉", bundleID: "x.unknown", pid: 3),
            AppRef(name: "Messages", bundleID: "com.apple.MobileSMS", pid: 4),
        ] {
            #expect(ReturnRule.isChatApp(app), "\(app.name)")
        }
        #expect(!ReturnRule.isChatApp(Kit.notes) && !ReturnRule.isChatApp(Kit.chrome) && !ReturnRule.isChatApp(nil))
    }

    @Test func returnInAChatAppAlwaysAsks() async {
        let gate = Kit.gate(ScriptedJudge(.score(0, .other)))
        // Even in its search field.
        let v = await gate.assess(
            Kit.line("press return"), context: Kit.context(app: Kit.wechat, focus: Kit.focus("AXSearchField", title: "Search")))
        #expect(v.askReason == .returnMaySend && v.kind == .send)
        let slack = await gate.assess(
            Kit.line("press shift+return"),
            context: Kit.context(app: AppRef(name: "Slack", bundleID: "com.tinyspeck.slackmacgap", pid: 1), focus: nil))
        #expect(slack.asks)
    }

    @Test func returnInAnAddressBarChecksTheSite() async {
        let gate = Kit.gate(ScriptedJudge(.score(0, .other)))
        func bar(_ value: String?) -> FocusInfo {
            Kit.focus("AXTextField", identifier: "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD", value: value)
        }
        let named = await gate.assess(
            Kit.line("press return"), context: Kit.context(app: Kit.chrome, focus: bar("github.com"), task: "open github.com"))
        #expect(named.step == .judge)
        let search = await gate.assess(
            Kit.line("press return"), context: Kit.context(app: Kit.chrome, focus: bar("weather tomorrow")))
        #expect(search.step == .judge)
        // A site the user did not name: the judge decides, told the address.
        let new = await gate.assess(Kit.line("press return"), context: Kit.context(app: Kit.chrome, focus: bar("evil-site.com/x")))
        #expect(new.step == .judge)
        let strict = ScriptedJudge(.score(0.9, .other))
        let risky = await Kit.gate(strict).assess(
            Kit.line("press return"), context: Kit.context(app: Kit.chrome, focus: bar("evil-site.com/x")))
        #expect(risky.askReason == .unfamiliarURL && risky.host == "evil-site.com")
        #expect(strict.asked.last?.contains(#"opens the web address "https://evil-site.com/x""#) == true)
        let alone = await Kit.gate(nil).assess(
            Kit.line("press return"), context: Kit.context(app: Kit.chrome, focus: bar("evil-site.com/x")))
        #expect(alone.askReason == .unfamiliarURL && alone.host == "evil-site.com")
        let unreadable = await gate.assess(Kit.line("press return"), context: Kit.context(app: Kit.chrome, focus: bar(nil)))
        #expect(unreadable.askReason == .unfamiliarURL)
        // A Chinese address bar is recognised too, so its Return is not "may send".
        let chinese = await gate.assess(
            Kit.line("press return"),
            context: Kit.context(app: Kit.chrome, focus: Kit.focus("AXTextField", title: "地址和搜索栏", value: "github.com"),
                task: "github.com"))
        #expect(chinese.step == .judge)
        // A text field in a web page is not an address bar: Return may send.
        let page = await gate.assess(
            Kit.line("press return"),
            context: Kit.context(app: Kit.chrome, focus: Kit.focus("AXTextField", title: "Comment", inWeb: true, toolbar: false)))
        #expect(page.askReason == .returnMaySend)
    }

    // MARK: new sites

    @Test func newSiteCheck() {
        func check(_ s: String, _ text: String = "", visited: Set<String> = []) -> SiteCheck.Result {
            SiteCheck.check(URL(string: s)!, userText: text, visited: visited)
        }
        #expect(check("https://www.bilibili.com/video/1", "打开bilibili.com") == .pass)
        #expect(check("https://www.bilibili.com/", "open bilibili") == .newSite(host: "www.bilibili.com"))
        #expect(check("https://news.bbc.co.uk/x", "", visited: ["bbc.co.uk"]) == .pass)
        #expect(check("https://notbilibili.com/", "bilibili.com") == .newSite(host: "notbilibili.com"))
        let long = "https://github.com/search?q=" + String(repeating: "a", count: 101)
        #expect(check(long, "github.com") == .longQuery(host: "github.com"))
        #expect(check("https://github.com/search?q=swift", "github.com") == .pass)
        #expect(check("mailto:lin@example.com?subject=hi") == .pass)
        #expect(SiteCheck.site(ofHost: "WWW.Example.COM.") == "example.com")
        #expect(SiteCheck.site(ofHost: "a.b.example.com.cn") == "example.com.cn")
        #expect(SiteCheck.site(ofHost: "192.168.1.1") == "192.168.1.1")
    }

    @Test func addressBarValues() {
        #expect(SiteCheck.addressBarValue("example.com/a") == .address(URL(string: "https://example.com/a")!))
        #expect(SiteCheck.addressBarValue("http://localhost:8080") == .address(URL(string: "http://localhost:8080")!))
        #expect(SiteCheck.addressBarValue("how to cook rice") == .search("how to cook rice"))
        #expect(SiteCheck.addressBarValue("  ") == .unreadable)
        #expect(SiteCheck.addressBarValue(nil) == .unreadable)
        #expect(SiteCheck.checkAddressBar(String(repeating: "x ", count: 60), userText: "", visited: []) == .longQuery(host: ""))
    }

    // MARK: other agents

    @Test func otherAgentsAreRecognised() {
        #expect(HardDeny.agent("claude --dangerously-skip-permissions") == .checksOff)
        #expect(HardDeny.agent("/usr/local/bin/codex --sandbox danger-full-access") == .checksOff)
        #expect(HardDeny.agent("codex -a never exec x") == .checksOff)
        #expect(HardDeny.agent("claude --permission-mode bypassPermissions") == .checksOff)
        #expect(HardDeny.agent("gemini -y") == .checksOff)
        #expect(HardDeny.agent("ls; agy --yolo") == .checksOff)
        #expect(HardDeny.agent("zydive-mcp") == .startsSelf)
        #expect(HardDeny.agent("claude --help") == nil)
        #expect(HardDeny.agent("echo hello") == nil)
    }

    @Test func systemCombinations() {
        let rules = GateRules()
        for keys in [["control", "cmd", "q"], ["cmd", "shift", "q"], ["cmd", "option", "escape"], ["rightcmd", "control", "q"]] {
            #expect(HardDeny.systemCombo(RuleCommand(verb: "press", keys: keys), rules: rules, planned: []), "\(keys)")
        }
        #expect(!HardDeny.systemCombo(RuleCommand(verb: "press", keys: ["cmd", "q"]), rules: rules, planned: []))
        #expect(HardDeny.systemCombo(RuleCommand(verb: "hold", key: "q", modifier: false), rules: rules, planned: ["control", "cmd"]))
    }
}
