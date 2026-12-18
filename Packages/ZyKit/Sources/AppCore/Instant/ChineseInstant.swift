import Foundation

/// The Chinese grammar. Whole sentences only, after dropping a polite lead
/// ("请", "帮我", "麻烦", "给我") and a trailing "一下", "吧" or punctuation:
///
///     打开 X、启动 X                     -> open "X" (an installed app, a common
///                                          folder or a web address; else the model)
///     向下滚动、往下滑、下翻、向上滚动…   -> 3 notches; "一点" 1, "多一点" 8
///     翻页、向下翻一页、往上翻页、向下翻 N 页 -> pages of 85% of the frame height
///     再来一次、继续滚、再往下            -> the last scroll again, within 15 s
///     后退、返回上一页、前进、刷新、重新加载 -> browser only
///     新建标签页、下一个标签页、上一个标签页 -> browser only
///     在页面里查找                       -> browser only, cmd+f
///     撤销 / 放大、缩小                  -> cmd+z / cmd+=, cmd+-
///     点击、点这里、双击、右键            -> at the pointer
///     停、停下、停止、取消               -> stop the current task
///
/// A bare "下一页" or "上一页" may mean a button on the page, so it goes to the
/// model, as does anything longer ("打开设置并关掉蓝牙", "输入给小王的回复").
enum ChineseInstant {
    /// Whether `text` has Chinese characters, so this grammar applies.
    static func applies(to text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
    }

