import AppCore
import Foundation
import Testing
import TestSupport

@testable import MacBridge

/// How much the contextual strings help with mixed Chinese and English
/// commands, measured on synthesized speech: the same 20 sentences spoken by
/// every installed mainland Chinese `say` voice, recognized in zh-CN by both
/// system engines, without and with the vocabulary push-to-talk builds.
///
/// Slow (several minutes), so it runs only with `ZY_SPEECH_BENCH=1`:
///
///     ZY_SPEECH_BENCH=1 scripts/test.sh swift --filter SpeechVocabularyBenchmarkTests
///
/// Set `ZY_SPEECH_BENCH_OUT=<file>` to also write the tables as Markdown.
/// Audio comes from `say -o` files (nothing is played aloud); no microphone,
/// window or screen is used.
@Suite(.serialized) struct SpeechVocabularyBenchmarkTests {
    struct Sentence: Sendable {
        let text: String
        /// Words that must come out right, as written.
        let terms: [String]
        /// For "打开 X": the app `open` should get.
        let opens: String?

        init(_ text: String, _ terms: [String], opens: String? = nil) {
            self.text = text
            self.terms = terms
            self.opens = opens
        }
    }

    static let sentences: [Sentence] = [
        Sentence("打开 Chrome", ["Chrome"], opens: "Google Chrome"),
        Sentence("在 GitHub 上新建 issue", ["GitHub", "issue"]),
        Sentence("打开 Xcode", ["Xcode"], opens: "Xcode"),
        Sentence("用 Slack 给小王发消息", ["Slack"]),
        Sentence("在 Notion 里新建一个页面", ["Notion"]),
        Sentence("打开 VS Code", ["VS Code"], opens: "Visual Studio Code"),
        Sentence("在 Figma 里导出 PNG", ["Figma", "PNG"]),
        Sentence("打开 Spotify", ["Spotify"], opens: "Spotify"),
        Sentence("把这个 PR 合并到 main 分支", ["PR", "main"]),
        Sentence("用 Chrome 打开 YouTube", ["Chrome", "YouTube"]),
        Sentence("在 Gmail 里回复这封邮件", ["Gmail"]),
        Sentence("打开 Slack", ["Slack"], opens: "Slack"),
        Sentence("在 Jira 上创建一个 bug", ["Jira", "bug"]),
        Sentence("打开 Figma", ["Figma"], opens: "Figma"),
        Sentence("在 Excel 里新建表格", ["Excel"]),
        Sentence("打开 Notion", ["Notion"], opens: "Notion"),
        Sentence("在 Docker 里重启容器", ["Docker"]),
        Sentence("在终端里运行 npm install", ["npm", "install"]),
        Sentence("在 Twitter 上发一条推文", ["Twitter"]),
        Sentence("打开 Safari 搜索 iPhone", ["Safari", "iPhone"]),
    ]

