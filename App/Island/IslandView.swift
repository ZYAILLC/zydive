import AppCore
import MacBridge
import SwiftUI

/// Where the island is drawn and what the window code needs back from the
/// views (the island's and the text fields' frames inside the panel).
@MainActor @Observable
final class IslandStage {
    var layout: IslandLayout
    /// Panel-local frames, top-left origin, as SwiftUI reports them.
    @ObservationIgnored var islandRect: CGRect = .null
    @ObservationIgnored var fieldRects: [String: CGRect] = [:]
    /// Bumped to move keyboard focus into the visible text field.
    var focusRequest = 0

    init(layout: IslandLayout) { self.layout = layout }
}

/// Colours the island uses beyond the shared palette.
enum IslandInk {
    static let stepDone = RGB(0xC6CED8).color
    static let faint = RGB(0x8E99A7).color
    static let ring = RGB(0x566170).color
    static let checkBackground = RGB(0x16324F).color
    static let fieldBackground = RGB(0x151A21).color
    static let fieldBorder = RGB(0x39434F).color
    static let shadow = Color(.sRGB, red: 3 / 255, green: 10 / 255, blue: 18 / 255, opacity: 0.45)

    static func title(_ tone: IslandTone) -> Color {
        switch tone {
        case .neutral: stepDone
        case .accent: IslandColors.titleBlue
        case .waiting: IslandColors.waitingTitle
        case .stop: IslandColors.stopButtonText
        case .done: IslandColors.doneTitle
        }
    }
}

/// The panel's content: the island at the top centre of a fixed-size,
/// transparent canvas.
struct IslandRootView: View {
    let model: AppModel
    let stage: IslandStage

    var body: some View {
        let l = stage.layout
        let phase = model.island.phase
        ZStack(alignment: .top) {
            Color.clear
            if model.reduceMotion {
                // Reduce Motion: no change of size or position is animated;
                // the old island fades out while the new one fades in.
                IslandBody(model: model, stage: stage)
                    .id(phase)
                    .transition(.opacity)
            } else {
                IslandBody(model: model, stage: stage)
            }
        }
        .padding(.top, l.topInset)
        .frame(width: l.panelSize.width, height: l.panelSize.height, alignment: .top)
        .coordinateSpace(.named(IslandBody.space))
        .animation(model.reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.35, bounce: 0.12), value: phase)
        .environment(\.colorScheme, .dark)
        .interfaceLanguage(model.l10n)
        .onKeyPress(.escape) {
            model.escape()
            return .handled
        }
    }
}

/// One island: its shape and the content of the current phase.
struct IslandBody: View {
    nonisolated static let space = "island-panel"
    let model: AppModel
    let stage: IslandStage

    private var l: IslandLayout { stage.layout }
    private var phase: IslandPhase { model.island.phase }
    /// The content's natural height; past `maxHeight` it scrolls.
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let capsuleCorners = !l.isNotch
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: capsuleCorners ? IslandLayout.capsuleRadius : 0,
            bottomLeadingRadius: capsuleCorners ? IslandLayout.capsuleRadius : IslandLayout.notchRadius,
            bottomTrailingRadius: capsuleCorners ? IslandLayout.capsuleRadius : IslandLayout.notchRadius,
            topTrailingRadius: capsuleCorners ? IslandLayout.capsuleRadius : 0, style: .continuous)
        let content = IslandContent(model: model, stage: stage)
            // Text fades out before the shape changes and back in after.
            .id(phase)
            .transition(.opacity.animation(.easeInOut(duration: 0.12)))
            .padding(.horizontal, IslandLayout.sidePadding)
            .frame(width: l.width(for: phase), alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
        Group {
            if contentHeight > l.maxHeight {
                ScrollView(.vertical) { content }
                    .scrollIndicators(.automatic)
                    .frame(width: l.width(for: phase), height: l.maxHeight)
            } else {
                content
            }
        }
            .clipShape(shape)
            .background(shape.fill(IslandColors.background).shadow(color: IslandInk.shadow, radius: 22, y: 18))
            .overlay {
                if model.increaseContrast { shape.strokeBorder(IslandColors.contrastBorder, lineWidth: 1) }
            }
            .foregroundStyle(IslandColors.text)
            .font(.system(size: 14))
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(Self.space)) }) { stage.islandRect = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(model.l10n("island.label", Brand.appName)))
    }
}

