import AppCore
import Foundation

/// Element tables of typical screens, as the element reader lists them,
/// and descriptions the realtime model might give for their elements.
enum TargetFixtures {
    static func el(
        _ id: Int, _ role: String, title: String? = nil, label: String? = nil, placeholder: String? = nil,
        value: String? = nil, layer: Layer? = nil, _ x: Int, _ y: Int, _ w: Int, _ h: Int
    ) -> UIElementInfo {
        UIElementInfo(
            id: id, role: role, title: title, label: label, placeholder: placeholder, value: value, layer: layer,
            rect: PixelRect(x: x, y: y, width: w, height: h))
    }

    static func table(_ id: String, _ items: [UIElementInfo]) -> ElementTable {
        ElementTable(
            id: id, frameSeq: 1, items: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }), truncated: false,
            width: 1280, height: 800)
    }

    /// A browser with web search results for "Jev".
    static let searchEnglish = table(
        "search-en",
        [
            el(1, "AXTextField", label: "Address and search bar", 200, 40, 800, 30),
            el(2, "AXSearchField", placeholder: "Search", value: "Jev", 300, 120, 500, 36),
            el(3, "AXButton", title: "Search", 810, 120, 90, 36),
            el(4, "AXLink", title: "All", 300, 170, 40, 20),
            el(5, "AXLink", title: "Images", 350, 170, 60, 20),
            el(6, "AXLink", title: "News", 420, 170, 50, 20),
            el(7, "AXLink", title: "Videos", 480, 170, 60, 20),
            el(8, "AXStaticText", value: "About 1,200 results", 300, 200, 200, 18),
            el(9, "AXLink", title: "Jev – Wikipedia", 300, 240, 400, 24),
            el(10, "AXLink", title: "Jev (singer) official site", 300, 320, 380, 24),
            el(11, "AXLink", title: "Jev on Instagram", 300, 400, 390, 24),
            el(12, "AXLink", title: "Jev lyrics and songs", 300, 480, 400, 24),
            el(13, "AXLink", title: "Next", 300, 700, 50, 20),
            el(14, "AXButton", label: "Settings", 1150, 40, 30, 30),
            el(15, "AXButton", label: "Back", 20, 40, 30, 30),
            el(16, "AXButton", label: "Reload", 60, 40, 30, 30),
        ])

    /// A mail app with the message list and a reply being written.
    static let mailEnglish = table(
        "mail-en",
        [
            el(1, "AXButton", title: "New Message", 20, 20, 80, 28),
            el(2, "AXButton", title: "Reply", 110, 20, 60, 28),
            el(3, "AXButton", title: "Reply All", 180, 20, 70, 28),
            el(4, "AXButton", title: "Forward", 260, 20, 70, 28),
            el(5, "AXButton", title: "Delete", 340, 20, 60, 28),
            el(6, "AXButton", title: "Archive", 410, 20, 60, 28),
            el(7, "AXSearchField", placeholder: "Search", 900, 20, 200, 28),
            el(8, "AXRow", label: "Lin Yue — Thursday plan", 20, 80, 400, 50),
            el(9, "AXRow", label: "Weekly report", 20, 130, 400, 50),
            el(10, "AXRow", label: "Invoice 2026-11", 20, 180, 400, 50),
            el(11, "AXTextField", label: "To", 450, 80, 600, 24),
            el(12, "AXTextField", label: "Subject", 450, 110, 600, 24),
            el(13, "AXTextArea", label: "Message body", 450, 140, 600, 400),
            el(14, "AXButton", title: "Send", 1000, 560, 60, 28),
            el(15, "AXButton", title: "Attach", 930, 560, 60, 28),
            el(16, "AXCheckBox", title: "Request read receipt", 450, 560, 200, 20),
        ])

    /// A settings window with a sheet open over it.
    static let settingsEnglish = table(
        "settings-en",
        [
            el(1, "AXRadioButton", title: "General", 300, 100, 80, 30),
            el(2, "AXRadioButton", title: "Appearance", 390, 100, 80, 30),
            el(3, "AXRadioButton", title: "Privacy", 480, 100, 80, 30),
            el(4, "AXCheckBox", title: "Launch at login", 300, 160, 200, 20),
            el(5, "AXPopUpButton", title: "Language", value: "English", 300, 200, 150, 24),
            el(6, "AXSlider", label: "Volume", 300, 240, 200, 20),
            el(7, "AXButton", title: "Reset", 300, 600, 80, 28),
            el(8, "AXTextField", label: "Profile name", layer: .sheet, 400, 300, 300, 24),
            el(9, "AXButton", title: "Cancel", layer: .sheet, 500, 360, 80, 28),
            el(10, "AXButton", title: "Save", layer: .sheet, 590, 360, 80, 28),
            el(11, "AXButton", title: "Cancel", 700, 600, 80, 28),
        ])

    /// A chat app in Chinese, with two contacts called 张伟.
    static let chatChinese = table(
        "chat-zh",
        [
            el(1, "AXSearchField", placeholder: "搜索", 20, 20, 240, 28),
            el(2, "AXButton", label: "添加", 270, 20, 28, 28),
            el(3, "AXRow", label: "张伟", value: "设计 · 稿子改好了", 60, 60, 280, 60),
            el(4, "AXRow", label: "张伟", value: "财务 · 报销单已提交", 60, 120, 280, 60),
            el(5, "AXRow", label: "林悦", value: "周四三点开会", 60, 180, 280, 60),
            el(6, "AXRow", label: "产品群", value: "新版本已上线", 60, 240, 280, 60),
            el(7, "AXStaticText", value: "张伟", 360, 20, 100, 24),
            el(8, "AXButton", label: "更多", 1200, 20, 28, 28),
            el(9, "AXTextArea", label: "输入消息", 360, 600, 860, 120),
            el(10, "AXButton", label: "表情", 360, 570, 24, 24),
            el(11, "AXButton", label: "文件", 390, 570, 24, 24),
            el(12, "AXButton", label: "截图", 420, 570, 24, 24),
            el(13, "AXButton", title: "发送", 1150, 730, 70, 30),
            el(14, "AXRadioButton", label: "聊天", 0, 300, 50, 40),
            el(15, "AXRadioButton", label: "通讯录", 0, 350, 50, 40),
            el(16, "AXRadioButton", label: "收藏", 0, 400, 50, 40),
        ])

    /// A browser with web search results in Chinese.
    static let searchChinese = table(
        "search-zh",
        [
            el(1, "AXTextField", label: "地址和搜索栏", 200, 40, 800, 30),
            el(2, "AXSearchField", placeholder: "输入搜索词", 300, 120, 500, 36),
            el(3, "AXButton", title: "搜索", 810, 120, 90, 36),
            el(4, "AXTab", title: "网页", 300, 170, 50, 22),
            el(5, "AXTab", title: "图片", 360, 170, 50, 22),
            el(6, "AXTab", title: "视频", 420, 170, 50, 22),
            el(7, "AXTab", title: "新闻", 480, 170, 50, 22),
            el(8, "AXStaticText", value: "找到约 1200 条结果", 300, 200, 200, 18),
            el(9, "AXLink", title: "Jev - 维基百科", 300, 240, 400, 24),
            el(10, "AXLink", title: "Jev 官方网站", 300, 320, 360, 24),
            el(11, "AXLink", title: "Jev 的微博", 300, 400, 380, 24),
            el(12, "AXLink", title: "Jev 歌词大全", 300, 480, 400, 24),
            el(13, "AXLink", title: "下一页", 300, 700, 50, 20),
            el(14, "AXButton", label: "设置", 1150, 40, 30, 30),
        ])

    struct Case: CustomStringConvertible, Sendable {
        let table: ElementTable
        let description: String
        /// The element meant; nil when nothing on screen fits.
        let expected: Int?

        init(_ table: ElementTable, _ description: String, _ expected: Int?) {
            self.table = table
            self.description = description
            self.expected = expected
        }

        var descriptionText: String { "\(table.id): \(description)" }
    }

    static let english: [Case] = [
        Case(searchEnglish, "search field", 2),
        Case(searchEnglish, "the Search button", 3),
        Case(searchEnglish, "address bar", 1),
        Case(searchEnglish, "second result", 10),
        Case(searchEnglish, "the first result", 9),
        Case(searchEnglish, "last result", 12),
        Case(searchEnglish, "the Images link", 5),
        Case(searchEnglish, "News", 6),
        Case(searchEnglish, "next page", 13),
        Case(searchEnglish, "settings button", 14),
        Case(searchEnglish, "the Instagram result", 11),
        Case(searchEnglish, "the Download button", nil),
        Case(chatChinese, "the send button", 13),
        Case(chatChinese, "search box", 1),
        Case(mailEnglish, "New Message button", 1),
        Case(mailEnglish, "reply all", 3),
        Case(mailEnglish, "the To field", 11),
        Case(mailEnglish, "subject field", 12),
        Case(mailEnglish, "message body", 13),
        Case(mailEnglish, "Send", 14),
        Case(mailEnglish, "attach button", 15),
        Case(mailEnglish, "read receipt checkbox", 16),
        Case(mailEnglish, "the second row", 9),
        Case(mailEnglish, "the Weekly report email", 9),
        Case(mailEnglish, "delete button", 5),
        Case(settingsEnglish, "Appearance tab", 2),
        Case(settingsEnglish, "launch at login checkbox", 4),
        Case(settingsEnglish, "language dropdown", 5),
        Case(settingsEnglish, "the Cancel button in the sheet", 9),
        Case(settingsEnglish, "volume slider", 6),
    ]

    static let chinese: [Case] = [
        Case(chatChinese, "搜索框", 1),
        Case(chatChinese, "发送按钮", 13),
        Case(chatChinese, "张伟（设计）", 3),
        Case(chatChinese, "财务的张伟", 4),
        Case(chatChinese, "第三行", 5),
        Case(chatChinese, "最后一行", 6),
        Case(chatChinese, "消息输入框", 9),
        Case(chatChinese, "表情按钮", 10),
        Case(chatChinese, "通讯录标签", 15),
        Case(chatChinese, "截图", 12),
        Case(chatChinese, "林悦", 5),
        Case(chatChinese, "产品群", 6),
        Case(chatChinese, "更多", 8),
        Case(chatChinese, "添加按钮", 2),
        Case(mailEnglish, "发送", 14),
        Case(searchChinese, "地址栏", 1),
        Case(searchChinese, "搜索框", 2),
        Case(searchChinese, "搜索按钮", 3),
        Case(searchChinese, "第二个结果", 10),
        Case(searchChinese, "第一条结果", 9),
        Case(searchChinese, "最后一个搜索结果", 12),
        Case(searchChinese, "图片标签页", 5),
        Case(searchChinese, "新闻", 7),
        Case(searchChinese, "下一页", 13),
        Case(searchChinese, "设置按钮", 14),
        Case(searchChinese, "维基百科那个结果", 9),
        Case(searchChinese, "微博链接", 11),
        Case(searchChinese, "登录按钮", nil),
        Case(settingsEnglish, "取消按钮", 9),
        Case(settingsEnglish, "保存", 10),
    ]
}
