// The English and Simplified Chinese text for every key the safety policy
// hands to the interface (confirmations in the island, the notice shown
// when "Ask me first" is turned off). The island and settings screens copy
// these into their string tables when they show them; the test below keeps
// this list complete and its placeholders consistent until then.

enum ConfirmCopy {
    static let text: [String: (en: String, zh: String)] = [
        // send
        "island.confirm.send.title": ("Send from “%1$@” in %2$@?", "要在 %2$@ 中通过“%1$@”发送吗？"),
        "island.confirm.send.titleInApp": ("Send in %@?", "要在 %@ 中发送吗？"),
        "island.confirm.send.titleBare": ("Send this?", "要发送吗？"),
        "island.confirm.send.consequence": ("It can't be taken back once sent.", "发出后无法撤回。"),
        "island.confirm.send.allow": ("Send", "发送"),
        "island.confirm.send.refuse": ("Don't Send", "不发送"),
        // delete
        "island.confirm.delete.title": ("Delete with “%1$@” in %2$@?", "要在 %2$@ 中通过“%1$@”删除吗？"),
        "island.confirm.delete.titleInApp": ("Delete in %@?", "要在 %@ 中删除吗？"),
        "island.confirm.delete.titleBare": ("Delete this?", "要删除吗？"),
        "island.confirm.delete.consequence": ("Check that this is what you want to delete.", "请确认要删除的就是这些内容。"),
        "island.confirm.delete.allow": ("Delete", "删除"),
        "island.confirm.delete.refuse": ("Don't Delete", "不删除"),
        // delete for good
        "island.confirm.deleteForever.title": ("Delete for good with “%1$@” in %2$@?", "要在 %2$@ 中通过“%1$@”永久删除吗？"),
        "island.confirm.deleteForever.titleInApp": ("Delete for good in %@?", "要在 %@ 中永久删除吗？"),
        "island.confirm.deleteForever.titleBare": ("Delete for good?", "要永久删除吗？"),
        "island.confirm.deleteForever.consequence": ("This can't be undone.", "删除后无法恢复。"),
        "island.confirm.deleteForever.allow": ("Delete for Good", "永久删除"),
        "island.confirm.deleteForever.refuse": ("Don't Delete", "不删除"),
        // pay
        "island.confirm.pay.title": ("Pay with “%1$@” in %2$@?", "要在 %2$@ 中通过“%1$@”付款吗？"),
        "island.confirm.pay.titleInApp": ("Pay in %@?", "要在 %@ 中付款吗？"),
        "island.confirm.pay.titleBare": ("Pay?", "要付款吗？"),
        "island.confirm.pay.consequence": ("Money may be charged right away.", "可能会立即扣款。"),
        "island.confirm.pay.allow": ("Pay", "付款"),
        "island.confirm.pay.refuse": ("Don't Pay", "不付款"),
        // credential
        "island.confirm.credential.title": ("Sign in or authorize with “%1$@” in %2$@?", "要在 %2$@ 中通过“%1$@”登录或授权吗？"),
        "island.confirm.credential.titleInApp": ("Sign in or authorize in %@?", "要在 %@ 中登录或授权吗？"),
        "island.confirm.credential.titleBare": ("Sign in or authorize?", "要登录或授权吗？"),
        "island.confirm.credential.consequence": ("This gives access to your account.", "这会交出你的账号访问权限。"),
        "island.confirm.credential.allow": ("Allow", "允许"),
        "island.confirm.credential.refuse": ("Don't Allow", "不允许"),
        // password field
        "island.confirm.password.title": ("Type into the password field “%1$@” in %2$@?", "要在 %2$@ 的密码框“%1$@”中输入吗？"),
        "island.confirm.password.titleInApp": ("Type into a password field in %@?", "要在 %@ 的密码框中输入吗？"),
        "island.confirm.password.titleBare": ("Type into a password field?", "要在密码框中输入吗？"),
        "island.confirm.password.consequence": (
            "What will be typed is not shown here.", "这里不显示要输入的内容。"
        ),
        "island.confirm.password.allow": ("Type", "输入"),
        "island.confirm.password.refuse": ("Don't Type", "不输入"),
        // quit or close
        "island.confirm.quit.title": ("Quit or close with “%1$@” in %2$@?", "要在 %2$@ 中通过“%1$@”退出或关闭吗？"),
        "island.confirm.quit.titleInApp": ("Quit %@ or close its window?", "要退出 %@ 或关闭它的窗口吗？"),
        "island.confirm.quit.titleBare": ("Quit or close?", "要退出或关闭吗？"),
        "island.confirm.quit.consequence": ("Unsaved work may be lost.", "未保存的内容可能会丢失。"),
        "island.confirm.quit.allow": ("Close", "关闭"),
        "island.confirm.quit.refuse": ("Don't Close", "不关闭"),
        // a web site new to the task
        "island.confirm.site.titleInApp": ("Open a website you didn't name, in %@?", "要在 %@ 中打开你没有提到的网站吗？"),
        "island.confirm.site.titleBare": ("Open a website you didn't name?", "要打开你没有提到的网站吗？"),
        "island.confirm.site.consequence": (
            "Check the address: a link can carry your information to that site.", "请核对网址：链接可能把你的信息带到这个网站。"
        ),
        "island.confirm.site.allow": ("Open", "打开"),
        "island.confirm.site.refuse": ("Don't Open", "不打开"),
        // anything else
        "island.confirm.other.title": ("Go ahead with “%1$@” in %2$@?", "要在 %2$@ 中执行“%1$@”吗？"),
        "island.confirm.other.titleInApp": ("Go ahead in %@?", "要在 %@ 中继续执行吗？"),
        "island.confirm.other.titleBare": ("Go ahead?", "要继续执行吗？"),
        "island.confirm.other.consequence": ("This may not be undoable.", "此操作可能无法撤销。"),
        "island.confirm.other.allow": ("Go Ahead", "执行"),
        "island.confirm.other.refuse": ("Don't", "不执行"),
        // "Ask me first" turned off
        "settings.safety.askMeFirst.offNotice.title": ("Turn off Ask me first?", "要关闭“先问我”吗？"),
        "settings.safety.askMeFirst.offNotice.runs": (
            "Clear sends, and deletes that can be undone, will run without asking.",
            "明确的发送和可以恢复的删除将直接执行，不再询问。"
        ),
        "settings.safety.askMeFirst.offNotice.stillAsks": (
            "Quitting, closing windows, payments, passwords and sign-ins, permanent deletes, emptying the Trash, new websites and anything unclear still ask.",
            "退出、关闭窗口、付款、密码和登录、永久删除、清空废纸篓、新网址以及无法判断的操作仍会询问。"
        ),
        "settings.safety.askMeFirst.offNotice.otherTools": (
            "Actions from other AI tools and Antigravity always ask.", "来自其他 AI 工具和 Antigravity 的操作始终会询问。"
        ),
    ]
}
