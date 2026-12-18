import AppCore
import AppKit
import SwiftUI

/// History text lookups that are not a plain `l10n("key")`.
@MainActor
enum HistoryStrings {
    static func status(_ status: HistoryResult.Status) -> String {
        switch status {
        case .done: "history.status.done"
        case .unverified: "history.status.unverified"
        case .failed: "history.status.failed"
        case .stopped: "history.status.stopped"
        case .declined: "history.status.declined"
        }
    }

    static func statusColor(_ status: HistoryResult.Status) -> Color {
        switch status {
        case .done: SurfaceColors.ok
        case .unverified, .stopped, .declined: SurfaceColors.warn
        case .failed: HistoryColors.failed
        }
    }

    /// "You approved sending", "You declined deleting", "No answer in time".
    static func confirmation(_ c: HistoryConfirmation) -> String {
        switch c.answer {
        case .unanswered: return "history.confirm.unanswered"
        case .allowed:
            if c.password { return "history.confirm.allowed.password" }
            switch c.kind {
            case .send: return "history.confirm.allowed.send"
            case .delete: return "history.confirm.allowed.delete"
            case .pay: return "history.confirm.allowed.pay"
            case .credential: return "history.confirm.allowed.credential"
            case .quit: return "history.confirm.allowed.quit"
            case .other: return "history.confirm.allowed.other"
            }
        case .declined:
            if c.password { return "history.confirm.declined.password" }
            switch c.kind {
            case .send: return "history.confirm.declined.send"
            case .delete: return "history.confirm.declined.delete"
            case .pay: return "history.confirm.declined.pay"
            case .credential: return "history.confirm.declined.credential"
            case .quit: return "history.confirm.declined.quit"
            case .other: return "history.confirm.declined.other"
            }
        }
    }

    /// "“Send” in Mail", "“Send”", "Mail" or nil.
    static func confirmationDetail(_ c: HistoryConfirmation, _ l10n: L10n) -> String? {
        switch (c.target.isEmpty, c.app) {
        case (false, let app?): l10n("history.confirm.targetInApp", c.target, app)
        case (false, nil): l10n("history.confirm.target", c.target)
        case (true, let app?): app
        case (true, nil): nil
        }
    }

    /// What a step's status adds under its title (nil for a step that worked).
    static func stepStatus(_ status: StepUpdate.Status) -> String? {
        switch status {
        case .done, .active: nil
        case .failed: "history.step.failed"
        case .skipped: "history.step.skipped"
        case .pending: "history.step.planned"
        case .confirming: "history.step.wouldAsk"
        }
    }

    /// The note for a task another AI tool, Antigravity or the realtime
    /// model asked for; nil for the user's own.
    static func originNote(_ origin: HistoryOrigin, _ l10n: L10n) -> String? {
        switch origin {
        case .user, .routine: nil
        case .externalTool(let name): l10n("history.origin.tool", name)
        case .agy: l10n("history.origin.agy")
        case .liveModel: l10n("history.origin.live")
        }
    }

    /// "Today", "Yesterday" or the date, for a list heading.
    static func day(_ day: HistoryDayGroup.Day, _ l10n: L10n) -> String {
        switch day {
        case .today: l10n("history.day.today")
        case .yesterday: l10n("history.day.yesterday")
        case .earlier(let date): date.formatted(.dateTime.weekday(.wide).month(.wide).day().locale(l10n.locale))
        }
    }

    /// "Today 10:26, 14 seconds, Background, ChatGPT plan".
    static func meta(_ r: HistoryRecord, now: Date, calendar: Calendar, _ l10n: L10n) -> String {
        let time = r.startedAt.formatted(.dateTime.hour().minute().locale(l10n.locale))
        let when: String
        if calendar.isDate(r.startedAt, inSameDayAs: now) {
            when = l10n("history.meta.today", time)
        } else if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(r.startedAt, inSameDayAs: y) {
            when = l10n("history.meta.yesterday", time)
        } else {
            when = r.startedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute().locale(l10n.locale))
        }
        var parts = [when, duration(r.duration, l10n), l10n(IslandText.modeKey(r.mode))]
        if let model = r.model, !model.isEmpty { parts.append(model) }
        return parts.joined(separator: l10n("history.meta.joiner"))
    }

    static func duration(_ seconds: Double, _ l10n: L10n) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return l10n("history.meta.seconds", total) }
        return l10n("history.meta.minutes", total / 60, total % 60)
    }

    /// "0.8 s".
    static func stepTime(_ ms: Int, _ l10n: L10n) -> String {
        let seconds = Double(ms) / 1000
        return l10n("history.step.seconds", seconds.formatted(.number.precision(.fractionLength(1)).locale(l10n.locale)))
    }

    /// The apps under a list row ("Mail, Calendar"); the mode for a task
    /// without one ("Explain").
    static func apps(_ r: HistoryRecord, _ l10n: L10n) -> String {
        r.apps.isEmpty ? l10n(IslandText.modeKey(r.mode)) : r.apps.joined(separator: l10n("history.list.appsJoiner"))
    }

    /// The request's first line, for headings.
    static func title(_ r: HistoryRecord) -> String {
        r.request.count <= 80 ? r.request : String(r.request.prefix(79)) + "…"
    }
}

/// History's own colours (the rest come from `SurfaceColors`).
enum HistoryColors {
    /// "Couldn't finish" and failed steps.
    static let failed = adaptive(light: 0xB3261E, dark: 0xFF8A80)
    /// The badge of a confirmation in the timeline.
    static let confirmBadge = adaptive(light: 0x8A5A00, dark: 0xB07A12)
    /// A step that did not run.
    static let mutedBadge = adaptive(light: 0xA9B3BF, dark: 0x566170)
    /// The search field's border.
    static let fieldBorder = adaptive(light: 0xCBD4DE, dark: 0x3A4350)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        let lightColor = RGB(light).nsColor
        let darkColor = RGB(dark).nsColor
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor
            })
    }
}
