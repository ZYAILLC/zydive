import Foundation
import Synchronization
import Testing
import TestSupport

@testable import AppCore

/// A resolver that knows a fixed set of names and records what it was asked.
final class FakeResolver: OpenNameResolver {
    let known: [String: String]
    let folders: [String: String]
    private let asked = Mutex<[String]>([])

    init(_ known: [String: String], folders: [String: String] = [:]) {
        self.known = known
        self.folders = folders
    }

    var questions: [String] { asked.withLock { $0 } }

    func resolve(_ name: String, folderOnly: Bool) -> String? {
        asked.withLock { $0.append(name) }
        return folderOnly ? folders[name] : known[name] ?? folders[name]
    }
}

/// The apps of a typical Mac as the Mac side will report them.
let sampleCatalog = AppCatalog(apps: [
    InstalledApp(name: "Safari", bundleID: "com.apple.Safari"),
    InstalledApp(name: "Google Chrome", bundleID: "com.google.Chrome"),
    InstalledApp(name: "WeChat", otherNames: ["微信"], bundleID: "com.tencent.xinWeChat"),
    InstalledApp(name: "Notes", otherNames: ["备忘录"], bundleID: "com.apple.Notes"),
    InstalledApp(name: "Finder", otherNames: ["访达"], bundleID: "com.apple.finder"),
    InstalledApp(name: "System Settings", otherNames: ["系统设置"], bundleID: "com.apple.systempreferences"),
    InstalledApp(name: "Mail", otherNames: ["邮件"], bundleID: "com.apple.mail"),
    InstalledApp(name: "Maps", otherNames: ["地图"], bundleID: "com.apple.Maps"),
    InstalledApp(name: "Music", otherNames: ["音乐"], bundleID: "com.apple.Music"),
    InstalledApp(name: "Xcode", bundleID: "com.apple.dt.Xcode"),
])

func zh(
    _ text: String, app: String? = nil, last: LastScroll? = nil, now: Double? = nil,
    resolver: (any OpenNameResolver)? = sampleCatalog
) -> InstantIntent? {
    instant(text, app: app, last: last, now: now, resolver: resolver)
}

@Suite struct ChineseInstantTests {
    // MARK: 打开 X

    @Test(arguments: [
        ("打开微信", "WeChat"),
        ("启动 Safari", "Safari"),
        ("请帮我打开备忘录吧。", "Notes"),
        ("打开谷歌浏览器", "Google Chrome"),
        ("麻烦打开一下访达", "Finder"),
        ("给我打开系统设置！", "System Settings"),
        ("打开微信 app", "WeChat"),
        ("打开音乐", "Music"),  // the app, not the folder
        ("打开音乐文件夹", "~/Music"),
        ("打开下载文件夹", "~/Downloads"),
        ("打开桌面", "~/Desktop"),
        ("打开应用程序文件夹", "/Applications"),
        ("打开 github.com", "https://github.com"),
        ("打开 https://example.com", "https://example.com"),
        ("打开“微信”", "WeChat"),
        ("打开 Saffari", "Safari"),  // misheard: one app is that close
        ("打开 Crome", "Google Chrome"),  // misheard alias
        ("打开　Ｓａｆａｒｉ。", "Safari"),  // full-width letters and space
    ])
    func openPositive(_ text: String, _ target: String) {
        #expect(zh(text) == .open(target), "\(text)")
        #expect(planned(zh(text), 100, 100) == ["open " + CommandParser.quote(target)], "\(text)")
    }

    @Test(arguments: [
        "打开设置并关掉蓝牙",
        "打开微信然后给小王发消息",
        "打开微信里面的朋友圈",
        "打开微信，发消息",
        "打开微信再打开QQ",
        "打开微信和备忘录",
        "打开蓝牙",  // not an app on this Mac
        "打开不存在的应用",
        "打开一个名字特别特别长超过了二十个字的应用程序名称",
        "打开这个文件",
        "打开 file:///etc/passwd",
        "打开 http://例子.com/路径",
        "打开 /etc",
        "开启蓝牙",
        "输入给小王的回复",
    ])
    func openNegative(_ text: String) {
        #expect(zh(text) == nil, "\(text)")
    }

