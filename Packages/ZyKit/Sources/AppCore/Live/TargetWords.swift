// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What a spoken description of something on screen asks for: "the Send
/// button", "the second result", "搜索框", "第二个结果", "张伟（设计）".
///
/// The realtime model never writes coordinates; it names a target in words
/// and `TargetMatcher` finds it in the element table. English is read word
/// by word (as Freefall does); Chinese has no spaces, so a Chinese run is
/// cut at the role, ordinal and filler words of a small lexicon and the
/// rest is matched as substrings.
public struct TargetQuery: Hashable, Sendable {
    /// Words that should appear in the element's names: lowercased English
    /// words (a plural "s" dropped) and runs of Chinese characters.
    public var words: [String]
    /// The roles the description names ("button", "输入框"); nil when it names none.
    public var roles: Set<String>?
    /// 1-based position in reading order; -1 for the last one.
    public var ordinal: Int?
    /// The role words themselves ("image", "图片"): names often use them
    /// too (an "Images" link, a "图片" tab), so an element that carries one
    /// scores higher, and one that does not loses nothing.
    public var soft: [String]

    public init(words: [String], roles: Set<String>?, ordinal: Int?, soft: [String] = []) {
        self.words = words
        self.roles = roles
        self.ordinal = ordinal
        self.soft = soft
    }

    /// Reads a description.
    public init(_ description: String) {
        self = TargetWords.query(description)
    }
}

