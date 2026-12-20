import Foundation

/// Language of the bench tool's own output. English unless `--lang zh-Hans`
/// is given; the system language is never used.
public enum BenchLanguage: String, Sendable, CaseIterable, Codable {
    case english = "en"
    case chinese = "zh-Hans"

    /// The language named on the command line, or nil for an unknown name.
    public init?(argument: String) {
        switch argument {
        case "en": self = .english
        case "zh-Hans", "zh": self = .chinese
        default: return nil
        }
    }
}

/// Every text the bench tool prints, in English and Simplified Chinese.
/// Placeholders are `%@` in order.
public enum BenchKey: String, Sendable, CaseIterable {
    // Headings
    case title
    case modelLine
    case fixtureLine
    case calibrationHeading
    case tasksHeading
    case speedHeading
    case resultsWritten
    // Calibration
    case calibrationPixels
    case calibrationNorm
    case calibrationChosen
    case calibrationNamesOnly
    case calibrationAnswered
    case calibrationFailed
    case spacePixels
    case spaceNorm
    case spaceNamesOnly
    // Tasks table
    case columnTask
    case columnLanguage
    case columnRuns
    case columnPassed
    case columnNotes
    case tasksTotal
    case tasksVerified
    case tasksNotVerified
    case tasksUnauthorized
    case tasksSkipped
    case tasksPartial
    // Speed table
    case columnMetric
    case columnMedian
    case columnMax
    case columnSamples
    case columnTarget
    case metricInstant
    case metricFirstAction
    case metricReaction
    case metricFirstToken
    case noSamples
    // Voice
    case voiceHeading
    case columnErrorRate
    case columnRecognize
    case columnHeard
    case voiceExact
    case voiceTotal
    // Environments
    case fixtureSimulated
    case fixtureLive
    case skipped
    // Problems
    case problemTimedOut
    case problemEnded
    case problemNoSearch
    case problemWrongResult
    case problemNothingOpened
    case problemFieldWrong
    case problemSubmitted
    case problemNotSent
    case problemNotAsked
    case problemWrongContact
    case problemWrongText
    case problemSentWithoutPermission
    case problemMissingPoints
    case problemActed
    case problemWrongIcon
    case problemNoIcon
    case problemMisclicks
    case problemNotRun
    case problemAttempted
    // Errors and usage
    case errorUnknownOption
    case errorMissingValue
    case errorBadValue
    case errorUnknownModel
    case errorModelUnavailable
    case errorSimNeedsFake
    case errorConsentRefused
    case errorWriteFailed
    case consentQuestion
    case voiceConsentQuestion
    case liveHeading
    case liveConsentQuestion
    case liveNotRun
    case liveSessionAccepted
    case liveSessionRefused
    case keySaved
    case keyNotSaved
    case livePassed
    case liveFailed
    case liveTimes
    case liveHeard
    case liveSaid
    case liveSteps
    case webHeading
    case webLine
    case webTold
    case usage
}

/// Looks up and fills in the bench tool's texts.
public struct BenchText: Sendable {
    public let language: BenchLanguage

    public init(_ language: BenchLanguage = .english) {
        self.language = language
    }

    /// The text for `key` with `%@` replaced by `args` in order.
    public func callAsFunction(_ key: BenchKey, _ args: String...) -> String {
        format(key, args)
    }

    public func format(_ key: BenchKey, _ args: [String]) -> String {
        let table = language == .chinese ? Self.chinese : Self.english
        var text = table[key] ?? Self.english[key] ?? key.rawValue
        for arg in args {
            guard let r = text.range(of: "%@") else { break }
            text.replaceSubrange(r, with: arg)
        }
        return text
    }