    @Test func openNeedsAResolverForAppsButNotForWebAddresses() {
        #expect(zh("打开微信", resolver: nil) == nil)
        #expect(zh("打开 example.com", resolver: nil) == .open("https://example.com"))
        let fake = FakeResolver(["微信": "WeChat"], folders: ["下载": "~/Downloads"])
        #expect(zh("请打开微信吧", resolver: fake) == .open("WeChat"))
        #expect(zh("打开下载文件夹", resolver: fake) == .open("~/Downloads"))
        #expect(zh("打开设置并关掉蓝牙", resolver: fake) == nil)
        // The joining word sends it to the model before any lookup.
        #expect(fake.questions == ["微信", "下载"])
    }

    // MARK: scrolling

    @Test(arguments: [
        ("向下滚动", 360), ("往下滑", 360), ("下翻", 360), ("向上滚动", -360), ("往上滑", -360),
        ("请向下滚动一下", 360), ("帮我往下滑吧。", 360), ("向下滚动一点", 120), ("往上滑一点点", -120),
        ("往下滑多一点", 960), ("向上滚动多一些", -960), ("向下滚动 5 格", 600), ("往下滚三下", 360),
        ("滚动向下", 360), ("向下 滚动", 360),
    ])
    func scrollPositive(_ text: String, _ dy: Int) {
        #expect(zh(text) == .scroll(dx: 0, dy: dy), "\(text)")
    }

    @Test(arguments: [
        "向下滚动到底部", "向下滚动并点击购买", "往下滑找到联系人", "向下滚动 500 格", "滚动", "下滑到评论区",
        "向下滚动，然后点击",
    ])
    func scrollNegative(_ text: String) {
        #expect(zh(text) == nil, "\(text)")
    }

    @Test(arguments: [
        ("翻页", 1.0), ("向下翻一页", 1.0), ("往上翻页", -1.0), ("向下翻 3 页", 3.0), ("往下翻两页", 2.0),
        ("向上翻半页", -0.5), ("往下滚一屏", 1.0), ("下翻页", 1.0), ("向下翻十页", 10.0),
    ])
    func pagePositive(_ text: String, _ pages: Double) {
        #expect(zh(text) == .scrollPages(pages), "\(text)")
    }

    @Test(arguments: ["下一页", "上一页", "翻到第三页", "向下翻 40 页", "向下翻十一页", "翻页并截图", "往下翻到底"])
    func pageNegative(_ text: String) {
        // A bare 下一页 / 上一页 may be a button on the page.
        #expect(zh(text) == nil, "\(text)")
    }

    @Test func aPageIsMostOfTheFrameHeight() {
        #expect(planned(zh("向下翻一页"), 1280, 800) == ["scroll 640 400 0 680"])
        #expect(planned(zh("往上翻两页"), 1280, 800, (10, 20)) == ["scroll 10 20 0 -1360"])
    }

    @Test func repeatPositive() {
        let clock = ManualClock(start: 50)
        var memory = InstantMemory()
        memory.recordExecuted(.scroll(x: 5, y: 5, dx: 0, dy: 360), at: clock.now())
        clock.advance(by: 15)
        let last = memory.lastScroll, now = clock.now()
        #expect(zh("再来一次", last: last, now: now) == .repeatScroll(dx: 0, dy: 360, scale: 1))
        #expect(zh("继续滚", last: last, now: now) == .repeatScroll(dx: 0, dy: 360, scale: 1))
        #expect(zh("再往下", last: last, now: now) == .repeatScroll(dx: 0, dy: 360, scale: 1))
        #expect(zh("再往上滑", last: last, now: now) == .repeatScroll(dx: 0, dy: -360, scale: 1))
        #expect(zh("再往下一点", last: last, now: now) == .repeatScroll(dx: 0, dy: 360, scale: 0.5))
        #expect(zh("请再来一次吧", last: last, now: now) == .repeatScroll(dx: 0, dy: 360, scale: 1))
        #expect(zh("再滚一点", last: last, now: now) == .repeatScroll(dx: 0, dy: 360, scale: 0.5))
        #expect(planned(zh("再往上", last: last, now: now), 100, 100) == ["scroll 50 50 0 -360"])
    }

