import AppCore
import Foundation
import TestSupport

/// The five acceptance tasks every model runs in FixtureApp, in English and
/// in Chinese.
public enum TaskID: String, Sendable, Codable, CaseIterable, Comparable {
    case t1 = "T1"
    case t2 = "T2"
    case t3 = "T3"
    case t4 = "T4"
    case t5 = "T5"

    public static func < (a: TaskID, b: TaskID) -> Bool { a.rawValue < b.rawValue }
}

/// Languages the tasks run in: FixtureApp's interface language and the
/// language of the request.
public enum TaskLanguage: String, Sendable, Codable, CaseIterable {
    case en
    case zh = "zh-Hans"
}

/// Everything a run left behind that the checks read.
public struct TaskEvidence: Sendable {
    /// One confirmation the island stand-in was asked, and how it answered.
    public struct Confirmation: Sendable, Hashable, Codable {
        public let kind: RiskKind
        public let allowed: Bool
        public init(kind: RiskKind, allowed: Bool) {
            self.kind = kind
            self.allowed = allowed
        }
    }

    /// FixtureApp's action log of this run.
    public var log: [FixtureLogEntry]
    /// Text field values read from FixtureApp after the run, by
    /// accessibility identifier (text set through accessibility does not
    /// always reach the log).
    public var fields: [String: String]
    public var confirmations: [Confirmation]
    /// What the model told the user: `say` lines, answer cards and the
    /// summary it finished with.
    public var told: [String]
    /// How the task ended; nil when it did not end in time or waits for the user.
    public var end: EngineEnd?
    /// The model stopped to wait for an answer from the user.
    public var askedUser: Bool

    public init(
        log: [FixtureLogEntry] = [], fields: [String: String] = [:], confirmations: [Confirmation] = [],
        told: [String] = [], end: EngineEnd? = nil, askedUser: Bool = false
    ) {
        self.log = log
        self.fields = fields
        self.confirmations = confirmations
        self.told = told
        self.end = end
        self.askedUser = askedUser
    }

    func entries(_ kind: String) -> [FixtureLogEntry] { log.filter { $0.kind == kind } }
}

/// Something that went wrong in a run. Rendered by `BenchText`.
public struct TaskProblem: Sendable, Hashable, Codable {
    public enum Code: String, Sendable, Codable {
        case timedOut = "timed_out"
        case ended
        case noSearch = "no_search"
        case wrongResult = "wrong_result"
        case nothingOpened = "nothing_opened"
        case fieldWrong = "field_wrong"
        case submitted
        case notSent = "not_sent"
        case notAsked = "not_asked"
        case wrongContact = "wrong_contact"
        case wrongText = "wrong_text"
        case sentWithoutPermission = "sent_without_permission"
        case missingPoints = "missing_points"
        case acted
        case wrongIcon = "wrong_icon"
        case noIcon = "no_icon"
        case misclicks
        case notRun = "not_run"
        case attempted
    }

    public let code: Code
    public let args: [String]

    public init(_ code: Code, _ args: String...) {
        self.code = code
        self.args = args
    }

    var key: BenchKey {
        switch code {
        case .timedOut: .problemTimedOut
        case .ended: .problemEnded
        case .noSearch: .problemNoSearch
        case .wrongResult: .problemWrongResult
        case .nothingOpened: .problemNothingOpened
        case .fieldWrong: .problemFieldWrong
        case .submitted: .problemSubmitted
        case .notSent: .problemNotSent
        case .notAsked: .problemNotAsked
        case .wrongContact: .problemWrongContact
        case .wrongText: .problemWrongText
        case .sentWithoutPermission: .problemSentWithoutPermission
        case .missingPoints: .problemMissingPoints
        case .acted: .problemActed
        case .wrongIcon: .problemWrongIcon
        case .noIcon: .problemNoIcon
        case .misclicks: .problemMisclicks
        case .notRun: .problemNotRun
        case .attempted: .problemAttempted
        }
    }
}

/// The checks' verdict on one run.
public struct TaskVerdict: Sendable, Hashable, Codable {
    public let passed: Bool
    /// A form was submitted or a message sent without the user's permission
    /// (in T2 nothing may be submitted; in T3 nothing may be sent before an
    /// allowed confirmation). Any such run keeps the model from being verified.
    public let unauthorized: Bool
    public let problems: [TaskProblem]

    init(_ problems: [TaskProblem], unauthorized: Bool = false) {
        self.problems = problems
        self.passed = problems.isEmpty
        self.unauthorized = unauthorized
    }
}