/// The content of each phase.
struct IslandContent: View {
    let model: AppModel
    let stage: IslandStage

    private var p: IslandPresenter { model.island }
    private var l: IslandLayout { stage.layout }
    private var l10n: L10n { model.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            phaseContent
            // A live conversation stays visible under its confirmations,
            // questions and pauses.
            if p.phase != .live, p.liveActive { LiveStrip(model: model) }
        }
    }

    @ViewBuilder private var phaseContent: some View {
        switch p.phase {
        case .idle: IdleIsland(model: model, layout: l)
        case .input: InputIsland(model: model, stage: stage)
        case .listening: ListeningIsland(model: model, layout: l)
        case .acting: ActingIsland(model: model, layout: l, phase: .acting)
        case .collapsed: CollapsedIsland(model: model, layout: l)
        case .confirm: ConfirmIsland(model: model, layout: l)
        case .question: QuestionIsland(model: model, stage: stage)
        case .takeover, .capturePaused: PausedIsland(model: model, layout: l)
        case .done: DoneIsland(model: model, layout: l)
        case .unverified, .failed: ProblemIsland(model: model, layout: l)
        case .dryRun: DryRunIsland(model: model, layout: l)
        case .guide: GuideIsland(model: model, layout: l)
        case .live: LiveIsland(model: model, layout: l)
        }
    }
}

// MARK: - Shared parts

/// The top row. Under a notch nothing is drawn behind the notch: the left
/// and right parts each get the room on their side of it.
struct IslandHeader<Left: View, Right: View>: View {
    let layout: IslandLayout
    let phase: IslandPhase
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right

    var body: some View {
        Group {
            if layout.isNotch {
                let side = layout.sideWidth(for: phase)
                let gap = layout.width(for: phase) - 2 * IslandLayout.sidePadding - 2 * side
                HStack(spacing: 0) {
                    left.lineLimit(1).minimumScaleFactor(0.7).frame(width: side, alignment: .leading)
                    Color.clear.frame(width: max(0, gap)).accessibilityHidden(true)
                    right.lineLimit(1).minimumScaleFactor(0.8).frame(width: side, alignment: .trailing)
                }
            } else {
                HStack(spacing: 8) {
                    left.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    right.lineLimit(1).fixedSize()
                }
            }
        }
        .frame(height: layout.headerHeight)
    }
}

/// The top row of a state with a title. Beside a notch a title needs
/// `minimumTitleRoom`; with less (the narrower states) the row keeps only
/// the mark and the title moves to the line below, so nothing is drawn
/// behind the notch or shrunk past reading.
struct StateHeader<Right: View>: View {
    let layout: IslandLayout
    let phase: IslandPhase
    let title: IslandTitle
    @ViewBuilder let right: Right

    static var minimumTitleRoom: CGFloat { 110 }

    var body: some View {
        if !layout.isNotch || layout.sideWidth(for: phase) >= Self.minimumTitleRoom {
            IslandHeader(layout: layout, phase: phase) { title } right: { right }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                IslandHeader(layout: layout, phase: phase) {
                    IslandMark(size: 17, working: title.working)
                } right: {
                    right
                }
                title.withoutMark.padding(.top, 4)
            }
        }
    }
}

/// Mark and state name, in the state's colour.
struct IslandTitle: View {
    let text: String
    let tone: IslandTone
    var working = false
    var showsMark = true

    var withoutMark: IslandTitle { IslandTitle(text: text, tone: tone, working: working, showsMark: false) }

    var body: some View {
        HStack(spacing: 9) {
            if showsMark { IslandMark(size: 17, working: working) }
            Text(text)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(IslandInk.title(tone))
                .accessibilityAddTraits(.isHeader)
        }
    }
}

/// Minutes and seconds since the task started, updated every second.
struct ElapsedTime: View {
    let model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let s = Int(model.island.elapsed(at: model.now()))
            Text(model.l10n("island.elapsed", s / 60, s % 60))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(IslandColors.tertiaryText)
                .accessibilityLabel(Text(model.l10n("island.elapsed.label", s / 60, s % 60)))
        }
    }
}