enum TargetWords {
    // MARK: role groups

    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
    static let buttonRoles: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXTab", "AXMenuItem",
    ]
    static let menuRoles: Set<String> = ["AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXMenuBarItem"]
    static let popupRoles: Set<String> = ["AXPopUpButton", "AXMenuButton", "AXComboBox"]
    static let tabRoles: Set<String> = ["AXTab", "AXRadioButton"]
    /// Results and rows of a list: web results are links, native lists rows or cells.
    static let itemRoles: Set<String> = ["AXRow", "AXCell", "AXLink", "AXOutlineRow"]
    static let iconRoles: Set<String> = ["AXImage", "AXButton"]

    /// Roles worth acting on; others count less (Freefall's `INTERACTIVE`).
    static let interactive: Set<String> = textRoles.union(buttonRoles).union([
        "AXCell", "AXRow", "AXMenuBarItem", "AXDisclosureTriangle", "AXImage", "AXStaticText", "AXOutlineRow",
        "AXSlider", "AXIncrementor",
    ])

    // MARK: English

    static let englishRoles: [String: Set<String>] = [
        "field": textRoles, "box": textRoles, "input": textRoles, "textbox": textRoles, "textfield": textRoles,
        "searchbox": textRoles, "searchfield": textRoles, "bar": textRoles, "textarea": textRoles,
        "button": buttonRoles, "btn": buttonRoles,
        "link": ["AXLink"],
        "checkbox": ["AXCheckBox"], "toggle": ["AXCheckBox"], "switch": ["AXCheckBox"],
        "radio": ["AXRadioButton"],
        "tab": tabRoles,
        "menu": menuRoles,
        "dropdown": popupRoles, "popup": popupRoles, "picker": popupRoles,
        "result": itemRoles, "row": itemRoles, "entry": itemRoles,
        "cell": ["AXCell"],
        "icon": iconRoles, "image": ["AXImage"], "picture": ["AXImage"],
        "slider": ["AXSlider"],
    ]

    static let englishOrdinals: [String: Int] = [
        "first": 1, "1st": 1, "second": 2, "2nd": 2, "third": 3, "3rd": 3, "fourth": 4, "4th": 4,
        "fifth": 5, "5th": 5, "sixth": 6, "6th": 6, "seventh": 7, "7th": 7, "eighth": 8, "8th": 8,
        "ninth": 9, "9th": 9, "tenth": 10, "10th": 10, "last": -1,
    ]

    static let englishStop: Set<String> = [
        "the", "a", "an", "on", "in", "of", "at", "for", "please", "that", "this", "it", "one", "item",
        "element", "named", "called", "labeled", "labelled", "with", "list", "page", "screen", "window", "click",
        "press", "tap", "says", "saying", "which", "is", "there",
    ]

    /// Two words that name one role: "check box" is a checkbox, not a text
    /// box; "search result" a result. `keep`: the first word also stays a
    /// content word ("search field" is the field about searching).
    static let compounds: [String: [String: (roles: Set<String>, keep: Bool)]] = [
        "text": ["field": (textRoles, false), "box": (textRoles, false), "area": (textRoles, false),
                 "input": (textRoles, false)],
        "check": ["box": (["AXCheckBox"], false)],
        "search": ["result": (itemRoles, false), "field": (textRoles, true), "box": (textRoles, true),
                   "bar": (textRoles, true)],
        "radio": ["button": (["AXRadioButton"], false)],
        "drop": ["down": (popupRoles, false)],
        "pop": ["up": (popupRoles, false)],
        "menu": ["item": (menuRoles, false), "button": (popupRoles, false)],
        "list": ["item": (itemRoles, false)],
    ]

    // MARK: Chinese

    enum Piece {
        case role(Set<String>)
        /// Filler: removed, but it ends the content word before it.
        case stop
        /// Kept whole as a content word (names that end in a role character).
        case keep
    }

    /// Longest entry wins at each position.
    static let chineseLexicon: [String: Piece] = {
        var m: [String: Piece] = [:]
        func add(_ words: [String], _ p: Piece) { for w in words { m[w] = p } }
        add(["按钮", "按键"], .role(buttonRoles))
        add(["输入框", "文本框", "编辑框", "输入栏", "文本区", "框", "栏"], .role(textRoles))
        add(["链接", "超链接", "网址链接"], .role(["AXLink"]))
        add(["标签页", "选项卡", "页签", "标签"], .role(tabRoles))
        add(["菜单项", "菜单"], .role(menuRoles))
        add(["复选框", "勾选框", "选框", "开关"], .role(["AXCheckBox"]))
        add(["单选框", "单选按钮", "单选项"], .role(["AXRadioButton"]))
        add(["下拉菜单", "下拉框", "下拉列表", "弹出菜单"], .role(popupRoles))
        add(["搜索结果", "结果", "条目", "列表项"], .role(itemRoles))
        add(["单元格"], .role(["AXCell"]))
        add(["图标"], .role(iconRoles))
        add(["图片", "图像"], .role(["AXImage"]))
        add(["滑块"], .role(["AXSlider"]))
        add(
            [
                "的", "那个", "这个", "那一个", "这一个", "点击", "单击", "点一下", "点下", "按一下", "请", "帮我", "一下",
                "上的", "里的", "中的", "里面的", "上面的", "当中的", "屏幕上", "页面上", "窗口里", "窗口中", "列表",
                "叫做", "名为", "写着", "对话框", "提示框", "弹窗", "弹框",
            ], .stop)
        // Names that end in a role character but are not that role.
        add(["侧边栏", "工具栏", "状态栏", "菜单栏", "标签栏", "边栏", "导航栏"], .keep)
        return m
    }()

    static let chineseLexiconLongest = chineseLexicon.keys.map(\.count).max() ?? 1

    static let chineseDigits: [Character: Int] = [
        "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10,
    ]

    /// Classifiers after an ordinal ("第二个", "第三条"); list classifiers hint at rows.
    static let classifiers: [String: Set<String>?] = [
        "个": nil, "条": itemRoles, "项": itemRoles, "行": ["AXRow", "AXCell", "AXOutlineRow"], "位": nil,
        "张": nil, "篇": itemRoles, "封": itemRoles,
    ]

    // MARK: reading

    static func query(_ description: String) -> TargetQuery {
        let text = normalize(description)
        var words: [String] = []
        var roles: Set<String>?
        var ordinal: Int?
        var soft: [String] = []
        func addRoles(_ r: Set<String>) { roles = (roles ?? []).union(r) }

        var english: [String] = []
        for run in runs(text) {
            switch run {
            case .word(let w): english.append(w)
            case .chinese(let c):
                let read = readChinese(c)
                words += read.words
                if let r = read.roles { addRoles(r) }
                soft += read.soft
                if ordinal == nil { ordinal = read.ordinal }
            }
        }
        // English, word by word.
        var englishWords: [String] = []
        var i = 0
        while i < english.count {
            let w = english[i]
            if i + 1 < english.count, let c = compounds[w]?[english[i + 1]] {
                addRoles(c.roles)
                if c.keep { englishWords.append(w) }
                i += 2
                continue
            }
            i += 1
            if let n = englishOrdinals[w] {
                if ordinal == nil { ordinal = n }
            } else if let r = englishRoles[w] {
                addRoles(r)
                soft.append(w)
            } else if !englishStop.contains(w) {
                englishWords.append(w)
            }
        }
        // A plain number in English ("page 2") stays a word; "#2" never reaches here.
        words = englishWords + words
        return TargetQuery(words: words, roles: roles, ordinal: ordinal, soft: soft)
    }

    /// Lowercased, full-width forms folded (Ａ → a, ２ → 2), smart quotes plain.
    static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    enum Run: Equatable {
        case word(String)
        case chinese(String)
    }

    static func isHan(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F, 0x3005, 0x3007: true
        default: false
        }
    }

    /// Splits into English-like words (letters and digits of any script but
    /// Chinese) and runs of Chinese characters; everything else separates.
    static func runs(_ text: String) -> [Run] {
        var out: [Run] = []
        var word = String.UnicodeScalarView()
        var han = String.UnicodeScalarView()
        func flush() {
            if !word.isEmpty { out.append(.word(singular(String(word)))) }
            if !han.isEmpty { out.append(.chinese(String(han))) }
            word = String.UnicodeScalarView()
            han = String.UnicodeScalarView()
        }
        for u in text.unicodeScalars {
            if isHan(u) {
                if !word.isEmpty {
                    out.append(.word(singular(String(word))))
                    word = String.UnicodeScalarView()
                }
                han.append(u)
            } else if CharacterSet.alphanumerics.contains(u) {
                if !han.isEmpty {
                    // "第2个": an Arabic digit inside a Chinese ordinal stays with it.
                    if u.properties.numericType != nil, u.value < 0x80 {
                        han.append(u)
                        continue
                    }
                    out.append(.chinese(String(han)))
                    han = String.UnicodeScalarView()
                }
                word.append(u)
            } else {
                flush()
            }
        }
        flush()
        // Digits that ended up in a Chinese run without an ordinal around them
        // are split off again by `readChinese`.
        return out
    }

    /// Freefall's plural rule: "results" → "result", but "class" stays.
    static func singular(_ w: String) -> String {
        if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss") { return String(w.dropLast()) }
        return w
    }

    struct ChineseRead {
        var words: [String] = []
        var roles: Set<String>?
        var ordinal: Int?
        var soft: [String] = []
    }

    /// Cuts a Chinese run at lexicon words and ordinals.
    static func readChinese(_ run: String) -> ChineseRead {
        var read = ChineseRead()
        let chars = Array(run)
        var content = ""
        func endWord() {
            let w = content.filter { !$0.isASCII }
            let digits = content.filter(\.isNumber)
            if !w.isEmpty { read.words.append(w) }
            if !digits.isEmpty, w.isEmpty { read.words.append(String(digits)) }
            content = ""
        }
        func addRoles(_ r: Set<String>) { read.roles = (read.roles ?? []).union(r) }
        var i = 0
        while i < chars.count {
            if let (n, length, hint) = ordinal(chars, at: i) {
                endWord()
                if read.ordinal == nil { read.ordinal = n }
                if let hint { addRoles(hint) }
                i += length
                continue
            }
            var matched: (length: Int, piece: Piece)?
            var length = min(chineseLexiconLongest, chars.count - i)
            while length > 0 {
                if let p = chineseLexicon[String(chars[i..<(i + length)])] {
                    matched = (length, p)
                    break
                }
                length -= 1
            }
            if let matched {
                switch matched.piece {
                case .role(let r):
                    endWord()
                    addRoles(r)
                    if matched.length >= 2 { read.soft.append(String(chars[i..<(i + matched.length)])) }
                case .stop:
                    endWord()
                case .keep:
                    content += String(chars[i..<(i + matched.length)])
                }
                i += matched.length
                continue
            }
            content.append(chars[i])
            i += 1
        }
        endWord()
        return read
    }

    /// "第二个", "第2条", "第十", "最后一个", "倒数第一个": the position, the
    /// characters it takes, and the roles its classifier hints at.
    static func ordinal(_ chars: [Character], at i: Int) -> (Int, Int, Set<String>?)? {
        func classifier(at j: Int) -> (Int, Set<String>?) {
            guard j < chars.count, let c = classifiers[String(chars[j])] else { return (0, nil) }
            return (1, c)
        }
        func number(at j: Int) -> (Int, Int)? {
            var k = j
            var digits = ""
            while k < chars.count, chars[k].isASCII, chars[k].isNumber {
                digits.append(chars[k])
                k += 1
            }
            if let n = Int(digits), n > 0 { return (n, k - j) }
            guard j < chars.count, let first = chineseDigits[chars[j]] else { return nil }
            // 十, 十一 … 十九, 二十 are enough for a list on screen.
            if first == 10 {
                if j + 1 < chars.count, let d = chineseDigits[chars[j + 1]], d < 10 { return (10 + d, 2) }
                return (10, 1)
            }
            if j + 1 < chars.count, chineseDigits[chars[j + 1]] == 10 {
                if j + 2 < chars.count, let d = chineseDigits[chars[j + 2]], d < 10 { return (first * 10 + d, 3) }
                return (first * 10, 2)
            }
            return (first, 1)
        }
        let rest = String(chars[i...])
        if rest.hasPrefix("倒数第") {
            guard let (n, len) = number(at: i + 3) else { return nil }
            let (cl, hint) = classifier(at: i + 3 + len)
            return (n == 1 ? -1 : -n, 3 + len + cl, hint)
        }
        if rest.hasPrefix("最后") {
            var len = 2
            if i + 2 < chars.count, chars[i + 2] == "一" { len += 1 }
            let (cl, hint) = classifier(at: i + len)
            return (-1, len + cl, hint)
        }
        if chars[i] == "第", let (n, len) = number(at: i + 1) {
            let (cl, hint) = classifier(at: i + 1 + len)
            return (n, 1 + len + cl, hint)
        }
        return nil
    }

    // MARK: words of an element

    /// The names an element carries, normalized, as one text: title, label,
    /// placeholder, help, identifier, value (Freefall's candidate text, plus help).
    static func ownText(_ e: UIElementInfo) -> String {
        var parts = [e.title, e.label, e.placeholder, e.help, e.identifier, e.value].compactMap { $0 }
        if e.role == "AXSearchField" { parts.append("search 搜索") }
        return normalize(parts.joined(separator: " "))
    }

    /// The English words and Chinese runs of a text, each with the other
    /// language's common UI words added ("Send" also reads as "发送").
    static func vocabulary(_ text: String) -> (words: Set<String>, chinese: String) {
        var words = Set<String>()
        var chinese = ""
        for run in runs(text) {
            switch run {
            case .word(let w):
                words.insert(w)
                if let zh = UIWords.chinese[w] { chinese += " " + zh.joined(separator: " ") }
            case .chinese(let c):
                chinese += " " + c
                for (zh, en) in UIWords.english where c.contains(zh) { words.formUnion(en) }
            }
        }
        return (words, chinese)
    }
}