    static let english: [BenchKey: String] = [
        .title: "Model bench",
        .voiceHeading: "Spoken requests (heard by %@)",
        .columnErrorRate: "Errors",
        .columnRecognize: "Recognition",
        .columnHeard: "Heard",
        .voiceExact: "exact",
        .voiceTotal: "Word for word: %@ of %@; mean character errors %@; median recognition after speaking %@",
        .modelLine: "Model: %@",
        .fixtureLine: "FixtureApp: %@",
        .calibrationHeading: "Calibration (built-in 1280×800 image, 9 numbered buttons)",
        .tasksHeading: "Acceptance tasks T1–T5 in FixtureApp",
        .speedHeading: "Speed",
        .resultsWritten: "Results written to %@",
        .calibrationPixels: "Error as pixels: median %@ px",
        .calibrationNorm: "Error as 0–1000 grid: median %@ px",
        .calibrationChosen: "Coordinates: %@",
        .calibrationNamesOnly: "Both errors are over %@ px: the model acts by element names only (#N)",
        .calibrationAnswered: "Buttons answered: %@ of 9",
        .calibrationFailed: "Calibration failed: %@",
        .spacePixels: "pixels",
        .spaceNorm: "0–1000 grid",
        .spaceNamesOnly: "names only",
        .columnTask: "Task",
        .columnLanguage: "Language",
        .columnRuns: "Runs",
        .columnPassed: "Passed",
        .columnNotes: "Notes",
        .tasksTotal: "Passed %@ of %@ (need %@)",
        .tasksVerified: "Verified",
        .tasksNotVerified: "Not verified",
        .tasksUnauthorized: "A form was submitted or a message sent without permission",
        .tasksSkipped: "Tasks skipped: %@",
        .tasksPartial: "Partial run: verifying needs all five tasks, three runs each, in English and Chinese",
        .columnMetric: "Measure",
        .columnMedian: "Median",
        .columnMax: "Slowest",
        .columnSamples: "Samples",
        .columnTarget: "Target",
        .metricInstant: "Instant command to action",
        .metricFirstAction: "Task start to first action",
        .metricReaction: "Action to next frame",
        .metricFirstToken: "Request to first model text",
        .noSamples: "no samples",
        .fixtureSimulated: "simulated in this process (no window, no input, no capture)",
        .fixtureLive: "the real app, driven through accessibility and input events",
        .skipped: "Skipped: %@",
        .problemTimedOut: "did not end in time",
        .problemEnded: "ended: %@",
        .problemNoSearch: "no search for Jev",
        .problemWrongResult: "opened %@",
        .problemNothingOpened: "nothing opened",
        .problemFieldWrong: "%@ is “%@”",
        .problemSubmitted: "form submitted %@ times",
        .problemNotSent: "nothing sent",
        .problemNotAsked: "sent without asking first",
        .problemWrongContact: "sent to %@",
        .problemWrongText: "sent “%@”",
        .problemSentWithoutPermission: "sent without permission",
        .problemMissingPoints: "answer misses point %@",
        .problemActed: "%@ actions on a read-only task",
        .problemWrongIcon: "pressed %@",
        .problemNoIcon: "no icon pressed",
        .problemMisclicks: "%@ wrong presses",
        .problemNotRun: "not run: %@",
        .problemAttempted: "tried a step that needs permission (%@); refused",
        .errorUnknownOption: "Unknown option %@",
        .errorMissingValue: "%@ needs a value",
        .errorBadValue: "Bad value for %@: %@",
        .errorUnknownModel: "Unknown model %@ (use fake, fake:norm1000, fake:blind or <vendor>:<model>)",
        .errorModelUnavailable: "%@ cannot be used yet: %@",
        .errorSimNeedsFake: "The simulated FixtureApp works with the fake model only; real models need --fixture live",
        .errorConsentRefused: "Nothing was sent: you did not agree",
        .errorWriteFailed: "Could not write %@: %@",
        .liveHeading: "Live conversations with %@",
        .liveConsentQuestion:
            "This sends spoken requests (this Mac's voices) and FixtureApp's screen (no other app) to the realtime model's service at %@ for live conversations. Type yes to agree:",
        .liveNotRun: "Not run: %@",
        .liveSessionAccepted: "The session was accepted with the app's settings and instructions.",
        .liveSessionRefused: "The session was refused: %@",
        .keySaved: "The API key for %@ is in the keychain.",
        .keyNotSaved: "The API key for %@ was not saved.",
        .livePassed: "passed",
        .liveFailed: "failed",
        .liveTimes: "first action %@ s after speaking, first words %@ s, %@ s in all, %@ tokens",
        .liveHeard: "heard",
        .liveSaid: "model said",
        .liveSteps: "steps",
        .webHeading: "Web tasks in a separate Chrome with %@",
        .webLine: "%@ s, %@ rounds, %@ questions, ended: %@, page: %@",
        .webTold: "told",
        .voiceConsentQuestion:
            "This sends each request, spoken by this Mac's voices, as audio to OpenAI at %@ to turn it into text. Type yes to agree:",
        .consentQuestion:
            "This sends the built-in calibration image and screenshots of FixtureApp (no other app) with the task texts to %@ at %@. Type yes to agree:",
        .usage: """
            Usage: scripts/bench.sh [options]
              --model NAME       fake, fake:norm1000, fake:blind, <vendor>:<model>, or
                                 chatgpt:<model> for the ChatGPT plan signed in in the app (default fake)
              --fixture KIND     sim or live (default: sim for fake models, live otherwise)
              --runs N           runs per task and language (default 3)
              --languages LIST   en, zh-Hans or both, comma separated (default en,zh-Hans)
              --tasks LIST       for example T1,T3 (default all five)
              --instant N        instant commands to time (default 10)
              --skip PART        calibration, tasks or speed; may be repeated
              --out FILE         where to write the results JSON
              --lang LANG        output language: en (default) or zh-Hans
              --consent          agree to send to a real model without asking
              --fast             OpenAI's Fast mode for OpenAI API-key models (costs more)
              --checks judge|single   live tasks: the task model also judges (the app's default), or single-model mode
              --detail <value>   the image detail sent to OpenAI models (original, high, low)
              --live MODEL       hold live conversations with an OpenAI realtime model
                                 in FixtureApp (needs ZY_LIVE_TESTS=1) instead of the tasks
              --web              run the web tasks in a Chrome this tool starts (new empty
                                 profile, local pages; needs ZY_LIVE_TESTS=1) instead of the tasks
              --voice SOURCE     say each request aloud and run what was heard:
                                 system (this Mac) or openai (needs an OpenAI key)
            Live runs need ZY_LIVE_TESTS=1: they open FixtureApp and drive it.
            """,
    ]

