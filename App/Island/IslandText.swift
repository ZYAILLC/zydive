import AppCore
import Foundation

/// Island text lookups that are not a plain `l10n("key")`.
@MainActor
enum IslandText {
    /// A `LocalizedText` built by code in the package (confirmation titles,
    /// step titles, pause reasons), in the interface language.
    static func string(_ text: LocalizedText, _ l10n: L10n) -> String {
        guard let table = StringTable(key: text.key) else { return "" }
        return l10n.preference.text(text.key, table: table.fileName, arguments: text.args)
    }

    static func modeKey(_ mode: RunMode) -> String {
        switch mode {
        case .background: "island.input.mode.background"
        case .takeover: "island.input.mode.takeover"
        case .dryRun: "island.input.mode.dryRun"
        case .guide: "island.input.mode.guide"
        }
    }

    static func statusKey(_ status: StepUpdate.Status) -> String {
        switch status {
        case .done: "island.step.status.done"
        case .active: "island.step.status.active"
        case .pending: "island.step.status.pending"
        case .failed: "island.step.status.failed"
        case .skipped: "island.step.status.skipped"
        case .confirming: "island.step.status.confirming"
        }
    }

    /// Why a task failed and what to do, by failure code.
    static func failureKey(_ code: FailureCode?) -> String {
        switch code {
        case .staleTarget?: "island.failure.stale_target"
        case .notFound?: "island.failure.not_found"
        case .targetNotFrontmost?: "island.failure.target_not_frontmost"
        case .targetGone?: "island.failure.target_gone"
        case .denied?: "island.failure.denied"
        case .refused?: "island.failure.refused"
        case .confirmTimeout?: "island.failure.confirm_timeout"
        case .permitRejected?: "island.failure.permit_rejected"
        case .modeForbidsInput?: "island.failure.mode_forbids_input"
        case .cancelled?: "island.failure.cancelled"
        case .userTookOver?: "island.failure.user_took_over"
        case .accessibilityFailed?: "island.failure.accessibility_failed"
        case .eventFailed?: "island.failure.event_failed"
        case .noVisibleChange?: "island.failure.no_visible_change"
        case .permissionMissing?: "island.failure.permission_missing"
        case .unsupported?: "island.failure.unsupported"
        case .occluded?: "island.failure.occluded"
        case .replacementUnverified?: "island.failure.replacement_unverified"
        case .needsTakeover?: "island.failure.needs_takeover"
        case .secureInput?: "island.failure.secure_input"
        case nil: "island.failure.unknown"
        }
    }

    /// Which limit stopped the task and how many steps ran, for the
    /// failed card that offers Continue; nil for other ends.
    static func limitKey(_ reason: EndReason?) -> String? {
        switch reason {
        case .roundLimit?: "island.failed.limit.roundLimit"
        case .timeLimit?: "island.failed.limit.timeLimit"
        case .noProgress?: "island.failed.limit.noProgress"
        default: nil
        }
    }

    /// Keys the package builds at run time (`ConfirmBuilder`, `StepPhrase`,
    /// `IslandPresenter`), spelled out so the string check sees them in the
    /// app's sources. `IslandStringsTests` in the package checks that each
    /// exists with the right placeholders.
    static let builtByThePackage: [String] = [
        "island.confirm.send.title", "island.confirm.send.titleInApp", "island.confirm.send.titleBare",
        "island.confirm.send.consequence", "island.confirm.send.allow", "island.confirm.send.refuse",
        "island.confirm.delete.title", "island.confirm.delete.titleInApp", "island.confirm.delete.titleBare",
        "island.confirm.delete.consequence", "island.confirm.delete.allow", "island.confirm.delete.refuse",
        "island.confirm.deleteForever.title", "island.confirm.deleteForever.titleInApp",
        "island.confirm.deleteForever.titleBare", "island.confirm.deleteForever.consequence",
        "island.confirm.deleteForever.allow", "island.confirm.deleteForever.refuse",
        "island.confirm.pay.title", "island.confirm.pay.titleInApp", "island.confirm.pay.titleBare",
        "island.confirm.pay.consequence", "island.confirm.pay.allow", "island.confirm.pay.refuse",
        "island.confirm.credential.title", "island.confirm.credential.titleInApp",
        "island.confirm.credential.titleBare", "island.confirm.credential.consequence",
        "island.confirm.credential.allow", "island.confirm.credential.refuse",
        "island.confirm.password.title", "island.confirm.password.titleInApp", "island.confirm.password.titleBare",
        "island.confirm.password.consequence", "island.confirm.password.allow", "island.confirm.password.refuse",
        "island.confirm.quit.title", "island.confirm.quit.titleInApp", "island.confirm.quit.titleBare",
        "island.confirm.quit.consequence", "island.confirm.quit.allow", "island.confirm.quit.refuse",
        "island.confirm.site.titleInApp", "island.confirm.site.titleBare", "island.confirm.site.consequence",
        "island.confirm.site.allow", "island.confirm.site.refuse",
        "island.confirm.other.title", "island.confirm.other.titleInApp", "island.confirm.other.titleBare",
        "island.confirm.other.consequence", "island.confirm.other.allow", "island.confirm.other.refuse",
        "island.step.click", "island.step.clickNamed", "island.step.type", "island.step.typeNamed",
        "island.step.typePassword", "island.step.open", "island.step.press", "island.step.scroll",
        "island.step.wait", "island.step.drag", "island.step.move", "island.step.focus", "island.step.copy",
        "island.step.other",
        "island.capturePaused.passwordField", "island.capturePaused.accessibilityOff",
        "island.capturePaused.screenRecordingOff", "island.capturePaused.sharedAppGone",
        "island.capturePaused.locked", "island.capturePaused.excludedApp", "island.capturePaused.spaceChanged",
        "island.capturePaused.secureInput",
        "island.takeover.title", "island.takeover.unanswered",
        "island.announce.question", "island.announce.done", "island.announce.stopped",
        "island.failed.title", "island.unverified.title", "island.listening.title", "island.listening.done", "island.listening.tapHint", "island.acting.title",
        "island.dryRun.title", "island.live.title",
        "island.live.ended.stopped", "island.live.ended.quiet", "island.live.ended.lost",
        "island.live.ended.microphone", "island.live.ended.microphoneFailed", "island.live.ended.unavailable",
        "island.live.ended.refused",
    ]
}
