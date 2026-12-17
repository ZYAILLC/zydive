import Foundation

/// User-facing strings. English is the default; Simplified Chinese is chosen
/// explicitly with `--lang zh` or `ZYDIVE_LANG=zh`, never from the system locale.
public enum Lang: String, Sendable {
    case en, zh
}

public enum L10n {
    nonisolated(unsafe) public static var lang: Lang = .en

    public static func t(_ key: String, _ args: CVarArg...) -> String {
        let table = lang == .zh ? zh : en
        let format = table[key] ?? en[key] ?? key
        return args.isEmpty ? format : String(format: format, arguments: args)
    }

    static let en: [String: String] = [
        "login.continue": "Continue with ChatGPT: opening your browser to sign in…",
        "login.waiting": "Waiting for the browser to return (up to %d s)…",
        "login.success": "Signed in. ChatGPT plan usage is enabled for this app.",
        "login.notice": "You're using your ChatGPT plan. Eligible requests from ZyDive use your ChatGPT plan; manage usage in ChatGPT Settings → Usage (https://chatgpt.com/settings/usage). Plus: the 5-hour limit is shared by all apps that use your plan.",
        "login.planDisabled": "Signed in, but ChatGPT plan usage is not enabled for this app. Sign in again and allow plan usage, or use an API key instead.",
        "callback.ok.title": "ZyDive is signed in",
        "callback.ok.body": "You can close this window and return to ZyDive.",
        "callback.fail.title": "Sign-in did not complete",
        "callback.fail.body": "Return to ZyDive for details.",
        "refresh.done": "Token refreshed.",
        "refresh.skipped": "Another process already refreshed the token; using it.",
        "logout.revoked": "Signed out. The session was revoked.",
        "logout.unconfirmed": "Signed out locally, but remote revocation was not confirmed. You can disconnect ZyDive in ChatGPT Settings.",
        "logout.none": "Not signed in.",
        "models.header": "Models available to this ChatGPT account (slug — display name):",
        "bench.run": "run %d/%d  target=%@  first command %@ s  (headers %@ s, first delta %@ s)  → %@",
        "bench.summary": "%@: median %@ s, max %@ s to first command over %d runs (%d hits).",
        "results.written": "Results written to %@",
        "usage.limit": "Usage limit reached. Manage usage: https://chatgpt.com/settings/usage",
        "error.prefix": "error",
    ]

    static let zh: [String: String] = [
        "login.continue": "使用 ChatGPT 登录：正在打开浏览器……",
        "login.waiting": "等待浏览器返回（最多 %d 秒）……",
        "login.success": "已登录，本应用已开启 ChatGPT 套餐用量。",
        "login.notice": "正在使用你的 ChatGPT 套餐。ZyDive 的请求会使用你的 ChatGPT 套餐，可在 ChatGPT 设置 → 用量中管理（https://chatgpt.com/settings/usage）。Plus 的 5 小时用量由所有使用该套餐的应用共用。",
        "login.planDisabled": "已登录，但本应用没有开启套餐用量。请重新登录并允许使用套餐，或改用 API key。",
        "callback.ok.title": "ZyDive 已登录",
        "callback.ok.body": "可以关闭此窗口，回到 ZyDive。",
        "callback.fail.title": "登录没有完成",
        "callback.fail.body": "请回到 ZyDive 查看原因。",
        "refresh.done": "令牌已续期。",
        "refresh.skipped": "另一个进程已经续期，直接使用新令牌。",
        "logout.revoked": "已退出，会话已撤销。",
        "logout.unconfirmed": "已在本机退出，但没有确认远端撤销。可以在 ChatGPT 设置里断开 ZyDive。",
        "logout.none": "当前没有登录。",
        "models.header": "此 ChatGPT 账号可用的模型（slug — 显示名）：",
        "bench.run": "第 %d/%d 次  目标=%@  首条指令 %@ 秒（响应头 %@ 秒，首段文字 %@ 秒）→ %@",
        "bench.summary": "%1$@：%4$d 次中首条指令中位数 %2$@ 秒，最慢 %3$@ 秒（命中 %5$d 次）。",
        "results.written": "结果已写入 %@",
        "usage.limit": "用量已达上限。管理用量：https://chatgpt.com/settings/usage",
        "error.prefix": "错误",
    ]
}
