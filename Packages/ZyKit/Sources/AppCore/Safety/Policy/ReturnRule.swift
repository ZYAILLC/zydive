// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// When Return may send, on top of the ported rule (`FieldRules.returnMaySend`):
/// browser address bars recognised in more ways (their Return then goes
/// through the new-site check instead), and chat apps, where Return always
/// asks.
public enum ReturnRule {
    // MARK: address bars

    /// Address bar names in Simplified Chinese browsers.
    ///
    /// UNVERIFIED: not yet read from the Chinese versions of Chrome, Edge,
    /// Safari and Firefox. Replace with the values accessibility reports
    /// there. Only counted in a known browser.
    public static let chineseAddressBarNames: Set<String> = [
        "地址和搜索栏", "地址栏", "搜索或输入网址", "输入搜索词或网址", "搜索或输入网站名称", "智能搜索栏",
    ]

    static let singleLineRoles: Set<String> = ["AXTextField", "AXComboBox", "field", "combobox"]

    static func same(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }

    /// Whether `app` is a known web browser, by bundle id or name.
    static func isBrowser(_ app: AppRef?) -> Bool {
        guard let app else { return false }
        return Browsers.isBrowser(bundleID: app.bundleID) || Browsers.isBrowser(name: app.name)
    }

    /// A browser's address bar: by the identifiers and English names the
    /// ported rule knows (in any app, as it reads them); by a Chinese name in
    /// a known browser; or by structure: a single-line text field in a
    /// browser's toolbar, known not to be inside a web page.
    public static func isAddressBar(_ focus: FocusInfo, app: AppRef?) -> Bool {
        let el = focus.element
        let role = el.role ?? ""
        guard singleLineRoles.contains(where: { same($0, role) }) || same(role, "AXSearchField") else { return false }
        if !same(role, "AXSearchField"), FieldRules.searchOrAddressField(el) { return true }
        if let id = el.identifier,
            FieldRules.addressBarIDs.contains(where: { same($0, Py.lower(Py.strip(id.scalars)).string) })
        {
            return true
        }
        guard isBrowser(app) else { return false }
        if el.names.contains(where: { n in chineseAddressBarNames.contains { same($0, Py.strip(n.scalars).string) } }) {
            return true
        }
        return singleLineRoles.contains(where: { same($0, role) }) && focus.inToolbar && focus.inWebArea == false
    }

    // MARK: chat apps

    /// Chat apps by bundle id (lowercase). Return in any of them asks.
    /// Ids not yet checked on a real install are marked.
    public static let chatAppIDs: Set<String> = [
        "com.tencent.xinwechat",  // WeChat
        "com.tencent.wework",  // WeCom (unverified)
        "com.tencent.weworkmac",  // WeCom (unverified)
        "com.tencent.qq",  // QQ
        "com.bytedance.lark",  // Lark (unverified)
        "com.electron.lark",  // Feishu / Lark (unverified)
        "com.bytedance.macos.feishu",  // Feishu (unverified)
        "com.alibaba.dingtalkmac",  // DingTalk (unverified)
        "com.tinyspeck.slackmacgap",  // Slack
        "com.hnc.discord",  // Discord
        "ru.keepcoder.telegram", "org.telegram.desktop",  // Telegram
        "net.whatsapp.whatsapp", "desktop.whatsapp",  // WhatsApp
        "com.apple.mobilesms",  // Messages
        "com.microsoft.teams", "com.microsoft.teams2",  // Teams
        "jp.naver.line.mac",  // LINE
        "org.whispersystems.signal-desktop",  // Signal
        "com.skype.skype",  // Skype
        "us.zoom.xos",  // Zoom (meeting chat)
    ]

    /// Chat apps by the name macOS reports (lowercase), for ids not listed.
    public static let chatAppNames: Set<String> = [
        "wechat", "微信", "wecom", "企业微信", "qq", "lark", "飞书", "feishu", "dingtalk", "钉钉", "slack", "discord",
        "telegram", "whatsapp", "messages", "信息", "microsoft teams", "teams", "line", "signal", "skype",
    ]

    /// A chat app: Return in it always asks.
    public static func isChatApp(_ app: AppRef?) -> Bool {
        guard let app else { return false }
        if let id = app.bundleID?.lowercased(), chatAppIDs.contains(id) { return true }
        var name = app.name.trimmingCharacters(in: .whitespaces).lowercased()
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        return chatAppNames.contains(name)
    }
}
