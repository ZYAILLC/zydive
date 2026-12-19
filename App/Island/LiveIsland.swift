import AppCore
import MacBridge
import SwiftUI

// The live conversation on the island. Who receives the screen and voice
// is written in every stage; who is talking (the user, the model, nobody)
// whenever it runs. Behaviour lives in `IslandPresenter` and `LiveRunner`.

struct LiveIsland: View {
    let model: AppModel
    let layout: IslandLayout

    var body: some View {
        if let live = model.island.live {
            VStack(alignment: .leading, spacing: 0) {
                StateHeader(
                    layout: layout, phase: .live,
                    title: IslandTitle(text: model.l10n("island.live.title"), tone: live.isActive ? .done : .neutral)
                ) {
                    if live.isActive {
                        IslandStop(model: model, titleKey: "island.live.end", action: model.endLive)
                    }
                }
                switch live.stage {
                case .offer(let needsConsent): offer(live, needsConsent: needsConsent)
                case .ended(let reason): ended(live, reason)
                case .connecting, .on, .reconnecting: running(live)
                }
            }
        }
    }

    private func running(_ live: LiveSession) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            // Who talks and for how long it has run: never behind the notch.
            HStack(spacing: 8) {
                LiveWho(model: model)
                Spacer(minLength: 8)
                if live.startedAt != nil, live.stage != .connecting { ElapsedTime(model: model) }
            }
            if let latest = live.latest {
                Text(latest)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let step = Self.lastStep(model.island).map({ IslandText.string($0, model.l10n) }) {
                Text(step)
                    .font(.system(size: 13))
                    .foregroundStyle(IslandColors.secondaryText)
                    .lineLimit(1)
            }
            LiveRecipient(model: model, live: live)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 6)
        .padding(.bottom, 16)
    }

    private func offer(_ live: LiveSession, needsConsent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.l10n("island.live.offer.title"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .accessibilityAddTraits(.isHeader)
                Text(model.l10n("island.live.offer.body", live.recipient))
                    .font(.system(size: 13))
                    .foregroundStyle(IslandColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if needsConsent {
                    Text(model.l10n("island.live.offer.consent", live.recipient))
                        .font(.system(size: 12))
                        .foregroundStyle(IslandColors.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
            .padding(.bottom, 14)
            // The answer that does nothing on the left, as in confirmations.
            HStack(spacing: 10) {
                Button(action: model.cancelLive) { Text(model.l10n("island.live.offer.cancel")) }
                    .buttonStyle(IslandLargeButtonStyle())
                Button(action: model.startLive) {
                    Text(model.l10n(needsConsent ? "island.live.offer.agree" : "island.live.offer.start"))
                }
                .buttonStyle(IslandLargeButtonStyle(primary: true))
            }
            .padding(.bottom, 16)
        }
    }

    private func ended(_ live: LiveSession, _ reason: LiveEnd) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(IslandText.string(IslandPresenter.liveEndText(reason, recipient: live.recipient), model.l10n))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .fixedSize(horizontal: false, vertical: true)
                Text(model.l10n("island.live.notSending"))
                    .font(.system(size: 13))
                    .foregroundStyle(IslandColors.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
            .padding(.bottom, 14)
            Button(action: model.dismiss) { Text(model.l10n("island.live.close")) }
                .buttonStyle(IslandButtonStyle())
                .padding(.bottom, 16)
        }
    }

    /// The step the tools ran last, in the island's words.
    static func lastStep(_ p: IslandPresenter) -> LocalizedText? {
        let rows = p.steps.rows
        guard let i = StepList.currentIndex(rows) else { return nil }
        return rows[i].title
    }
}

/// Who is talking, or that the connection is being made or restored.
/// Redrawn a few times a second: the model's voice ends on its own.
struct LiveWho: View {
    let model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let (text, color) = line
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var line: (String, Color) {
        guard let live = model.island.live else { return ("", IslandColors.tertiaryText) }
        switch live.stage {
        case .connecting: return (model.l10n("island.live.connecting", live.recipient), IslandColors.tertiaryText)
        case .reconnecting: return (model.l10n("island.live.reconnecting", live.recipient), IslandColors.waitingTitle)
        case .offer, .ended: return ("", IslandColors.tertiaryText)
        case .on: break
        }
        if model.liveMuted { return (model.l10n("island.live.who.muted"), IslandColors.waitingTitle) }
        switch live.speaker(at: model.now()) {
        case .user: return (model.l10n("island.live.who.you"), IslandColors.titleBlue)
        case .model: return (model.l10n("island.live.who.model", live.recipient), IslandColors.doneTitle)
        case .nobody: return (model.l10n("island.live.who.listening", live.recipient), IslandColors.doneTitle)
        }
    }
}

/// "Your screen and voice are going to X".
struct LiveRecipient: View {
    let model: AppModel
    let live: LiveSession

    var body: some View {
        Text(model.l10n("island.live.recipient", live.recipient))
            .font(.system(size: 13))
            .foregroundStyle(IslandColors.secondaryText)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Under a confirmation, a question or a pause during a live conversation:
/// it is still on, who is talking, and who receives the data.
struct LiveStrip: View {
    let model: AppModel

    var body: some View {
        if let live = model.island.live, live.isActive {
            VStack(alignment: .leading, spacing: 3) {
                LiveWho(model: model)
                LiveRecipient(model: model, live: live)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            .overlay(alignment: .top) { Rectangle().fill(IslandInk.faint.opacity(0.4)).frame(height: 1) }
            .padding(.bottom, 6)
        }
    }
}
