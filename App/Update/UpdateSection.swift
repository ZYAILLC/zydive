import AppCore
import SwiftUI

/// "Updates" on the About page: the state of the check, the button for the
/// next step, and the automatic check switch (off by default).
struct UpdateSection: View {
    let controller: UpdateController
    let openURL: (URL) -> Void
    @Environment(L10n.self) private var l10n

    var body: some View {
        SettingsSection(title: l10n("settings.about.update")) {
            SettingsRow(title: l10n("settings.about.update.check"), detail: UpdateText.status(controller, l10n)) {
                HStack(spacing: 8) {
                    if let notes = UpdateText.notesURL(controller.phase) {
                        Button(l10n("settings.about.update.notes")) { openURL(notes) }
                            .buttonStyle(.zyPlain)
                    }
                    actionButton
                }
            }
            if let failure = UpdateText.problem(controller) {
                RowNote(text: UpdateText.failure(failure, l10n), kind: .problem)
                if UpdateText.pointsToReleases(failure) {
                    Button(l10n("settings.about.update.releases")) { openURL(Brand.releasesURL) }
                        .buttonStyle(.zyPlain)
                        .padding(.bottom, 8)
                }
            }
            SettingsRow(
                title: l10n("settings.about.update.auto"), detail: l10n("settings.about.update.auto.detail"),
                showsDivider: false
            ) {
                SettingsSwitch(title: l10n("settings.about.update.auto"), isOn: controller.automatic) { on in
                    controller.setAutomatic(on)
                }
            }
        }
    }

    @ViewBuilder private var actionButton: some View {
        switch controller.phase {
        case .available:
            Button(l10n("settings.about.update.download")) { controller.download() }
                .buttonStyle(.zyPrimary)
        case .ready:
            Button(l10n("settings.about.update.restart")) { controller.installAndRestart() }
                .buttonStyle(.zyPrimary)
        case .installed:
            Button(l10n("settings.about.update.quit", Brand.appName)) { controller.quitToReopen() }
                .buttonStyle(.zyPrimary)
        default:
            Button(l10n("settings.about.update.check.button")) { controller.checkNow() }
                .buttonStyle(.zyPlain)
                .disabled(controller.phase.isWorking)
        }
    }
}

/// The words for update states and failures.
@MainActor
enum UpdateText {
    static func status(_ controller: UpdateController, _ l10n: L10n) -> String {
        let name = Brand.appName
        switch controller.phase {
        case .idle, .failed:
            return l10n("settings.about.update.idle")
        case .checking:
            return l10n("settings.about.update.checking")
        case .upToDate:
            return l10n("settings.about.update.upToDate", name, controller.running.version.description)
        case .available(let offer):
            return l10n(
                "settings.about.update.available", name, offer.manifest.version.description, offer.current.description)
        case .downloading(let offer, let fraction):
            return l10n(
                "settings.about.update.downloading", offer.manifest.version.description, Int(fraction * 100))
        case .ready(let staged):
            return l10n("settings.about.update.ready", name, staged.offer.manifest.version.description)
        case .installing:
            return l10n("settings.about.update.installing")
        case .installed(let version):
            return l10n("settings.about.update.installed", name, version.description)
        }
    }

    static func notesURL(_ phase: UpdatePhase) -> URL? {
        switch phase {
        case .available(let offer), .downloading(let offer, _): offer.manifest.notesURL
        case .ready(let staged): staged.offer.manifest.notesURL
        default: nil
        }
    }

    static func problem(_ controller: UpdateController) -> UpdateFailure? {
        if let note = controller.note { return note }
        if case .failed(let failure) = controller.phase { return failure }
        return nil
    }

    /// Failures where downloading from the releases page is the way on.
    static func pointsToReleases(_ failure: UpdateFailure) -> Bool {
        [.noKey, .runningUnsigned, .notWritable, .systemTooOld].contains(failure)
    }

    static func failure(_ failure: UpdateFailure, _ l10n: L10n) -> String {
        let name = Brand.appName
        return switch failure {
        case .noKey: l10n("settings.about.update.failure.noKey", name)
        case .network: l10n("settings.about.update.failure.network")
        case .notFound: l10n("settings.about.update.failure.notFound")
        case .rateLimited: l10n("settings.about.update.failure.rateLimited")
        case .server: l10n("settings.about.update.failure.server")
        case .tooLarge: l10n("settings.about.update.failure.tooLarge")
        case .badManifest: l10n("settings.about.update.failure.badManifest")
        case .badSignature: l10n("settings.about.update.failure.badSignature", name)
        case .wrongApp: l10n("settings.about.update.failure.wrongApp", name)
        case .downgrade: l10n("settings.about.update.failure.downgrade")
        case .systemTooOld: l10n("settings.about.update.failure.systemTooOld")
        case .insecureAddress: l10n("settings.about.update.failure.insecureAddress")
        case .sizeMismatch: l10n("settings.about.update.failure.sizeMismatch")
        case .hashMismatch: l10n("settings.about.update.failure.hashMismatch")
        case .badArchive: l10n("settings.about.update.failure.badArchive", name)
        case .bundleMismatch: l10n("settings.about.update.failure.bundleMismatch")
        case .signatureBroken: l10n("settings.about.update.failure.signatureBroken")
        case .wrongTeam: l10n("settings.about.update.failure.wrongTeam")
        case .runningUnsigned: l10n("settings.about.update.failure.runningUnsigned", name)
        case .translocated: l10n("settings.about.update.failure.translocated", name)
        case .notWritable: l10n("settings.about.update.failure.notWritable", name)
        case .installFailed: l10n("settings.about.update.failure.installFailed", name)
        case .taskRunning: l10n("settings.about.update.failure.taskRunning", name)
        case .inProgress: l10n("settings.about.update.failure.inProgress")
        }
    }
}
