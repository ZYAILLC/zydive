import AppCore
import Foundation

/// The report as text tables for the terminal, in the chosen language.
public struct ReportPrinter: Sendable {
    public let text: BenchText

    public init(_ language: BenchLanguage = .english) {
        text = BenchText(language)
    }

    public func render(_ report: BenchReport) -> String {
        var out: [String] = []
        out.append("== \(text(.title)) ==")
        out.append(text(.modelLine, "\(report.model.displayName) (\(report.model.argument))"))
        out.append(text(.fixtureLine, text(report.fixture == .simulated ? .fixtureSimulated : .fixtureLive)))
        out.append("")
        out.append(contentsOf: calibration(report))
        out.append("")
        out.append(contentsOf: tasks(report))
        out.append("")
        if report.voice != nil {
            out.append(contentsOf: voice(report))
            out.append("")
        }
        out.append(contentsOf: speed(report))
        return out.joined(separator: "\n")
    }

    // MARK: Sections

    func calibration(_ report: BenchReport) -> [String] {
        var out = ["-- \(text(.calibrationHeading))"]
        if let reason = report.calibrationSkipped {
            out.append(text(.skipped, reason))
            return out
        }
        guard let c = report.calibration else { return out }
        if !c.completed, let failure = c.failure { out.append(text(.calibrationFailed, failure)) }
        out.append(text(.calibrationAnswered, String(c.answered)))
        out.append(text(.calibrationPixels, Self.number(c.pixelMedian)))
        out.append(text(.calibrationNorm, Self.number(c.normMedian)))
        if c.space == .namesOnly { out.append(text(.calibrationNamesOnly, Self.number(Calibration.threshold))) }
        out.append(text(.calibrationChosen, spaceName(c.space)))
        return out
    }

    func tasks(_ report: BenchReport) -> [String] {
        var out = ["-- \(text(.tasksHeading))"]
        if let reason = report.tasksSkipped {
            out.append(text(.tasksSkipped, reason))
            return out
        }
        var rows: [[String]] = [[text(.columnTask), text(.columnLanguage), text(.columnRuns), text(.columnPassed), text(.columnNotes)]]
        for id in TaskID.allCases {
            for language in TaskLanguage.allCases {
                let runs = report.tasks.filter { $0.task == id && $0.language == language }
                guard !runs.isEmpty else { continue }
                let passed = runs.filter(\.verdict.passed).count
                var notes: [String] = []
                for problem in runs.flatMap(\.verdict.problems) {
                    let note = text.format(problem.key, problem.args)
                    if !notes.contains(note) { notes.append(note) }
                }
                rows.append([id.rawValue, language.rawValue, String(runs.count), "\(passed)/\(runs.count)", notes.joined(separator: "; ")])
            }
        }
        out.append(contentsOf: Self.table(rows))
        if let summary = report.summary {
            for l in summary.languages {
                out.append("\(l.language.rawValue): " + text(.tasksTotal, String(l.passed), String(l.total), String(l.needed)))
            }
            if summary.unauthorized { out.append(text(.tasksUnauthorized)) }
            if !summary.complete { out.append(text(.tasksPartial)) }
            out.append(text(summary.verified ? .tasksVerified : .tasksNotVerified))
        }
        return out
    }

    /// How each spoken request was heard.
    func voice(_ report: BenchReport) -> [String] {
        var out = ["-- " + text(.voiceHeading, report.voice?.rawValue ?? "")]
        var rows: [[String]] = [[text(.columnTask), text(.columnLanguage), text(.columnErrorRate), text(.columnRecognize), text(.columnHeard)]]
        let spoken = report.tasks.compactMap { r in r.spoken.map { (r, $0) } }
        for (r, s) in spoken {
            rows.append([
                r.task.rawValue, r.language.rawValue, s.exact ? text(.voiceExact) : String(format: "%.0f%%", s.errorRate * 100),
                Self.ms(s.recognizeMs), s.heard,
            ])
        }
        out.append(contentsOf: Self.table(rows))
        if !spoken.isEmpty {
            let exact = spoken.filter { $0.1.exact }.count
            let mean = spoken.map(\.1.errorRate).reduce(0, +) / Double(spoken.count)
            let times = spoken.map(\.1.recognizeMs).sorted()
            out.append(
                text(.voiceTotal, String(exact), String(spoken.count), String(format: "%.1f%%", mean * 100), Self.ms(times[times.count / 2])))
        }
        return out
    }

    func speed(_ report: BenchReport) -> [String] {
        var out = ["-- \(text(.speedHeading))"]
        var rows: [[String]] = [[text(.columnMetric), text(.columnMedian), text(.columnMax), text(.columnSamples), text(.columnTarget)]]
        let s = report.speed
        for (key, stat) in [(BenchKey.metricInstant, s.instant), (.metricFirstAction, s.firstAction), (.metricReaction, s.reaction), (.metricFirstToken, s.firstToken)] {
            if stat.count == 0 {
                rows.append([text(key), text(.noSamples), "", "0", Self.ms(stat.targetMs, prefix: "≤ ")])
            } else {
                rows.append([text(key), Self.ms(stat.medianMs), Self.ms(stat.maxMs), String(stat.count), Self.ms(stat.targetMs, prefix: "≤ ")])
            }
        }
        out.append(contentsOf: Self.table(rows))
        if let reason = report.speedSkipped { out.append(text(.skipped, reason)) }
        return out
    }

    func spaceName(_ space: CalibratedSpace) -> String {
        switch space {
        case .pixels: text(.spacePixels)
        case .norm1000: text(.spaceNorm)
        case .namesOnly: text(.spaceNamesOnly)
        }
    }

    // MARK: Formatting

    static func number(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "—" }
        return String(format: "%.1f", v)
    }

    static func ms(_ v: Double?, prefix: String = "") -> String {
        guard let v, v.isFinite else { return "" }
        return prefix + (v >= 1000 ? String(format: "%.2f s", v / 1000) : String(format: "%.1f ms", v))
    }

    /// Rows padded into columns; the first row is the header.
    static func table(_ rows: [[String]]) -> [String] {
        let columns = rows.map(\.count).max() ?? 0
        var widths = [Int](repeating: 0, count: columns)
        for row in rows { for (i, cell) in row.enumerated() { widths[i] = max(widths[i], width(cell)) } }
        var out: [String] = []
        for (r, row) in rows.enumerated() {
            let cells = row.enumerated().map { i, cell in
                i == row.count - 1 ? cell : cell + String(repeating: " ", count: widths[i] - width(cell))
            }
            out.append(cells.joined(separator: "  ").trimmingCharacters(in: .whitespaces))
            if r == 0 { out.append(widths.map { String(repeating: "-", count: $0) }.joined(separator: "  ")) }
        }
        return out
    }

    /// Terminal columns of `s`: wide (CJK) characters take two.
    static func width(_ s: String) -> Int {
        s.unicodeScalars.reduce(0) { n, u in
            let v = u.value
            let wide =
                (0x1100...0x115F).contains(v) || (0x2E80...0xA4CF).contains(v) || (0xAC00...0xD7A3).contains(v)
                || (0xF900...0xFAFF).contains(v) || (0xFE30...0xFE4F).contains(v) || (0xFF00...0xFF60).contains(v)
                || (0xFFE0...0xFFE6).contains(v)
            return n + (wide ? 2 : 1)
        }
    }
}
