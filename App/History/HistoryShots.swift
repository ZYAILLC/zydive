import AppCore
import AppKit
import SwiftUI

/// Renders the History window to PNG files in English and Chinese, light
/// and dark, without showing a window: each scene is drawn into an
/// off-screen bitmap with example tasks held in memory (nothing is read
/// from or written to the data folder). Used by `scripts/history-shots.sh`:
///
///     ZyDive --history-shots OUTPUT_DIR
///
/// Writes `<scene>-<language>-<light|dark>.png` and `accessibility.json`.
@MainActor
enum HistoryShots {
    struct Shot {
        let name: String
        var size: CGSize = ZyMetrics.historySize
        let scene: (HistoryBrowser, AppLanguage) -> AnyView
    }

    static func run(arguments: [String]) -> Int32 {
        guard let i = arguments.firstIndex(of: "--history-shots"), i + 1 < arguments.count else {
            FileHandle.standardError.write(Data("usage: \(Brand.appName) --history-shots OUTPUT_DIR\n".utf8))
            return 2
        }
        let out = URL(filePath: arguments[i + 1], directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            var report: [[String: Any]] = []
            for language in AppLanguage.allCases {
                let code = language.rawValue
                let suite = "\(Brand.slug)-history-shots-\(code)"
                let defaults = UserDefaults(suiteName: suite) ?? .standard
                defer { defaults.removePersistentDomain(forName: suite) }
                let l10n = L10n(defaults: defaults)
                l10n.setLanguage(language)
                for shot in shots {
                    for dark in [false, true] {
                        let file = "\(shot.name)-\(code)-\(dark ? "dark" : "light").png"
                        let browser = Samples.browser(language)
                        let view = shot.scene(browser, language)
                        let elements = try render(view, size: shot.size, l10n: l10n, dark: dark, to: out.appending(path: file))
                        report.append(["shot": file, "elements": elements])
                    }
                }
            }
            let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: out.appending(path: "accessibility.json"))
            print("wrote \(report.count) shots to \(out.path)")
            return 0
        } catch {
            FileHandle.standardError.write(Data("history shots failed: \(error)\n".utf8))
            return 1
        }
    }

    static func window(select: @escaping (HistoryBrowser) -> HistoryRecord.ID? = { _ in nil }) -> (
        HistoryBrowser, AppLanguage
    ) -> AnyView {
        { browser, _ in
            if let id = select(browser) { browser.select(id) }
            return AnyView(HistoryView(browser: browser, now: { Samples.now }))
        }
    }

    static let shots: [Shot] = [
        Shot(name: "history", scene: window()),
        Shot(name: "failed", scene: window { b in b.store.records.first { $0.result.status == .failed }?.id }),
        Shot(name: "explain", scene: window { b in b.store.records.first { $0.mode == .guide }?.id }),
        Shot(name: "other-tool", scene: window { b in b.store.records.first { $0.origin.isExternal }?.id }),
        Shot(name: "hidden-part", scene: window { b in b.store.records.first(where: \.redacted)?.id }),
        Shot(name: "search-none") { b, language in
            b.query = language == .english ? "invoice" : "发票"  // l10n-ignore
            return AnyView(HistoryView(browser: b, now: { Samples.now }))
        },
        Shot(name: "empty") { b, _ in
            b.store.deleteAll()
            return AnyView(HistoryView(browser: b, now: { Samples.now }))
        },
        Shot(name: "off") { b, _ in
            b.store.setRetention(.off)
            return AnyView(HistoryView(browser: b, now: { Samples.now }))
        },
        Shot(name: "save-routine", size: CGSize(width: 440, height: 300)) { b, _ in
            guard let record = b.store.records.first else { return AnyView(EmptyView()) }
            return AnyView(RoutineSheet(browser: b, record: record, close: {}))
        },
    ]

    static func render(_ scene: AnyView, size: CGSize, l10n: L10n, dark: Bool, to url: URL) throws -> [[String: String]] {
        let root = scene
            .interfaceLanguage(l10n)
            .frame(width: size.width, height: size.height)
            .background(SurfaceColors.background)
        let host = NSHostingView(rootView: root)
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // Never shown: the window only gives the view a backing store.
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let scale: CGFloat = 2
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)
        else { throw CocoaError(.fileWriteUnknown) }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
        let elements = IslandShots.accessibility(of: host)
        window.contentView = nil
        return elements
    }

    /// Example tasks for the pictures, in each language.
    @MainActor enum Samples {
        /// 15:00 today, local time (the list groups by the local day).
        static let now: Date = {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_797_552_000))
            return calendar.date(byAdding: .hour, value: 15, to: today) ?? today
        }()

        static func at(_ hoursAgo: Double) -> Date { now.addingTimeInterval(-hoursAgo * 3600) }

        static func step(_ key: String, _ args: [String] = [], _ ms: Int?, app: String?, status: StepUpdate.Status = .done)
            -> HistoryEntry
        {
            .step(HistoryStep(title: AppCore.HistoryText(key, args), status: status, durationMs: ms, app: app))
        }

        static func browser(_ language: AppLanguage) -> HistoryBrowser {
            let en = language == .english
            let store = HistoryStore(directory: nil, retention: .forever, now: { now })
            let mail = en ? "Mail" : "邮件"  // l10n-ignore
            let calendar = en ? "Calendar" : "日历"  // l10n-ignore
            let finder = en ? "Finder" : "访达"  // l10n-ignore
            let numbers = en ? "Numbers" : "表格"  // l10n-ignore
            let records = [
                HistoryRecord(
                    request: en
                        ? "Tell Lin Yue Thursday 3 pm works, then add it to my calendar"
                        : "回复林悦，周四下午三点可以，然后加到日历",  // l10n-ignore
                    redacted: false, origin: .user, startedAt: at(4.57), duration: 14, mode: .background,
                    model: en ? "ChatGPT plan" : "ChatGPT 订阅", apps: [mail, calendar],  // l10n-ignore
                    timeline: [
                        step("island.step.open", [mail], 800, app: mail),
                        step("island.step.type", [], 2100, app: mail),
                        .confirmation(
                            HistoryConfirmation(
                                kind: .send, password: false, target: en ? "Send" : "发送", app: mail, answer: .allowed)),  // l10n-ignore
                        step("island.step.click", [], 600, app: mail),
                        step("island.step.open", [calendar], 700, app: calendar),
                        step("island.step.press", ["⌘N"], 2000, app: calendar),
                    ],
                    result: HistoryResult(status: .done, failure: nil, summary: nil)),
                HistoryRecord(
                    request: en ? "Sort desktop screenshots by date" : "按日期整理桌面截图", redacted: false, origin: .user,  // l10n-ignore
                    startedAt: at(5.2), duration: 23, mode: .takeover, model: "gpt-6.1-terra", apps: [finder],
                    timeline: [
                        step("island.step.open", [finder], 500, app: finder),
                        step("island.step.click", [], 400, app: finder),
                        step("island.step.drag", [], nil, app: finder, status: .skipped),
                    ],
                    result: HistoryResult(status: .stopped, failure: .cancelled, summary: nil)),
                HistoryRecord(
                    request: en ? "Log in to the portal with password •••" : "用密码 ••• 登录门户网站", redacted: true,  // l10n-ignore
                    origin: .user, startedAt: at(6), duration: 9, mode: .background, model: "gpt-6.1-terra",
                    apps: ["Safari"],
                    timeline: [
                        step("island.step.click", [], 300, app: "Safari"),
                        .confirmation(
                            HistoryConfirmation(
                                kind: .credential, password: true, target: en ? "Password" : "密码", app: "Safari",  // l10n-ignore
                                answer: .allowed)),
                        .step(
                            HistoryStep(
                                title: AppCore.HistoryText("island.step.typePassword"), status: .done, durationMs: 200, app: "Safari",
                                secure: true)),
                    ],
                    result: HistoryResult(status: .done, failure: nil, summary: nil)),
                HistoryRecord(
                    request: en ? "Export the quote as a PDF" : "把报价单导出成 PDF", redacted: false, origin: .user,  // l10n-ignore
                    startedAt: at(20), duration: 31, mode: .background, model: "Gemini 3.5 Flash", apps: [numbers],
                    timeline: [
                        step("island.step.open", [numbers], 900, app: numbers),
                        step("island.step.click", [], 400, app: numbers),
                        step("island.step.click", [], nil, app: numbers, status: .failed),
                    ],
                    result: HistoryResult(status: .failed, failure: .notFound, summary: nil)),
                HistoryRecord(
                    request: en ? "Archive this week's newsletters" : "把这周的通讯邮件归档", redacted: false,  // l10n-ignore
                    origin: .externalTool(name: "Helper"), startedAt: at(22), duration: 18, mode: .background,
                    model: "gpt-6.1-terra", apps: [mail],
                    timeline: [
                        step("island.step.open", [mail], 700, app: mail),
                        step("island.step.click", [], 500, app: mail),
                        .confirmation(
                            HistoryConfirmation(
                                kind: .delete, password: false, target: en ? "Archive" : "归档", app: mail, answer: .declined)  // l10n-ignore
                        ),
                    ],
                    result: HistoryResult(status: .declined, failure: .refused, summary: nil)),
                HistoryRecord(
                    request: en ? "How to set a fixed IP address" : "怎么设置固定 IP", redacted: false, origin: .user,  // l10n-ignore
                    startedAt: at(26), duration: 6, mode: .guide, model: "Gemini 3.5 Flash", apps: [],
                    timeline: [],
                    result: HistoryResult(
                        status: .done, failure: nil,
                        summary: en
                            ? "Open System Settings, Network, your connection, Details, TCP/IP, then set Configure IPv4 to Manually."
                            : "打开系统设置 > 网络 > 当前连接 > 详细信息 > TCP/IP，把“配置 IPv4”改为“手动”。")),  // l10n-ignore
            ]
            for r in records { store.add(r) }
            return HistoryBrowser(store: store, routines: RoutineStore(directory: nil, now: { now }))
        }
    }
}