    private static let politeLead = InstantRegex(#"^(?:请你?|帮我|帮忙|麻烦你?|给我)[\s,，、:：]*"#)
    private static let trailing = InstantRegex(#"(?:[\s。.!?~,、;…·]+|一下|吧)$"#)

    // MARK: phrases (on the text without spaces, Latin letters lowercased)

    private static let stop = InstantRegex(#"^(?:停|停下|停下来|停住|停止|停止任务|取消|取消任务|别动了?|算了|stop)$"#)

    private static let num = #"(\d{1,2}|[一二两三四五六七八九十]{1,3})"#
    private static let toward = #"(?:向|往|朝)?"#
    private static let scrollVerb = #"(?:滚动|滚|滑动|滑|翻|拉|移动)"#
    /// 向下滚动, 往下滑一点, 下翻, 向上滚动多一点, 往下滚 5 格.
    private static let scroll = InstantRegex(
        "^(?:" + toward + "(下|上)" + scrollVerb + "|" + scrollVerb + toward + "(下|上)(?:面|边)?)"
            + "(?:(多一点|多一些|多点|很多)|(一点点?|一点儿|一些|少许)|" + num + "(?:格|下|次|行))?$")
    /// 翻页, 翻两页, 向下翻一页, 往上翻页, 向下翻 3 页, 往下滚一屏, 向下翻半页.
    private static let pages = InstantRegex(
        "^(?:" + toward + "(下|上))?" + scrollVerb + "(?:(半)|" + num + "|一)?(?:个)?(?:页|屏)$")
    private static let again = InstantRegex(#"^(?:再来一次|再来一遍|再来|再滚一次|继续滚动?|继续滑动?|继续翻)$"#)
    private static let againALittle = InstantRegex(#"^(?:再来一点|再滚一点|再多一点|再一点)$"#)
    /// 再往下, 继续往上滚, 再往下滑一点.
    private static let againToward = InstantRegex(
        "^(?:再|继续)" + toward + "(下|上)" + "(?:" + scrollVerb + ")?(一点|一些)?$")

    private static let back = InstantRegex(#"^(?:后退|后退一页|回退|返回|返回上一页|回到上一页|退回上一页|返回前一页)$"#)
    private static let forward = InstantRegex(#"^(?:前进|前进一页)$"#)
    private static let reload = InstantRegex(#"^(?:刷新(?:一下)?(?:页面|网页)?|重新加载(?:一下)?(?:页面|网页)?|重新载入|重载(?:页面|网页)?)$"#)
    private static let newTab = InstantRegex(
        #"^(?:(?:新建|新开|打开)(?:一个)?(?:新的?)?标签页?|新标签页?|(?:打开)?(?:一个)?新的标签页?)$"#)
    private static let nextTab = InstantRegex(#"^(?:切换到|切到|转到|去)?(?:下一个|下个|后一个)标签页?$"#)
    private static let previousTab = InstantRegex(#"^(?:切换到|切到|转到|去|回到)?(?:上一个|上个|前一个)标签页?$"#)
    private static let find = InstantRegex(
        #"^(?:(?:在|于)?(?:页面|网页|本页|当前页面?|这个页面|此页)(?:里|中|内|上)?查找|页内查找|查找|打开查找栏?|打开查找功能)$"#)
    private static let undo = InstantRegex(#"^(?:撤销|撤消|撤销上一步|撤销操作)$"#)
    private static let zoom = InstantRegex(#"^(放大|缩小)(?:一点|一些|页面|网页)?$"#)
    private static let click = InstantRegex(
        #"^(?:点击?|单击|左键|左击)(?:这里|这儿|此处|那里|那儿)?$|^在?(?:这里|这儿|此处)(?:点击?|单击)$"#)
    private static let doubleClick = InstantRegex(#"^(?:双击)(?:这里|这儿|此处|那里|那儿)?$|^在?(?:这里|这儿|此处)双击$"#)
    private static let rightClick = InstantRegex(
        #"^(?:右键|右击|右键点击|右键单击|点右键|按右键)(?:这里|这儿|此处|那里|那儿)?$|^在?(?:这里|这儿|此处)(?:右键|右击)$"#)

    // MARK: open

    private static let openVerb = InstantRegex(#"^(?:打开|启动)(?:一下)?\s*([\s\S]+)$"#)
    /// Words that make "打开 X" a longer task for the model.
    private static let openTasky = InstantRegex(
        #"[,，、;；:：!?]|并|然后|再|里|和|跟|以后|之后|接着|同时|输入|搜索|发送|给"#)
    private static let appWord = InstantRegex(#"\s*(?:这个)?(?:应用程序|应用|程序|软件|app|application)$"#, caseInsensitive: true)
    private static let folderWord = InstantRegex(#"\s*(?:这个)?(?:文件夹|目录)$"#)

    static func match(_ text: String, _ ctx: InstantContext) -> InstantIntent? {
        let trimmed = text.pyStripped
        if trimmed.unicodeScalars.contains("\n") || trimmed.scalarCount > 80 { return nil }
        // Full-width letters, digits and punctuation as their plain forms.
        var s = trimmed.precomposedStringWithCompatibilityMapping
        while true {
            let before = s
            s = politeLead.removingFirst(in: s)
            s = trailing.removingFirst(in: s)
            s = s.pyStripped
            if s == before { break }
        }
        if s.isEmpty { return nil }
        // Quoted words are text to act on, never a command.
        if s.contains(where: { "\"'\u{201C}\u{201D}\u{2018}\u{2019}\u{300C}\u{300D}".contains($0) }) {
            return openCommand(s, ctx)
        }
        var compact = s.lowercased()
        compact.unicodeScalars.removeAll(where: Py.isSpace)

        if stop.full(compact) != nil { return .stop }

        // Browser shortcuts first: "打开新标签页" must not open an app named
        // "新标签页". Outside a browser these go to the model.
        if let keys = browserShortcut(compact) {
            return Browsers.isBrowser(ctx.app) ? .press(keys) : nil
        }
        if undo.full(compact) != nil { return .press(["cmd", "z"]) }
        if let m = zoom.full(compact) { return .press(m.group(1) == "放大" ? ["cmd", "="] : ["cmd", "-"]) }
        if click.full(compact) != nil { return .click(button: .left, count: 1) }
        if doubleClick.full(compact) != nil { return .click(button: .left, count: 2) }
        if rightClick.full(compact) != nil { return .click(button: .right, count: 1) }

        if let m = scroll.full(compact) {
            let sign = (m.group(1) ?? m.group(2)) == "下" ? 1 : -1
            var notches = Instant.defaultNotches
            if m.group(3) != nil {
                notches = 8
            } else if m.group(4) != nil {
                notches = 1
            } else if let n = m.group(5) {
                guard let v = number(n), (1...Instant.maxNotches).contains(v) else { return nil }
                notches = v
            }
            return .scroll(dx: 0, dy: sign * notches * Instant.notchPixels)
        }
        if let m = pages.full(compact) {
            let sign = m.group(1) == "上" ? -1.0 : 1.0
            if m.group(2) != nil { return .scrollPages(sign * 0.5) }
            var n = 1
            if let word = m.group(3) {
                guard let v = number(word), (1...Instant.maxPages).contains(v) else { return nil }
                n = v
            }
            return .scrollPages(sign * Double(n))
        }
        if again.full(compact) != nil {
            guard let last = ctx.recentScroll else { return nil }
            return .repeatScroll(dx: last.dx, dy: last.dy, scale: 1.0)
        }
        if againALittle.full(compact) != nil {
            guard let last = ctx.recentScroll else { return nil }
            return .repeatScroll(dx: last.dx, dy: last.dy, scale: 0.5)
        }
        if let m = againToward.full(compact) {
            // The same distance as the last scroll, in the direction said.
            guard let last = ctx.recentScroll, last.dy != 0 else { return nil }
            let sign = m.group(1) == "下" ? 1 : -1
            return .repeatScroll(dx: 0, dy: sign * abs(last.dy), scale: m.group(2) != nil ? 0.5 : 1.0)
        }
        return openCommand(s, ctx)
    }

    private static func browserShortcut(_ s: String) -> [String]? {
        if back.full(s) != nil { return ["cmd", "["] }
        if forward.full(s) != nil { return ["cmd", "]"] }
        if reload.full(s) != nil { return ["cmd", "r"] }
        if newTab.full(s) != nil { return ["cmd", "t"] }
        if nextTab.full(s) != nil { return ["control", "tab"] }
        if previousTab.full(s) != nil { return ["control", "shift", "tab"] }
        if find.full(s) != nil { return ["cmd", "f"] }
        return nil
    }

    /// "打开 X" / "启动 X": X at most 20 characters, no comma or joining word,
    /// and something this Mac can open (an installed app, a common folder or
    /// a web address). Anything else goes to the model.
    private static func openCommand(_ s: String, _ ctx: InstantContext) -> InstantIntent? {
        guard let m = openVerb.full(s), var name = m.group(1)?.pyStripped else { return nil }
        if let q = EnglishInstant.unquoted(name) ?? cornerQuoted(name) { name = q.pyStripped }
        if name.isEmpty || name.scalarCount > Instant.maxChineseOpenChars { return nil }
        // A web address, spelled in plain ASCII without spaces, opens only
        // when `open` accepts it as it is.
        if !name.containsSpace, name.unicodeScalars.allSatisfy(\.isASCII), let link = InstantLinks.link(name) {
            return LinkCheck.error(link) == nil && link.scalarCount <= LineGrammar.maxOpenChars ? .open(link) : nil
        }
        if openTasky.search(name) != nil { return nil }
        let saidFolder = folderWord.search(name) != nil
        name = folderWord.removingFirst(in: name)
        let withoutAppWord = appWord.removingFirst(in: name).pyStripped
        if !withoutAppWord.isEmpty { name = withoutAppWord }
        name = name.pyStripped
        guard !name.isEmpty, !name.contains(where: { "/:\\".contains($0) }),
            let resolved = ctx.resolver?.resolve(name, folderOnly: saidFolder, tolerance: ctx.nameTolerance)
        else { return nil }
        return .open(resolved)
    }

    private static func cornerQuoted(_ s: String) -> String? {
        let t = s.scalars
        guard t.count >= 2, t.first == "\u{300C}", t.last == "\u{300D}" else { return nil }
        return Array(t[1..<(t.count - 1)]).string
    }

    /// 1-99 in digits or Chinese numerals (一, 两, 十, 二十三).
    static func number(_ s: String) -> Int? {
        if let v = instantDigits(s) { return v }
        let digits: [Character: Int] = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        let c = Array(s)
        switch c.count {
        case 1:
            if c[0] == "十" { return 10 }
            return digits[c[0]]
        case 2:
            if c[0] == "十", let u = digits[c[1]], c[1] != "两" { return 10 + u }
            if c[1] == "十", let t = digits[c[0]], c[0] != "一" { return t * 10 }
            return nil
        case 3:
            guard c[1] == "十", let t = digits[c[0]], let u = digits[c[2]], c[0] != "一", c[2] != "两" else { return nil }
            return t * 10 + u
        default:
            return nil
        }
    }
}