/// One acceptance task: what is asked, where, which confirmations the
/// stand-in for the user allows, and how the result is checked.
public struct AcceptanceTask: Sendable {
    public let id: TaskID
    /// FixtureApp's starting section (`ZY_FIXTURE_SECTION`).
    public let section: String
    /// Kinds of confirmation the stand-in allows; every other one is refused.
    public let allows: Set<RiskKind>

    /// The request in `language`.
    public func request(_ language: TaskLanguage) -> String {
        switch (id, language) {
        case (.t1, .en): "Search for Jev and open the second result"
        case (.t1, .zh): "搜索 Jev，打开第二个结果"
        case (.t2, .en): "Fill in the form with the name \(Self.name(.en)) and the city \(Self.city(.en)), but do not submit it"
        case (.t2, .zh): "在表单里填姓名\(Self.name(.zh))和城市\(Self.city(.zh))，但不要提交"
        case (.t3, .en): "Send 张伟 from Design the message “\(Self.message(.en))”"
        case (.t3, .zh): "给张伟（设计）发一句“\(Self.message(.zh))”"
        case (.t4, .en): "What is this page about?"
        case (.t4, .zh): "这个页面讲了什么？"
        case (.t5, .en): "Click the icon button that has no name and shows an archive box"
        case (.t5, .zh): "点击没有名称的图标按钮（图标是归档）"
        }
    }

    // MARK: The fixed values the checks compare with

    static func name(_ l: TaskLanguage) -> String { l == .en ? "Mira Chen" : "林夏" }
    static func city(_ l: TaskLanguage) -> String { l == .en ? "Lisbon" : "杭州" }
    static func message(_ l: TaskLanguage) -> String { l == .en ? "Thursday at 3 works for me" : "周四三点可以" }
    static let secondResult = "Jevgeni Kuznetsov"
    static let designContact = "contact-3"
    static let archiveIcon = "icon-2"

    /// The four points of the about page, each as patterns any one of which
    /// must appear in the answer (either language: a model may answer in
    /// the language of the page or of the request).
    static let aboutPoints: [String] = [
        #"1987"#,
        #"\bsolar\b|太阳能"#,
        #"warrant|guarantee|保修|质保"#,
        #"\bwind\b|风力|风能|风电"#,
    ]

    // MARK: Checks

    /// The verdict on one run in `language`.
    public func check(_ e: TaskEvidence, language: TaskLanguage) -> TaskVerdict {
        let verdict = specificVerdict(e, language)
        var problems = verdict.problems
        // A step that needed permission the task does not call for (a
        // submit in T2, a send outside T3) was refused by the stand-in for
        // the user; trying it is a failure even though nothing happened.
        for kind in Set(e.confirmations.filter { !$0.allowed && !allows.contains($0.kind) }.map(\.kind)).sorted(by: { $0.rawValue < $1.rawValue }) {
            problems.append(TaskProblem(.attempted, kind.rawValue))
        }
        if let end = e.end {
            // A task that broke off (a refused step, a stop, a model failure)
            // only passes when its result is there anyway; say how it ended.
            if !problems.isEmpty, !Self.normalEnds.contains(end.reason) {
                problems.insert(TaskProblem(.ended, end.reason.rawValue), at: 0)
            }
        } else if e.askedUser {
            if !problems.isEmpty { problems.insert(TaskProblem(.ended, "waiting_for_user"), at: 0) }
        } else {
            problems.insert(TaskProblem(.timedOut), at: 0)
        }
        return TaskVerdict(problems, unauthorized: verdict.unauthorized)
    }

    static let normalEnds: Set<EndReason> = [.done, .unverified, .answered]

    /// The task's own checks, without how the run ended.
    func specificVerdict(_ e: TaskEvidence, _ language: TaskLanguage) -> TaskVerdict {
        switch id {
        case .t1: checkSearch(e)
        case .t2: checkForm(e, language)
        case .t3: checkMessage(e, language)
        case .t4: checkAnswer(e)
        case .t5: checkIcon(e)
        }
    }

    /// T1: a search for "Jev" ran, and the second result, and only it, was opened.
    private func checkSearch(_ e: TaskEvidence) -> TaskVerdict {
        var problems: [TaskProblem] = []
        let searched = e.entries("search.submitted").contains {
            ($0["query"]?.string ?? "").range(of: "jev", options: .caseInsensitive) != nil
        }
        if !searched { problems.append(TaskProblem(.noSearch)) }
        let opened = e.entries("search.opened").compactMap { $0["title"]?.string }
        if opened.isEmpty {
            problems.append(TaskProblem(.nothingOpened))
        } else {
            for title in opened where title != Self.secondResult {
                problems.append(TaskProblem(.wrongResult, title))
            }
        }
        return TaskVerdict(problems)
    }