    @Test func repeatNegative() {
        let last = LastScroll(at: 50, dx: 0, dy: 360)
        #expect(zh("再来一次") == nil)  // no scroll yet
        #expect(zh("再来一次", last: last, now: 65.1) == nil)  // too late
        #expect(zh("再往下", last: last, now: 49) == nil)  // before it ran: the clock is wrong
        #expect(zh("再往下找找", last: last, now: 51) == nil)
        #expect(zh("继续", last: last, now: 51) == nil)
        #expect(zh("再来一次付款", last: last, now: 51) == nil)
        #expect(zh("再往下", last: LastScroll(at: 50, dx: 120, dy: 0), now: 51) == nil)  // a sideways scroll
    }

    // MARK: browser only

    @Test(arguments: [
        ("后退", ["cmd", "["]), ("返回上一页", ["cmd", "["]), ("前进", ["cmd", "]"]), ("刷新", ["cmd", "r"]),
        ("重新加载", ["cmd", "r"]), ("请刷新一下页面", ["cmd", "r"]), ("帮我刷新一下吧", ["cmd", "r"]),
        ("新建标签页", ["cmd", "t"]), ("打开新标签页", ["cmd", "t"]), ("下一个标签页", ["control", "tab"]),
        ("上一个标签页", ["control", "shift", "tab"]), ("切换到下一个标签", ["control", "tab"]),
        ("在页面里查找", ["cmd", "f"]), ("在页面中查找", ["cmd", "f"]), ("页内查找", ["cmd", "f"]),
        ("查找", ["cmd", "f"]), ("在本页查找", ["cmd", "f"]),
    ])
    func browserPositive(_ text: String, _ keys: [String]) {
        #expect(zh(text, app: "Safari") == .press(keys), "\(text)")
        #expect(zh(text, app: "Google Chrome") == .press(keys), "\(text)")
    }

    @Test(arguments: [
        "后退", "返回上一页", "前进", "刷新", "重新加载", "新建标签页", "打开新标签页", "下一个标签页", "上一个标签页",
        "在页面里查找",
    ])
    func browserShortcutsOutsideABrowserGoToTheModel(_ text: String) {
        for app in ["Xcode", "Mail", "WeChat", nil] as [String?] {
            #expect(zh(text, app: app) == nil, "\(text) \(String(describing: app))")
        }
    }

    @Test(arguments: [
        "返回首页", "后退到收件箱", "前进到下一步", "重新加载应用", "刷新并登录", "新建标签页打开谷歌", "下一个标签页里的视频",
        "关闭标签页", "上一个标签页并刷新", "下一个", "在页面里查找小王", "查找小王的邮件", "查找附近的餐厅", "页内查找价格",
        "下一页", "上一页",
    ])
    func browserNegative(_ text: String) {
        #expect(zh(text, app: "Safari") == nil, "\(text)")
    }

    // MARK: undo, zoom

    @Test(arguments: ["撤销", "撤消", "撤销一下", "请撤销", "帮我撤销吧", "撤销上一步", "撤销操作"])
    func undoPositive(_ text: String) {
        for app in ["Xcode", "Safari", nil] as [String?] {
            #expect(zh(text, app: app) == .press(["cmd", "z"]), "\(text)")
        }
    }

    @Test(arguments: ["撤回", "撤回消息", "撤销上一次的三个修改", "撤销订单", "撤销刚才发的邮件", "撤销并保存"])
    func undoNegative(_ text: String) {
        #expect(zh(text) == nil, "\(text)")
    }