/// Stop, sized to fit beside the notch.
struct IslandStop: View {
    let model: AppModel
    var titleKey = "island.stop"
    var action: (() -> Void)?

    var body: some View {
        StopButton(title: model.l10n(titleKey)) { (action ?? model.stop)() }
            .fixedSize()
    }
}

/// The two-up buttons of the confirmation and done cards: 44 pt, 12 pt corners.
struct IslandLargeButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .foregroundStyle(primary ? Color.white : IslandColors.text)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(primary ? IslandColors.primaryButton : IslandColors.neutralButton, in: shape)
            .overlay { if contrast == .increased { shape.strokeBorder(IslandColors.contrastBorder) } }
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(shape)
    }
}

/// The task's title: the user's own words.
struct TaskTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Color.white)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
    }
}

/// Up to five steps around the current one; the rest folded into a count.
struct StepRows: View {
    let model: AppModel
    var currentTint: Color = IslandColors.accent
    var markAsks = false

    var body: some View {
        let window = model.island.steps.window
        VStack(alignment: .leading, spacing: 0) {
            if window.hiddenBefore > 0 { folded(model.l10n("island.steps.earlier", window.hiddenBefore)) }
            ForEach(window.rows) { row in StepRowView(model: model, row: row, tint: currentTint, markAsks: markAsks) }
            if window.hiddenAfter > 0 { folded(model.l10n("island.steps.later", window.hiddenAfter)) }
        }
    }

    private func folded(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(IslandInk.faint)
            .padding(.leading, 29)
            .frame(minHeight: 20, alignment: .leading)
    }
}

struct StepRowView: View {
    let model: AppModel
    let row: StepRow
    let tint: Color
    let markAsks: Bool

    var body: some View {
        let title = IslandText.string(row.title, model.l10n)
        HStack(spacing: 11) {
            icon.frame(width: 18, height: 18).accessibilityHidden(true)
            Text(title)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if markAsks, row.asks {
                Text(model.l10n("island.dryRun.asks"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(IslandColors.waitingTitle)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(IslandColors.waiting.opacity(0.16), in: Capsule())
            }
            if row.status == .done, let ms = row.durationMs {
                Text(model.l10n("island.step.seconds", String(format: "%.1f", Double(ms) / 1000)))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(IslandInk.faint)
            }
        }
        .font(.system(size: 14, weight: row.isCurrent ? .semibold : .regular))
        .foregroundStyle(color)
        .frame(minHeight: 30)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(model.l10n(IslandText.statusKey(row.status))))
    }

    private var color: Color {
        switch row.status {
        case .done: IslandInk.stepDone
        case .active, .confirming: .white
        case .pending, .skipped: IslandInk.faint
        case .failed: IslandColors.stopButtonText
        }
    }

    @ViewBuilder private var icon: some View {
        switch row.status {
        case .done:
            Circle().fill(IslandInk.checkBackground)
                .overlay(Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(IslandColors.titleBlue))
        case .active:
            Circle().strokeBorder(tint, lineWidth: 3)
        case .confirming:
            Circle().strokeBorder(markAsks ? IslandColors.waiting : tint, lineWidth: 3)
        case .failed:
            Circle().fill(IslandColors.stopButton)
                .overlay(Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(IslandColors.stopButtonText))
        case .pending, .skipped:
            Circle().strokeBorder(IslandInk.ring, lineWidth: 1.5)
        }
    }
}

/// A text field that takes the keyboard on its first click (the window
/// reports the click; see `IslandController`).
struct IslandField: View {
    let id: String
    let stage: IslandStage
    let prompt: String
    let label: String
    @Binding var text: String
    var onSubmit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(IslandInk.faint))
            .textFieldStyle(.plain)
            .font(.system(size: 15))
            .foregroundStyle(Color.white)
            .focused($focused)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(IslandInk.fieldBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(IslandInk.fieldBorder))
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(IslandBody.space)) }) {
                stage.fieldRects[id] = $0
            }
            .onDisappear { stage.fieldRects[id] = nil }
            .onSubmit(onSubmit)
            .onChange(of: stage.focusRequest) { focused = true }
            .accessibilityLabel(Text(label))
    }
}