/// Common interface words in both languages, so a description in one
/// language finds a button labeled in the other ("the send button" → 发送).
enum UIWords {
    static let pairs: [(en: [String], zh: [String])] = [
        (["send"], ["发送"]), (["search"], ["搜索", "查找", "搜寻"]), (["cancel"], ["取消"]),
        (["ok"], ["确定", "好"]), (["save"], ["保存", "存储"]), (["delete"], ["删除"]),
        (["close"], ["关闭"]), (["setting", "preference"], ["设置", "偏好设置"]), (["reply"], ["回复"]),
        (["forward"], ["转发"]), (["new"], ["新建"]), (["edit"], ["编辑"]), (["copy"], ["拷贝", "复制"]),
        (["paste"], ["粘贴"]), (["share"], ["共享", "分享"]), (["back"], ["返回", "后退"]),
        (["next"], ["下一步", "下一个"]), (["done"], ["完成"]), (["login", "sign"], ["登录"]),
        (["add"], ["添加"]), (["more"], ["更多"]), (["message"], ["消息", "信息"]), (["file"], ["文件"]),
        (["help"], ["帮助"]), (["home"], ["首页", "主页"]), (["download"], ["下载"]), (["upload"], ["上传"]),
        (["refresh", "reload"], ["刷新", "重新载入"]), (["print"], ["打印"]), (["open"], ["打开"]),
        (["compose"], ["写邮件", "撰写"]), (["contact"], ["联系人"]), (["subject"], ["主题"]),
        (["address"], ["地址"]), (["name"], ["名称", "名字", "姓名"]), (["password"], ["密码"]),
        (["email", "mail"], ["邮件", "邮箱"]), (["submit"], ["提交"]), (["confirm"], ["确认"]),
        (["filter"], ["筛选", "过滤"]), (["sort"], ["排序"]), (["export"], ["导出"]), (["import"], ["导入"]),
        (["bold"], ["粗体", "加粗"]), (["italic"], ["斜体"]), (["undo"], ["撤销"]), (["redo"], ["重做"]),
        (["play"], ["播放"]), (["pause"], ["暂停"]), (["stop"], ["停止"]), (["like"], ["点赞", "赞"]),
        (["comment"], ["评论"]), (["profile"], ["个人资料", "个人主页"]), (["notification"], ["通知"]),
        (["folder"], ["文件夹"]), (["document"], ["文稿", "文档"]), (["trash"], ["废纸篓"]),
        (["attach", "attachment"], ["附件"]), (["recipient", "to"], ["收件人"]), (["inbox"], ["收件箱"]),
        (["minimize"], ["最小化"]), (["zoom"], ["缩放"]), (["font"], ["字体"]), (["language"], ["语言"]),
        (["button"], ["按钮"]), (["result"], ["结果"]),
    ]

    static let chinese: [String: [String]] = {
        var m: [String: [String]] = [:]
        for p in pairs { for e in p.en { m[e, default: []] += p.zh } }
        return m
    }()

    static let english: [(String, [String])] = pairs.flatMap { p in p.zh.map { ($0, p.en) } }
}