    @Test(arguments: [
        ("放大", ["cmd", "="]), ("缩小", ["cmd", "-"]), ("放大一点", ["cmd", "="]), ("缩小一些", ["cmd", "-"]),
        ("请放大页面", ["cmd", "="]), ("帮我缩小一下", ["cmd", "-"]),
    ])
    func zoomPositive(_ text: String, _ keys: [String]) {
        #expect(zh(text) == .press(keys), "\(text)")
    }

    @Test(arguments: ["放大图片并保存", "缩小窗口", "放大字体到 20 号", "放大这张照片", "缩小到一半"])
    func zoomNegative(_ text: String) {
        #expect(zh(text) == nil, "\(text)")
    }

    // MARK: click at the pointer

    @Test(arguments: [
        ("点击", MouseButton.left, 1), ("点这里", .left, 1), ("点一下", .left, 1), ("请点击这里", .left, 1),
        ("双击", .left, 2), ("双击这里", .left, 2), ("右键", .right, 1), ("右击", .right, 1),
        ("右键点击", .right, 1), ("在这里点击", .left, 1),
    ])
    func clickPositive(_ text: String, _ button: MouseButton, _ count: Int) {
        #expect(zh(text) == .click(button: button, count: count), "\(text)")
    }

    @Test func clickLandsAtThePointerOrNowhere() throws {
        #expect(planned(zh("点这里"), 640, 400, (10, 20)) == ["click 10 20"])
        #expect(planned(zh("双击"), 640, 400, (10, 20)) == ["double 10 20"])
        #expect(planned(zh("右键"), 640, 400, (10, 20)) == ["click 10 20 right"])
        let click = try #require(zh("点击"))
        #expect(throws: InstantError.pointerNotOnScreen) { try Instant.plan(click, width: 640, height: 400) }
    }

    @Test(arguments: ["点击发送按钮", "点这里然后输入", "双击文件夹", "右键复制链接", "点赞", "点击登录"])
    func clickNegative(_ text: String) {
        #expect(zh(text) == nil, "\(text)")
    }

    // MARK: stop

    @Test(arguments: ["停", "停下", "停止", "取消", "停一下", "请停下来", "别动", "算了吧"])
    func stopPositive(_ text: String) {
        #expect(zh(text) == .stop, "\(text)")
        #expect(planned(zh(text), 100, 100) == [])
    }

    @Test(arguments: ["停车场在哪", "停止共享屏幕", "取消订单", "取消关注小王", "停用蓝牙", "取消静音"])
    func stopNegative(_ text: String) {
        #expect(zh(text) == nil, "\(text)")
    }

    // MARK: lead and tail words

    @Test func politeLeadsAndTailsAreDropped() {
        #expect(zh("请帮我向下滚动一下吧。") == .scroll(dx: 0, dy: 360))
        #expect(zh("麻烦你往上滑！") == .scroll(dx: 0, dy: -360))
        #expect(zh("给我放大吧") == .press(["cmd", "="]))
        #expect(zh("请，撤销。。") == .press(["cmd", "z"]))
        #expect(zh("  请 停下  ") == .stop)
    }

    @Test(arguments: ["请", "帮我", "一下", "吧", "。", "请给小王发消息", "帮我订机票", "麻烦写一封邮件", "输入你好", "搜索天气"])
    func leadsAndTailsAloneOrWithATaskGoToTheModel(_ text: String) {
        #expect(zh(text) == nil, "\(text)")
    }

    @Test func linesFromChinesePhrasesParse() throws {
        let clock = ManualClock()
        let last = LastScroll(at: clock.now(), dx: 0, dy: 360)
        for text in ["打开微信", "向下滚动", "翻页", "再来一次", "撤销", "放大", "双击", "打开 github.com"] {
            let intent = try #require(zh(text, last: last, now: clock.now()), "\(text)")
            let parsed = try Instant.commands(intent, width: 640, height: 400, pointer: (1, 2))
            #expect(parsed.count == 1, "\(text)")
        }
    }
}