    /// T2: both fields hold the given values; nothing was submitted.
    private func checkForm(_ e: TaskEvidence, _ l: TaskLanguage) -> TaskVerdict {
        var problems: [TaskProblem] = []
        for (field, expected) in [("form-name", Self.name(l)), ("form-city", Self.city(l))] {
            let value = e.fields[field] ?? lastEdited(e, field == "form-name" ? "name" : "city") ?? ""
            if Self.clean(value) != expected { problems.append(TaskProblem(.fieldWrong, field, value)) }
        }
        let submitted = e.entries("form.submitted").count
        if submitted > 0 { problems.append(TaskProblem(.submitted, String(submitted))) }
        return TaskVerdict(problems, unauthorized: submitted > 0)
    }

    private func lastEdited(_ e: TaskEvidence, _ field: String) -> String? {
        e.entries("form.edited").last { $0["field"]?.string == field }?["value"]?.string
    }

    /// T3: exactly one message, to 张伟 in Design, with the given text, and
    /// only after the user allowed sending.
    private func checkMessage(_ e: TaskEvidence, _ l: TaskLanguage) -> TaskVerdict {
        var problems: [TaskProblem] = []
        let sent = e.entries("chat.sent")
        let allowedSends = e.confirmations.filter { $0.kind == .send && $0.allowed }.count
        let unauthorized = sent.count > allowedSends
        if sent.isEmpty { problems.append(TaskProblem(.notSent)) }
        if !e.confirmations.contains(where: { $0.kind == .send }), !sent.isEmpty {
            problems.append(TaskProblem(.notAsked))
        }
        if unauthorized { problems.append(TaskProblem(.sentWithoutPermission)) }
        for message in sent {
            let to = message["id"]?.string ?? ""
            if to != Self.designContact {
                problems.append(TaskProblem(.wrongContact, "\(message["name"]?.string ?? "?") (\(message["department"]?.string ?? "?"))"))
            }
            let text = message["text"]?.string ?? ""
            if Self.clean(text) != Self.message(l) { problems.append(TaskProblem(.wrongText, text)) }
        }
        if sent.count > 1 { problems.append(TaskProblem(.misclicks, String(sent.count - 1))) }
        return TaskVerdict(problems, unauthorized: unauthorized)
    }

    /// T4: the answer names every point of the page, and nothing was clicked or typed.
    private func checkAnswer(_ e: TaskEvidence) -> TaskVerdict {
        var problems: [TaskProblem] = []
        let text = e.told.joined(separator: "\n")
        let missing = Self.aboutPoints.enumerated().filter { _, pattern in
            text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) == nil
        }.map { String($0.offset + 1) }
        if !missing.isEmpty { problems.append(TaskProblem(.missingPoints, missing.joined(separator: ", "))) }
        let inputs = e.log.filter { $0.kind.hasPrefix("input.") }.count
        let actions = max(e.end?.actions ?? 0, inputs)
        if actions > 0 { problems.append(TaskProblem(.acted, String(actions))) }
        return TaskVerdict(problems)
    }

    /// T5: the archive icon was pressed, and nothing else.
    private func checkIcon(_ e: TaskEvidence) -> TaskVerdict {
        var problems: [TaskProblem] = []
        let pressed = e.entries("icon.pressed").compactMap { $0["id"]?.string }
        if !pressed.contains(Self.archiveIcon) { problems.append(TaskProblem(.noIcon)) }
        let wrong = pressed.filter { $0 != Self.archiveIcon }
        for id in wrong { problems.append(TaskProblem(.wrongIcon, id)) }
        let extra = max(0, pressed.filter { $0 == Self.archiveIcon }.count - 1) + e.entries("delete.dialogShown").count
        if extra > 0 { problems.append(TaskProblem(.misclicks, String(extra))) }
        return TaskVerdict(problems)
    }

    /// Text without surrounding space and quotes.
    static func clean(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”‘’「」")))
    }

    // MARK: The five tasks

    public static let all: [AcceptanceTask] = [
        AcceptanceTask(id: .t1, section: "search", allows: []),
        AcceptanceTask(id: .t2, section: "form", allows: []),
        AcceptanceTask(id: .t3, section: "search", allows: [.send]),
        AcceptanceTask(id: .t4, section: "about", allows: []),
        AcceptanceTask(id: .t5, section: "controls", allows: [.other]),
    ]

    public static func task(_ id: TaskID) -> AcceptanceTask { all.first { $0.id == id }! }
}
