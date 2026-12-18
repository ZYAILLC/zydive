import Foundation

@testable import AppCore

/// A wall clock that moves only when a test moves it.
@MainActor
final class StepDate {
    var now: Date

    init(_ now: Date = Date(timeIntervalSince1970: 1_797_000_000)) {
        self.now = now
    }

    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

enum HistoryFixtures {
    static func confirm(
        kind: RiskKind = .send, reason: AskReason = .riskyName(.send), target: String = "Send", app: String? = "Mail",
        preview: String? = nil, note: String? = nil
    ) -> ConfirmRequest {
        ConfirmRequest(
            kind: kind, reason: reason, title: LocalizedText("island.confirm.send.titleInApp", [target, app ?? ""]),
            consequence: LocalizedText("island.confirm.send.consequence"),
            allowLabel: LocalizedText("island.confirm.send.allow"),
            refuseLabel: LocalizedText("island.confirm.send.refuse"), target: target, appName: app, preview: preview,
            aiNote: note, deadline: 40, timeout: 30)
    }

    static func target(_ bundleID: String?) -> EngineEvent {
        .target(TargetProcess(pid: 42, startedAt: .distantPast, bundleID: bundleID))
    }

    static let appNames: [String: String] = [
        "com.apple.mail": "Mail", "com.apple.iCal": "Calendar", "com.apple.finder": "Finder",
    ]

    static func appName(_ id: String) -> String? { appNames[id] }

    static func record(
        _ request: String, at date: Date, apps: [String] = [], mode: RunMode = .background, origin: HistoryOrigin = .user,
        redacted: Bool = false, steps: [HistoryStep] = [], status: HistoryResult.Status = .done
    ) -> HistoryRecord {
        HistoryRecord(
            request: request, redacted: redacted, origin: origin, startedAt: date, duration: 12, mode: mode,
            model: "Test model", apps: apps, timeline: steps.map { .step($0) },
            result: HistoryResult(status: status, failure: nil, summary: nil))
    }
}