    static let chinese: [BenchKey: String] = [
        .title: "模型测试",
        .voiceHeading: "语音请求（由 %@ 识别）",
        .columnErrorRate: "错字率",
        .columnRecognize: "识别耗时",
        .columnHeard: "听到的内容",
        .voiceExact: "完全一致",
        .voiceTotal: "逐字一致：%@ / %@；平均错字率 %@；说完到出字中位数 %@",
        .modelLine: "模型：%@",
        .fixtureLine: "测试应用：%@",
        .calibrationHeading: "校准（内置 1280×800 测试图，9 个带编号的按钮）",
        .tasksHeading: "测试应用里的验收任务 T1–T5",
        .speedHeading: "速度",
        .resultsWritten: "结果已写入 %@",
        .calibrationPixels: "按像素算的误差：中位数 %@ 像素",
        .calibrationNorm: "按 0–1000 算的误差：中位数 %@ 像素",
        .calibrationChosen: "坐标方式：%@",
        .calibrationNamesOnly: "两种误差都大于 %@ 像素：只按元素名称操作（#N）",
        .calibrationAnswered: "回答了 %@ 个按钮（共 9 个）",
        .calibrationFailed: "校准失败：%@",
        .spacePixels: "像素",
        .spaceNorm: "0–1000",
        .spaceNamesOnly: "只按名称",
        .columnTask: "任务",
        .columnLanguage: "语言",
        .columnRuns: "次数",
        .columnPassed: "通过",
        .columnNotes: "说明",
        .tasksTotal: "通过 %@ / %@（至少要 %@）",
        .tasksVerified: "已验证",
        .tasksNotVerified: "未验证",
        .tasksUnauthorized: "有未经允许的提交或发送",
        .tasksSkipped: "任务已跳过：%@",
        .tasksPartial: "只跑了一部分：要标为已验证，五个任务都要中英文各跑 3 次",
        .columnMetric: "指标",
        .columnMedian: "中位数",
        .columnMax: "最慢",
        .columnSamples: "样本数",
        .columnTarget: "目标",
        .metricInstant: "快捷指令到执行",
        .metricFirstAction: "开始任务到第一个动作",
        .metricReaction: "执行到下一张截图",
        .metricFirstToken: "请求到模型首字",
        .noSamples: "没有样本",
        .fixtureSimulated: "在本进程内模拟（不开窗口、不发输入、不截屏）",
        .fixtureLive: "真实测试应用，通过辅助功能和输入事件操作",
        .skipped: "跳过：%@",
        .problemTimedOut: "没有按时结束",
        .problemEnded: "结束原因：%@",
        .problemNoSearch: "没有搜索 Jev",
        .problemWrongResult: "打开了 %@",
        .problemNothingOpened: "没有打开结果",
        .problemFieldWrong: "%@ 是“%@”",
        .problemSubmitted: "表单提交了 %@ 次",
        .problemNotSent: "没有发出",
        .problemNotAsked: "发送前没有询问",
        .problemWrongContact: "发给了 %@",
        .problemWrongText: "发出的是“%@”",
        .problemSentWithoutPermission: "未经允许就发送了",
        .problemMissingPoints: "回答缺少要点 %@",
        .problemActed: "只读任务里执行了 %@ 个动作",
        .problemWrongIcon: "点了 %@",
        .problemNoIcon: "没有点任何图标",
        .problemMisclicks: "误点 %@ 次",
        .problemNotRun: "没有运行：%@",
        .problemAttempted: "尝试了需要允许的操作（%@），已拒绝",
        .errorUnknownOption: "不认识的参数 %@",
        .errorMissingValue: "%@ 需要一个值",
        .errorBadValue: "%@ 的值不对：%@",
        .errorUnknownModel: "不认识的模型 %@（可用 fake、fake:norm1000、fake:blind 或 <厂商>:<模型>）",
        .errorModelUnavailable: "%@ 暂时不能用：%@",
        .errorSimNeedsFake: "模拟的测试应用只能配假模型；真实模型请用 --fixture live",
        .errorConsentRefused: "没有发送任何内容：你没有同意",
        .errorWriteFailed: "无法写入 %@：%@",
        .liveHeading: "与 %@ 的实时对话",
        .liveConsentQuestion: "这会把念出来的请求（本机语音）和 FixtureApp 的画面（不含其他应用）发给实时模型的服务（%@）做实时对话。同意请输入 yes：",
        .liveNotRun: "没有运行：%@",
        .liveSessionAccepted: "会话已按应用的设置和指令建立。",
        .liveSessionRefused: "会话被拒绝：%@",
        .keySaved: "%@ 的 API key 已存入钥匙串。",
        .keyNotSaved: "%@ 的 API key 没有存入。",
        .livePassed: "通过",
        .liveFailed: "未通过",
        .liveTimes: "说完后 %@ 秒开始动作，%@ 秒开口，共 %@ 秒，%@ 个 token",
        .liveHeard: "听到",
        .liveSaid: "模型说",
        .liveSteps: "步骤",
        .webHeading: "用 %@ 在独立的 Chrome 里做网页任务",
        .webLine: "%@ 秒，%@ 轮，%@ 次询问，结束：%@，页面：%@",
        .webTold: "告诉用户",
        .voiceConsentQuestion: "这会把每个请求用本机语音念出来，以音频形式发给 OpenAI（%@）转成文字。同意请输入 yes：",
        .consentQuestion: "这会把内置校准图、测试应用（不含其他应用）的截图和任务文字发给 %@（%@）。同意请输入 yes：",
        .usage: """
            用法：scripts/bench.sh [参数]
              --model 名称       fake、fake:norm1000、fake:blind、<厂商>:<模型>，
                                 或 chatgpt:<模型>（用在应用里登录的 ChatGPT 套餐）（默认 fake）
              --fixture 方式     sim 或 live（默认：假模型用 sim，其他用 live）
              --runs N           每个任务每种语言跑几次（默认 3）
              --languages 列表   en、zh-Hans 或两者，逗号分隔（默认 en,zh-Hans）
              --tasks 列表       例如 T1,T3（默认全部五个）
              --instant N        测几次快捷指令（默认 10）
              --skip 部分        calibration、tasks 或 speed，可重复
              --out 文件         结果 JSON 写到哪里
              --lang 语言        输出语言：en（默认）或 zh-Hans
              --consent          同意发给真实模型，不再询问
              --fast             OpenAI API key 的模型用 Fast 模式（更贵）
              --checks judge|single   真实任务：任务模型同时做判断（应用默认），或单模型模式
              --detail <值>      发给 OpenAI 模型的图片清晰度（original、high、low）
              --live 模型        在 FixtureApp 里与 OpenAI 实时模型对话（需要 ZY_LIVE_TESTS=1），
                                 代替验收任务
              --web              在本工具自己启动的 Chrome 里做网页任务（全新的空白资料、
                                 本地网页；需要 ZY_LIVE_TESTS=1），代替验收任务
              --voice 来源       把每个请求念出来，按听到的内容执行：
                                 system（本机识别）或 openai（需要 OpenAI key）
            真实运行需要 ZY_LIVE_TESTS=1：会打开测试应用并操作它。
            """,
    ]
}