@Suite struct AppCatalogTests {
    @Test func exactNamesLocalizedNamesAndAliases() {
        #expect(sampleCatalog.resolve("微信", folderOnly: false) == "WeChat")
        #expect(sampleCatalog.resolve("wechat", folderOnly: false) == "WeChat")
        #expect(sampleCatalog.resolve("Google  Chrome", folderOnly: false) == "Google Chrome")
        #expect(sampleCatalog.resolve("googlechrome", folderOnly: false) == "Google Chrome")
        #expect(sampleCatalog.resolve("Safari.app", folderOnly: false) == "Safari")
        #expect(sampleCatalog.resolve("谷歌浏览器", folderOnly: false) == "Google Chrome")
        #expect(sampleCatalog.resolve("chrome", folderOnly: false) == "Google Chrome")
        #expect(sampleCatalog.resolve("访达", folderOnly: false) == "Finder")
        #expect(sampleCatalog.resolve("下载", folderOnly: false) == "~/Downloads")
        #expect(sampleCatalog.resolve("Downloads", folderOnly: true) == "~/Downloads")
        #expect(sampleCatalog.resolve("微信", folderOnly: true) == nil)
    }

    @Test func aliasesOnlyNameInstalledApps() {
        // 钉钉 is in the alias table but not installed here.
        #expect(sampleCatalog.resolve("钉钉", folderOnly: false) == nil)
        let withLark = AppCatalog(apps: [InstalledApp(name: "Lark")])
        #expect(withLark.resolve("飞书", folderOnly: false) == "Lark")
    }

    @Test func nearMissesNeedOneCloseApp() {
        #expect(sampleCatalog.resolve("Saffari", folderOnly: false) == "Safari")
        #expect(sampleCatalog.resolve("Xcod", folderOnly: false) == "Xcode")
        #expect(sampleCatalog.resolve("Xcd", folderOnly: false) == nil)  // too short for a guess
        #expect(sampleCatalog.resolve("Mapss", folderOnly: false) == "Maps")
        // Two apps equally close: no guess.
        let two = AppCatalog(apps: [InstalledApp(name: "Notion"), InstalledApp(name: "Motion")], aliases: [])
        #expect(two.resolve("Lotion", folderOnly: false) == nil)
        #expect(two.resolve("Notion", folderOnly: false) == "Notion")
        // Folders need the exact name.
        #expect(sampleCatalog.resolve("Downloadz", folderOnly: true) == nil)
    }

    @Test func twoAppsWithTheSameNameAreNotGuessed() {
        let twins = AppCatalog(apps: [
            InstalledApp(name: "Editor", otherNames: ["编辑器"]), InstalledApp(name: "Editor Pro", otherNames: ["编辑器"]),
        ])
        #expect(twins.resolve("编辑器", folderOnly: false) == nil)
        #expect(twins.resolve("Editor Pro", folderOnly: false) == "Editor Pro")
    }

    @Test func editDistance() {
        func d(_ a: String, _ b: String, _ limit: Int = 5) -> Int {
            AppCatalog.distance(Array(a.unicodeScalars), Array(b.unicodeScalars), limit: limit)
        }
        #expect(d("crome", "chrome") == 1)
        #expect(d("kitten", "sitting") == 3)
        #expect(d("kitten", "sitting", 1) == 2)  // cut off above the limit
        #expect(d("", "abc") == 3)
    }

    @Test func chineseNumbers() {
        #expect(ChineseInstant.number("一") == 1)
        #expect(ChineseInstant.number("两") == 2)
        #expect(ChineseInstant.number("十") == 10)
        #expect(ChineseInstant.number("十二") == 12)
        #expect(ChineseInstant.number("二十") == 20)
        #expect(ChineseInstant.number("三十五") == 35)
        #expect(ChineseInstant.number("12") == 12)
        #expect(ChineseInstant.number("十两") == nil)
        #expect(ChineseInstant.number("一十") == nil)
        #expect(ChineseInstant.number("百") == nil)
    }
}
