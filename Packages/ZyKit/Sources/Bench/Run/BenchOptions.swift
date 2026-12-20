import Foundation

/// The parts of a bench run.
public enum BenchPart: String, Sendable, CaseIterable, Codable {
    case calibration
    case tasks
    case speed
}

/// The command line, read.
public struct BenchOptions: Sendable {
    public var model: ModelArgument = .fake(.pixels)
    /// nil: simulated for the fake model, live for real ones.
    public var fixture: FixtureKind?
    public var runs = 3
    public var languages: [TaskLanguage] = TaskLanguage.allCases
    public var tasks: [TaskID] = TaskID.allCases
    public var instantCount = 10
    public var skip: Set<BenchPart> = []
    public var out: String?
    public var outputLanguage: BenchLanguage = .english
    /// The person running the bench agreed on the command line to send to a real model.
    public var consent = false
    /// Say each request aloud and give the task what this recognizer heard.
    public var voice: VoiceSource?
    /// OpenAI's Fast mode for models on an OpenAI API key, as the app's
    /// "Faster replies" switch.
    public var fast = false
    /// Task runs on a live fixture: "judge" has the task model check
    /// completion, plans and risk too, as the app does by default;
    /// "single" is single-model mode (no judge, `done` trusted).
    public var checks: String?
    /// The `detail` sent with frames to OpenAI models ("original", "high" ...).
    public var detail: String?
    /// An OpenAI realtime model: hold live conversations with it in
    /// FixtureApp instead of running the tasks.
    public var live: String?
    /// Run the web tasks in a separate Chrome instead of the tasks.
    public var web = false
    public var help = false

    public init() {}

    /// Where the tasks run.
    public var fixtureKind: FixtureKind { fixture ?? (model.isFake ? .simulated : .live) }

    /// A command line that cannot be used; rendered with `BenchText`.
    public struct UsageError: Error, Sendable, Equatable {
        public let key: BenchKey
        public let args: [String]
        init(_ key: BenchKey, _ args: String...) {
            self.key = key
            self.args = args
        }
    }

    /// Reads the arguments (without the program name).
    public static func parse(_ arguments: [String]) throws(UsageError) -> BenchOptions {
        var o = BenchOptions()
        var rest = arguments[...]
        func value(_ name: String) throws(UsageError) -> String {
            guard let v = rest.popFirst(), !v.hasPrefix("--") else { throw UsageError(.errorMissingValue, name) }
            return v
        }
        func count(_ name: String, _ text: String, range: ClosedRange<Int>) throws(UsageError) -> Int {
            guard let n = Int(text), range.contains(n) else { throw UsageError(.errorBadValue, name, text) }
            return n
        }
        while let arg = rest.popFirst() {
            switch arg {
            case "--model":
                let v = try value(arg)
                guard let m = ModelArgument(argument: v) else { throw UsageError(.errorUnknownModel, v) }
                o.model = m
            case "--fixture":
                let v = try value(arg)
                switch v {
                case "sim", "simulated": o.fixture = .simulated
                case "live": o.fixture = .live
                default: throw UsageError(.errorBadValue, arg, v)
                }
            case "--runs": o.runs = try count(arg, try value(arg), range: 1...50)
            case "--instant": o.instantCount = try count(arg, try value(arg), range: 0...200)
            case "--languages":
                let v = try value(arg)
                var list: [TaskLanguage] = []
                for part in v.split(separator: ",") {
                    guard let l = TaskLanguage(rawValue: String(part)) ?? (part == "zh" ? .zh : nil) else {
                        throw UsageError(.errorBadValue, arg, v)
                    }
                    if !list.contains(l) { list.append(l) }
                }
                guard !list.isEmpty else { throw UsageError(.errorBadValue, arg, v) }
                o.languages = list
            case "--tasks":
                let v = try value(arg)
                var list: [TaskID] = []
                for part in v.split(separator: ",") {
                    guard let t = TaskID(rawValue: part.uppercased()) else { throw UsageError(.errorBadValue, arg, v) }
                    if !list.contains(t) { list.append(t) }
                }
                guard !list.isEmpty else { throw UsageError(.errorBadValue, arg, v) }
                o.tasks = list.sorted()
            case "--skip":
                let v = try value(arg)
                guard let p = BenchPart(rawValue: v) else { throw UsageError(.errorBadValue, arg, v) }
                o.skip.insert(p)
            case "--out": o.out = try value(arg)
            case "--lang":
                let v = try value(arg)
                guard let l = BenchLanguage(argument: v) else { throw UsageError(.errorBadValue, arg, v) }
                o.outputLanguage = l
            case "--consent": o.consent = true
            case "--fast": o.fast = true
            case "--detail": o.detail = try value(arg)
            case "--checks":
                let v = try value(arg)
                guard ["judge", "single"].contains(v) else { throw UsageError(.errorMissingValue, arg) }
                o.checks = v
            case "--voice":
                let v = try value(arg)
                guard let source = VoiceSource(rawValue: v) else { throw UsageError(.errorBadValue, arg, v) }
                o.voice = source
            case "--live": o.live = try value(arg)
            case "--web": o.web = true
            case "--help", "-h": o.help = true
            default: throw UsageError(.errorUnknownOption, arg)
            }
        }
        if o.fixtureKind == .simulated, !o.model.isFake { throw UsageError(.errorSimNeedsFake) }
        return o
    }
}
