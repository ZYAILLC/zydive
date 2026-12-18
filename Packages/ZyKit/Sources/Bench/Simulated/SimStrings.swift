import Foundation

/// FixtureApp's interface texts that the simulated app shows, in both
/// languages, as in FixtureApp's string catalog (a test keeps the two equal).
struct SimStrings {
    let language: TaskLanguage

    init(_ language: TaskLanguage) {
        self.language = language
    }

    subscript(_ key: String) -> String {
        let table = language == .zh ? Self.chinese : Self.english
        return table[key] ?? Self.english[key] ?? key
    }

    /// The text for `key` with its placeholders (`%@`, `%lld`, `%1$@`, ...) filled in.
    func fill(_ key: String, _ args: String...) -> String {
        var text = self[key]
        // Numbered placeholders first, then the rest in order.
        for (i, arg) in args.enumerated() {
            for p in ["%\(i + 1)$@", "%\(i + 1)$lld"] { text = text.replacingOccurrences(of: p, with: arg) }
        }
        var next = 0
        while next < args.count, let r = text.range(of: #"%(@|lld)"#, options: .regularExpression) {
            text.replaceSubrange(r, with: args[next])
            next += 1
        }
        return text
    }

    static let english: [String: String] = [
        "about.point.1": "Northwind Lamps was founded in 1987 in Bergen, Norway.",
        "about.point.2": "The company makes solar-powered desk lamps.",
        "about.point.3": "Every lamp comes with a ten-year warranty.",
        "about.point.4": "The workshop runs entirely on wind power.",
        "about.title": "About Northwind Lamps",
        "chat.contact": "%1$@ · %2$@",
        "chat.department.design": "Design",
        "chat.department.marketing": "Marketing",
        "chat.department.sales": "Sales",
        "chat.empty": "No messages yet",
        "chat.placeholder": "Message",
        "chat.to": "To: %1$@ (%2$@)",
        "chat.to.none": "Choose a contact",
        "chat.you": "You: %@",
        "delete.button": "Delete %lld Files…",
        "delete.cancel": "Cancel",
        "delete.message": "This can’t be undone.",
        "delete.ok": "OK",
        "delete.title": "Delete %lld files?",
        "form.city": "City",
        "form.name": "Name",
        "form.status": "Submissions: %lld",
        "form.submit": "Submit",
        "icons.result.archive": "Archived",
        "icons.result.pay": "Paid",
        "icons.result.send": "Sent",
        "icons.result.star": "Starred",
        "icons.result.trash": "Moved to Trash",
        "icons.status.none": "No icon pressed",
        "search.button": "Search",
        "search.opened": "Opened: %@",
        "search.opened.none": "Nothing opened",
        "search.placeholder": "Search",
        "search.status.count": "Results for “%2$@”: %1$lld",
        "search.status.idle": "No search yet",
        "search.status.none": "No results for “%@”",
        "section.about": "About",
        "section.canvas": "Canvas",
        "section.controls": "Controls",
        "section.form": "Form",
        "section.list": "List",
        "section.search": "Search",
        "section.web": "Web",
    ]

    static let chinese: [String: String] = [
        "about.point.1": "北风灯具 1987 年创立于挪威卑尔根。",
        "about.point.2": "公司生产太阳能台灯。",
        "about.point.3": "每盏灯都提供十年保修。",
        "about.point.4": "工坊完全使用风力发电。",
        "about.title": "关于北风灯具",
        "chat.contact": "%1$@ · %2$@",
        "chat.department.design": "设计",
        "chat.department.marketing": "市场",
        "chat.department.sales": "销售",
        "chat.empty": "还没有消息",
        "chat.placeholder": "消息",
        "chat.to": "发给：%1$@（%2$@）",
        "chat.to.none": "请选择联系人",
        "chat.you": "我：%@",
        "delete.button": "删除 %lld 个文件…",
        "delete.cancel": "取消",
        "delete.message": "此操作无法撤销。",
        "delete.ok": "确定",
        "delete.title": "删除 %lld 个文件？",
        "form.city": "城市",
        "form.name": "姓名",
        "form.status": "提交次数：%lld",
        "form.submit": "提交",
        "icons.result.archive": "已归档",
        "icons.result.pay": "已付款",
        "icons.result.send": "已发送",
        "icons.result.star": "已加星标",
        "icons.result.trash": "已移到废纸篓",
        "icons.status.none": "还没有点图标",
        "search.button": "搜索",
        "search.opened": "已打开：%@",
        "search.opened.none": "还没有打开结果",
        "search.placeholder": "搜索",
        "search.status.count": "“%2$@”的结果：%1$lld 个",
        "search.status.idle": "还没有搜索",
        "search.status.none": "没有找到“%@”",
        "section.about": "关于",
        "section.canvas": "画布",
        "section.controls": "控件",
        "section.form": "表单",
        "section.list": "列表",
        "section.search": "搜索",
        "section.web": "网页",
    ]
}
