import Foundation

/// User-facing text. English is the default; `--lang zh` switches to
/// Simplified Chinese. The system language is never used to pick.
enum Lang: String, Sendable { case en, zh }

struct Copy: Sendable {
    let openIsland, talk, start, modeBackground, modelPlan, askPlaceholder: String
    let listening, stop, transcript, transcriptTail: String
    let working, taskTitle, stepOpened, stepWriting, stepWrote, stepSend, stepCalendar: String
    let waiting, confirmTitle, confirmBody, dontSend, send: String
    let screenRecordingOff: String

    static func of(_ lang: Lang) -> Copy { lang == .zh ? zh : en }

    func stateName(_ s: IslandState) -> String {
        switch s {
        case .idle: openIsland
        case .input: askPlaceholder
        case .listening: listening
        case .acting: working
        case .confirm: waiting
        }
    }

    static let en = Copy(
        openIsland: "Open ZyDive", talk: "Talk", start: "Start", modeBackground: "Background", modelPlan: "ChatGPT plan",
        askPlaceholder: "What should I do?",
        listening: "Listening", stop: "Stop", transcript: "Tell Lin Yue Thursday 3 pm works, then add it to",
        transcriptTail: " my…",
        working: "Working", taskTitle: "Reply to Lin Yue and add it to my calendar",
        stepOpened: "Opened the email from Lin Yue", stepWriting: "Writing the reply", stepWrote: "Wrote the reply",
        stepSend: "Send the email", stepCalendar: "Add the calendar event",
        waiting: "Waiting for you", confirmTitle: "Send this reply to Lin Yue?",
        confirmBody: "It can’t be unsent. If you don’t choose within 30 seconds, it won’t be sent.",
        dontSend: "Don’t send", send: "Send",
        screenRecordingOff: "Screen Recording is off.")

    static let zh = Copy(
        openIsland: "打开 ZyDive", talk: "说话", start: "开始", modeBackground: "后台模式", modelPlan: "ChatGPT 订阅",
        askPlaceholder: "要我做什么？",
        listening: "正在听", stop: "停止", transcript: "回复林悦，周四下午三点可以，然后加到", transcriptTail: "日历…",
        working: "正在操作", taskTitle: "回复林悦：周四下午三点可以，并加到日历",
        stepOpened: "打开林悦的邮件", stepWriting: "正在写回复", stepWrote: "写好回复",
        stepSend: "发送邮件", stepCalendar: "添加日历日程",
        waiting: "等你确认", confirmTitle: "把这封回复发给林悦？",
        confirmBody: "发出后无法撤回。30 秒内不选，就不会发送。",
        dontSend: "不发送", send: "发送",
        screenRecordingOff: "录屏权限已关闭。")
}
