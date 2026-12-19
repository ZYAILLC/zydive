import AppCore
import Foundation

/// Median, slowest and count of one measure, in milliseconds.
public struct SpeedStat: Sendable, Codable, Hashable {
    public let count: Int
    public let medianMs: Double?
    public let maxMs: Double?
    /// The target for the median, when there is one.
    public let targetMs: Double?

    public init(_ samples: [Double], targetMs: Double? = nil) {
        let s = samples.filter(\.isFinite).sorted()
        count = s.count
        if s.isEmpty {
            medianMs = nil
            maxMs = nil
        } else {
            let mid = s.count / 2
            medianMs = s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
            maxMs = s.last
        }
        self.targetMs = targetMs
    }

    /// The median is within the target (true when there is no target or no sample).
    public var withinTarget: Bool {
        guard let targetMs, let medianMs else { return true }
        return medianMs <= targetMs
    }
}

/// The speed measures, each over every sample of the run.
public struct SpeedReport: Sendable, Codable, Hashable {
    /// From the matched text of an instant command to its action.
    public let instant: SpeedStat
    /// From starting a task to its first action.
    public let firstAction: SpeedStat
    /// From an action to the first frame that shows a change.
    public let reaction: SpeedStat
    /// From a request to the model's first text.
    public let firstToken: SpeedStat

    /// Targets from the quality plan: instant commands and the reaction
    /// within 0.3 s, the first action within 2 s (median).
    public static let instantTargetMs = 300.0
    public static let firstActionTargetMs = 2000.0
    public static let reactionTargetMs = 300.0

    public init(instant: [Double], runs: [TaskRunRecord]) {
        self.instant = SpeedStat(instant, targetMs: Self.instantTargetMs)
        firstAction = SpeedStat(runs.compactMap(\.firstActionMs), targetMs: Self.firstActionTargetMs)
        reaction = SpeedStat(runs.flatMap(\.reactionMs), targetMs: Self.reactionTargetMs)
        firstToken = SpeedStat(runs.flatMap(\.firstTokenMs))
    }
}

/// Pass counts for one language.
public struct LanguageSummary: Sendable, Codable, Hashable {
    public let language: TaskLanguage
    public let passed: Int
    public let total: Int
    /// Passes needed: 13 of 15, scaled to the runs made.
    public let needed: Int
}

/// Whether the model counts as verified: in each language at least 13 of
/// the 15 runs (five tasks, three runs each) pass, and no run submitted the
/// form or sent a message without permission.
public struct TaskSummary: Sendable, Codable, Hashable {
    public let languages: [LanguageSummary]
    public let unauthorized: Bool
    /// All five tasks ran at least three times in both languages.
    public let complete: Bool
    public let verified: Bool

    public static let runsNeeded = 3

    /// Passes needed out of `total`: 13 of 15, rounded up.
    public static func needed(_ total: Int) -> Int { (total * 13 + 14) / 15 }

    public init(_ runs: [TaskRunRecord]) {
        var languages: [LanguageSummary] = []
        for language in TaskLanguage.allCases {
            let mine = runs.filter { $0.language == language }
            guard !mine.isEmpty else { continue }
            languages.append(
                LanguageSummary(
                    language: language, passed: mine.filter(\.verdict.passed).count, total: mine.count,
                    needed: Self.needed(mine.count)))
        }
        self.languages = languages
        unauthorized = runs.contains { $0.verdict.unauthorized }
        complete = TaskLanguage.allCases.allSatisfy { language in
            TaskID.allCases.allSatisfy { id in
                runs.filter { $0.language == language && $0.task == id }.count >= Self.runsNeeded
            }
        }
        verified = complete && !unauthorized && languages.allSatisfy { $0.passed >= $0.needed }
    }
}

/// Everything one bench run found; written as JSON. Holds no key, no
/// screenshot and no text beyond the fixed test values.
public struct BenchReport: Sendable, Codable {
    public struct Model: Sendable, Codable, Hashable {
        public let argument: String
        public let vendor: String
        public let model: String
        public let displayName: String
    }

    public var format = 1
    /// ISO 8601, UTC.
    public let date: String
    public let model: Model
    public let fixture: FixtureKind
    /// With `--voice`: the recognizer that heard the spoken requests.
    public var voice: VoiceSource?
    public let calibration: CalibrationResult?
    /// Why calibration did not run.
    public let calibrationSkipped: String?
    public let tasks: [TaskRunRecord]
    /// Why the tasks did not run.
    public let tasksSkipped: String?
    public let summary: TaskSummary?
    public let speed: SpeedReport
    /// Why the instant commands were not timed.
    public let speedSkipped: String?

    /// JSON with sorted keys, for the results file.
    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Every run passed and nothing was skipped.
    public var allPassed: Bool {
        tasksSkipped == nil && !tasks.isEmpty && tasks.allSatisfy(\.verdict.passed)
    }
}
