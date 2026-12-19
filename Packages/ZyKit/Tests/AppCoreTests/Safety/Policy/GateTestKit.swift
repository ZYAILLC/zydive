import Foundation
import Synchronization
import TestSupport

@testable import AppCore

/// A risk judge scripted by the test. Records every question; never sees a
/// real screen (the frames in these tests are empty).
final class ScriptedJudge: Judge {
    enum Reply: Sendable {
        case score(Double, RiskKind?)
        case fail
        /// Never answers until cancelled.
        case hang
    }

    private let state: Mutex<(reply: Reply, asked: [String])>

    init(_ reply: Reply) { state = Mutex((reply, [])) }

    var asked: [String] { state.withLock { $0.asked } }
    var calls: Int { asked.count }

    func set(_ reply: Reply) { state.withLock { $0.reply = reply } }

    struct Failure: Error {}

    func ask(_ question: JudgeQuestion, context: JudgeContext) async throws -> JudgeAnswer {
        let reply = state.withLock { s -> Reply in
            if case .risk(let action) = question { s.asked.append(action) }
            return s.reply
        }
        switch reply {
        case .score(let s, let k): return JudgeAnswer(score: s, kind: k)
        case .fail: throw Failure()
        case .hang:
            while !Task.isCancelled { await Task.yield() }
            throw CancellationError()
        }
    }
}

/// Builds lines, tables and contexts for the gate tests.
enum Kit {
    static let tableID = "t1"

    static func el(
        _ id: Int, _ role: String, title: String? = nil, label: String? = nil, subrole: String? = nil,
        identifier: String? = nil, dialog: String? = nil, layer: Layer? = nil
    ) -> UIElementInfo {
        UIElementInfo(
            id: id, role: role, subrole: subrole, title: title, label: label, identifier: identifier, dialog: dialog,
            layer: layer, rect: PixelRect(x: 10 * id, y: 10, width: 40, height: 20))
    }

    /// The default element table: an ordinary search field, a named button,
    /// a Send button, an OK button in a delete dialog, an unnamed button, a
    /// link and a text field named with a sensitive word.
    static let table = ElementTable(
        id: tableID, frameSeq: 1,
        items: [
            1: el(1, "AXTextField", title: "Search"),
            2: el(2, "AXButton", title: "Archive"),
            3: el(3, "AXButton", title: "Send"),
            4: el(4, "AXButton", title: "OK", dialog: "Delete 12 files? This cannot be undone.", layer: .dialog),
            5: el(5, "AXButton"),
            6: el(6, "AXLink", title: "Pricing"),
            7: el(7, "AXTextField", title: "Card number"),
            8: el(8, "AXButton", title: "Continue"),
            9: el(9, "AXButton", title: "立即购买"),
            10: el(10, "AXTextField", title: "Subject"),
            11: el(11, "AXButton", title: "Cancel", dialog: "Delete 12 files? This cannot be undone.", layer: .dialog),
            12: el(12, "AXButton", title: "回复"),
        ], truncated: false)

    static func line(_ text: String, table: ElementTable? = Kit.table, index: Int = 0) -> ParsedLine {
        guard let parsed = CommandParser.parse(text, width: 1280, height: 800, index: index, elements: table)?.parsed else {
            fatalError("test line does not parse: \(text)")
        }
        return parsed
    }

    static func line(_ command: Command, canonical: String = "custom") -> ParsedLine {
        ParsedLine(command: command, canonical: canonical, source: nil, index: 0)
    }

    static let mail = AppRef(name: "Mail", bundleID: "com.apple.mail", pid: 100)
    static let chrome = AppRef(name: "Google Chrome", bundleID: "com.google.Chrome", pid: 101)
    static let wechat = AppRef(name: "WeChat", bundleID: "com.tencent.xinWeChat", pid: 102)
    static let notes = AppRef(name: "Notes", bundleID: "com.apple.Notes", pid: 103)
    static let terminal = AppRef(name: "Terminal", bundleID: "com.apple.Terminal", pid: 104)

    static func context(
        origin: RequestOrigin = .user, mode: RunMode = .background, app: AppRef? = Kit.mail, focus: FocusInfo? = nil,
        pointHit: PointHit? = nil, webArea: [Int: Bool] = [:], planned: Set<String> = [], task: String = "",
        recent: [String] = [], focusSet: Int? = nil, secureInput: Bool = false, round: Int = 0,
        canvas: Bool = false, visited: Set<String> = []
    ) -> PolicyContext {
        PolicyContext(
            origin: origin, mode: mode, app: app, table: table, frame: nil, webArea: webArea, pointHit: pointHit,
            focus: focus, secureInput: secureInput, focusSetThisRound: focusSet, plannedHeld: planned, taskText: task,
            recentActions: recent, visitedSites: visited, round: round, paintCanvas: canvas)
    }

    static func focus(_ role: String, title: String? = nil, identifier: String? = nil, subrole: String? = nil,
        inWeb: Bool? = nil, toolbar: Bool = false, value: String? = nil) -> FocusInfo
    {
        FocusInfo(
            element: RuleElement(role: role, subrole: subrole, title: title, identifier: identifier),
            inWebArea: inWeb, inToolbar: toolbar, value: value)
    }

    static func hit(_ x: Int, _ y: Int, role: String, title: String? = nil, dialog: String? = nil, inWeb: Bool? = false)
        -> PointHit
    {
        PointHit(
            x: x, y: y, element: RuleElement(role: role, title: title, dialog: dialog),
            rect: PixelRect(x: x - 10, y: y - 10, width: 40, height: 20), inWebArea: inWeb)
    }

    static func gate(
        _ judge: ScriptedJudge? = ScriptedJudge(.score(0.1, .other)), askMeFirst: Bool = true,
        judgeDecides: Bool = false, clock: any SessionClock = TestClock()
    ) -> SafetyGate {
        SafetyGate(
            settings: SafetySettings(askMeFirst: askMeFirst, judgeDecides: judgeDecides), judge: judge, clock: clock)
    }
}

extension GateVerdict {
    var allowed: Bool { decision == .allow }
    var asks: Bool { if case .ask = decision { true } else { false } }
    var askReason: AskReason? { if case .ask(let r) = decision { r } else { nil } }
    var denyReason: DenyReason? { if case .deny(let r) = decision { r } else { nil } }
}