    /// A typical Mac's apps (not this Mac's: the benchmark must not depend
    /// on, or reveal, what the user has installed).
    static let installed: [InstalledApp] = [
        InstalledApp(name: "Google Chrome", bundleID: "com.google.Chrome"),
        InstalledApp(name: "Safari", bundleID: "com.apple.Safari"),
        InstalledApp(name: "Xcode", bundleID: "com.apple.dt.Xcode"),
        InstalledApp(name: "Visual Studio Code", otherNames: ["Code"], bundleID: "com.microsoft.VSCode"),
        InstalledApp(name: "Slack", bundleID: "com.tinyspeck.slackmacgap"),
        InstalledApp(name: "Notion", bundleID: "notion.id"),
        InstalledApp(name: "Figma", bundleID: "com.figma.Desktop"),
        InstalledApp(name: "Spotify", bundleID: "com.spotify.client"),
        InstalledApp(name: "zoom.us", bundleID: "us.zoom.xos"),
        InstalledApp(name: "WeChat", otherNames: ["微信"], bundleID: "com.tencent.xinWeChat"),
        InstalledApp(name: "Microsoft Excel", bundleID: "com.microsoft.Excel"),
        InstalledApp(name: "Microsoft Word", bundleID: "com.microsoft.Word"),
        InstalledApp(name: "Microsoft PowerPoint", bundleID: "com.microsoft.Powerpoint"),
        InstalledApp(name: "Docker", bundleID: "com.docker.docker"),
        InstalledApp(name: "Firefox", bundleID: "org.mozilla.firefox"),
        InstalledApp(name: "Arc", bundleID: "company.thebrowser.Browser"),
        InstalledApp(name: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92"),
        InstalledApp(name: "iTerm", bundleID: "com.googlecode.iterm2"),
        InstalledApp(name: "Postman", bundleID: "com.postmanlabs.mac"),
        InstalledApp(name: "Discord", bundleID: "com.hnc.Discord"),
        InstalledApp(name: "Telegram", bundleID: "ru.keepcoder.Telegram"),
        InstalledApp(name: "Obsidian", bundleID: "md.obsidian"),
        InstalledApp(name: "Raycast", bundleID: "com.raycast.macos"),
        InstalledApp(name: "1Password", bundleID: "com.1password.1password"),
        InstalledApp(name: "Lark", otherNames: ["飞书"], bundleID: "com.bytedance.lark.Feishu"),
        InstalledApp(name: "DingTalk", otherNames: ["钉钉"], bundleID: "com.alibaba.DingTalkMac"),
        InstalledApp(name: "Terminal", otherNames: ["终端"], bundleID: "com.apple.Terminal"),
        InstalledApp(name: "Finder", otherNames: ["访达"], bundleID: "com.apple.finder"),
        InstalledApp(name: "Notes", otherNames: ["备忘录"], bundleID: "com.apple.Notes"),
        InstalledApp(name: "Calendar", otherNames: ["日历"], bundleID: "com.apple.iCal"),
        InstalledApp(name: "Mail", otherNames: ["邮件"], bundleID: "com.apple.mail"),
        InstalledApp(name: "Messages", otherNames: ["信息"], bundleID: "com.apple.MobileSMS"),
        InstalledApp(name: "Music", otherNames: ["音乐"], bundleID: "com.apple.Music"),
        InstalledApp(name: "Photos", otherNames: ["照片"], bundleID: "com.apple.Photos"),
        InstalledApp(name: "Preview", otherNames: ["预览"], bundleID: "com.apple.Preview"),
        InstalledApp(name: "System Settings", otherNames: ["系统设置"], bundleID: "com.apple.systempreferences"),
        InstalledApp(name: "App Store", bundleID: "com.apple.AppStore"),
        InstalledApp(name: "Keynote", bundleID: "com.apple.iWork.Keynote"),
        InstalledApp(name: "Pages", bundleID: "com.apple.iWork.Pages"),
        InstalledApp(name: "Numbers", bundleID: "com.apple.iWork.Numbers"),
    ]

    /// The user's own common words (what the settings' word list holds).
    static let commonWords = [
        "GitHub", "issue", "PR", "main", "Slack", "Notion", "Figma", "PNG", "Jira", "bug", "Gmail", "YouTube",
        "Docker", "npm", "install", "Twitter", "iPhone", "VS Code", "Spotify", "Excel",
    ]

    /// What the Mac would report at the moment the key goes down.
    static func facts(commonWords: [String]) -> VocabularyInputs {
        VocabularyInputs(
            commonWords: commonWords, windowTitle: "Pull requests · GitHub — Google Chrome",
            runningApps: ["Google Chrome", "Finder", "Slack", "Terminal", "Xcode"],
            installedApps: installed.filter { $0.bundleID != "com.1password.1password" }.map(\.name))
    }

    struct Condition: Sendable {
        let name: String
        let engine: SpeechEngine
        let words: [String]
    }

    static var conditions: [Condition] {
        let apps = SpeechVocabulary.words(facts(commonWords: []))
        let full = SpeechVocabulary.words(facts(commonWords: commonWords))
        return [
            Condition(name: "transcriber, no words", engine: .transcriber, words: []),
            Condition(name: "transcriber, full words", engine: .transcriber, words: full),
            Condition(name: "dictation, no words", engine: .dictation, words: []),
            Condition(name: "dictation, app and window words", engine: .dictation, words: apps),
            Condition(name: "dictation, full words", engine: .dictation, words: full),
        ]
    }

    /// Lowercased, full-width forms folded, without spaces and punctuation.
    static func normalize(_ s: String) -> String {
        let folded = s.precomposedStringWithCompatibilityMapping.lowercased()
        return String(folded.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0)
                && !CharacterSet.symbols.contains($0)
        }.map(Character.init))
    }

    static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }

    /// One tally per condition.
    struct Tally {
        var sentences = 0
        var exact = 0
        var terms = 0
        var termsHeard = 0
        var editChars = 0
        var refChars = 0
        var opens = 0
        var opened: [NameTolerance: Int] = [:]
        var wrongOpens: [NameTolerance: Int] = [:]
        var seconds = 0.0

        mutating func add(_ sentence: Sentence, heard: String, seconds: Double, catalog: AppCatalog) {
            sentences += 1
            self.seconds += seconds
            let h = SpeechVocabularyBenchmarkTests.normalize(heard)
            let r = SpeechVocabularyBenchmarkTests.normalize(sentence.text)
            if h == r { exact += 1 }
            editChars += SpeechVocabularyBenchmarkTests.editDistance(Array(h), Array(r))
            refChars += r.count
            for term in sentence.terms {
                terms += 1
                if h.contains(SpeechVocabularyBenchmarkTests.normalize(term)) { termsHeard += 1 }
            }
            guard let expected = sentence.opens else { return }
            opens += 1
            for tolerance in NameTolerance.allCases {
                let context = InstantContext(resolver: Fixed(catalog: catalog, tolerance: tolerance))
                switch Instant.match(heard, context: context) {
                case .open(expected): opened[tolerance, default: 0] += 1
                case .open: wrongOpens[tolerance, default: 0] += 1
                default: break
                }
            }
        }
    }

    /// The catalog with one tolerance whatever the context asks.
    struct Fixed: OpenNameResolver {
        let catalog: AppCatalog
        let tolerance: NameTolerance

        func resolve(_ name: String, folderOnly: Bool) -> String? {
            catalog.resolve(name, folderOnly: folderOnly, tolerance: tolerance)
        }
    }

    static func zhVoices() -> [String] {
        let sample = SpeechSamples.Sample(
            locale: Locale(identifier: "zh-CN"), text: "", words: [], voices: [], languageCode: "zh_CN")
        return SpeechSamples.installedVoices(sample)
    }

    /// English voices for the English words of a bilingual speaker.
    static func enVoices() -> [String] {
        var out: [String] = []
        for code in ["en_US", "en_GB"] {
            let sample = SpeechSamples.Sample(
                locale: Locale(identifier: "en-US"), text: "", words: [], voices: [], languageCode: code)
            out += SpeechSamples.installedVoices(sample)
        }
        let wanted = ["Samantha", "Daniel (English (UK))", "Eddy (English (US))", "Flo (English (US))", "Reed (English (US))"]
        return wanted.filter { w in out.contains { $0 == w || $0.hasPrefix(w + " (") } }
    }

    static func percent(_ n: Int, _ d: Int) -> String {
        d == 0 ? "-" : String(format: "%.1f%%", Double(n) * 100 / Double(d))
    }

    /// One way of speaking the sentences.
    struct Speaker: Sendable {
        let group: String
        let label: String
        let synthesize: @Sendable (String) throws -> URL
    }

    static func speakers() -> [Speaker] {
        var out: [Speaker] = []
        for voice in zhVoices() {
            out.append(Speaker(group: "one Chinese voice reads it all", label: voice) { text in
                try SpeechSamples.synthesize(SpeechSamples.Sample(
                    locale: Locale(identifier: "zh-CN"), text: text, words: [], voices: [voice], languageCode: "zh_CN"))
            })
        }
        let chinese = zhVoices().first { $0.hasPrefix("Tingting") }
        if let chinese {
            for english in enVoices() {
                out.append(Speaker(group: "bilingual: Tingting + English voice", label: "Tingting + \(english)") { text in
                    try SpeechSamples.synthesizeMixed(text, chineseVoice: chinese, englishVoice: english)
                })
            }
        }
        return out
    }

    @Test(.enabled {
        guard ProcessInfo.processInfo.environment["ZY_SPEECH_BENCH"] == "1" else {
            printSkipped(
                "SpeechVocabularyBenchmarkTests.contextWordsOnMixedChineseAndEnglish",
                reason: "slow benchmark (set ZY_SPEECH_BENCH=1 to run it)")
            return false
        }
        let probe = SpeechSamples.Sample(
            locale: Locale(identifier: "zh-CN"), text: "", words: [], voices: [], languageCode: "zh_CN")
        if let reason = await SpeechSamples.unavailable(probe) {
            printSkipped("SpeechVocabularyBenchmarkTests.contextWordsOnMixedChineseAndEnglish", reason: reason)
            return false
        }
        return true
    })
    func contextWordsOnMixedChineseAndEnglish() async throws {
        let speakers = Self.speakers()
        try #require(!speakers.isEmpty, "no zh_CN voice for say")
        let conditions = Self.conditions
        let catalog = AppCatalog(apps: Self.installed)
        let blank = Array(repeating: Tally(), count: conditions.count)
        let tinting = "Tingting alone (the natural Chinese voice)"
        var groups: [String] = []
        var tallies: [String: [Tally]] = [:]
        var bySpeaker: [(String, [Tally])] = []
        var samples: [String] = []
        let clock = SystemSessionClock()
        for speaker in speakers {
            var mine = blank
            var keys = [speaker.group, "all"]
            if speaker.label.hasPrefix("Tingting") && !speaker.label.contains("+") { keys.append(tinting) }
            for key in keys where !groups.contains(key) { groups.append(key) }
            for sentence in Self.sentences {
                let url = try speaker.synthesize(sentence.text)
                defer { SpeechSamples.remove(url) }
                var heardLine: [String] = []
                for (i, condition) in conditions.enumerated() {
                    let start = clock.now()
                    let heard = try await SystemSpeechRecognizer.transcribe(
                        file: url, locale: Locale(identifier: "zh-CN"), contextualStrings: condition.words,
                        engine: condition.engine)
                    let seconds = clock.now() - start
                    mine[i].add(sentence, heard: heard, seconds: seconds, catalog: catalog)
                    for key in keys {
                        var t = tallies[key] ?? blank
                        t[i].add(sentence, heard: heard, seconds: seconds, catalog: catalog)
                        tallies[key] = t
                    }
                    heardLine.append(heard)
                }
                samples.append("| \(speaker.label) | \(sentence.text) | " + heardLine.joined(separator: " | ") + " |")
            }
            bySpeaker.append((speaker.label, mine))
        }

        var report: [String] = []
        report.append("\(Self.sentences.count) sentences per speaker; recognized in zh-CN.")
        for group in groups.sorted(by: { a, b in a == "all" ? false : b == "all" ? true : a < b }) {
            let rows = tallies[group] ?? blank
            report.append("")
            report.append("### \(group) (\(rows[0].sentences) recordings)")
            report.append("")
            report.append("| Condition | Words | Terms right | Sentences exact | Character error | Open X right: exact / typed / spoken | Wrong app opened: exact / spoken | Mean seconds |")
            report.append("|---|---|---|---|---|---|---|---|")
            for (i, c) in conditions.enumerated() {
                let t = rows[i]
                let opens = NameTolerance.allCases.map { Self.percent(t.opened[$0] ?? 0, t.opens) }.joined(separator: " / ")
                report.append(
                    "| \(c.name) | \(c.words.count) | \(Self.percent(t.termsHeard, t.terms)) (\(t.termsHeard)/\(t.terms)) | "
                        + "\(Self.percent(t.exact, t.sentences)) | \(Self.percent(t.editChars, t.refChars)) | \(opens) | "
                        + "\(t.wrongOpens[.exact] ?? 0) / \(t.wrongOpens[.spoken] ?? 0) | "
                        + "\(String(format: "%.2f", t.seconds / Double(max(t.sentences, 1)))) |")
            }
        }
        report.append("")
        report.append("### Terms right by speaker")
        report.append("")
        report.append("| Speaker | " + conditions.map(\.name).joined(separator: " | ") + " |")
        report.append("|---|" + String(repeating: "---|", count: conditions.count))
        for (label, rows) in bySpeaker {
            report.append("| \(label) | " + rows.map { Self.percent($0.termsHeard, $0.terms) }.joined(separator: " | ") + " |")
        }
        report.append("")
        report.append("### What was heard")
        report.append("")
        report.append("| Speaker | Said | " + conditions.map(\.name).joined(separator: " | ") + " |")
        report.append("|---|---|" + String(repeating: "---|", count: conditions.count))
        report += samples
        for line in report { print("BENCH \(line)") }
        if let out = ProcessInfo.processInfo.environment["ZY_SPEECH_BENCH_OUT"], !out.isEmpty {
            try (report.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }

        let all = tallies["all"] ?? blank
        // The transcriber ignores the words: identical results with and without.
        #expect(all[0].termsHeard == all[1].termsHeard && all[0].editChars == all[1].editChars)
        // Dictation does better with the words than without.
        #expect(all[4].termsHeard >= all[2].termsHeard)
        // Near misses never open an app the exact names would not have:
        // every wrong app comes from the recognizer, not from the guess.
        for t in all { #expect((t.wrongOpens[.spoken] ?? 0) == (t.wrongOpens[.exact] ?? 0)) }
    }
}
