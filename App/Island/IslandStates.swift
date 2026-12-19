import AppCore
import MacBridge
import SwiftUI

// The content of each island state. Sizes, colours and spacing follow the
// island layouts; behaviour lives in `IslandPresenter`.

struct IdleIsland: View {
    let model: AppModel
    let layout: IslandLayout

    var body: some View {
        Button(action: model.openTextBox) {
            IslandHeader(layout: layout, phase: .idle) {
                IslandMark(size: 17)
            } right: {
                Image(systemName: "mic")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(IslandColors.tertiaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(model.l10n("island.idle.open", Brand.appName)))
    }
}

struct InputIsland: View {
    @Bindable var model: AppModel
    let stage: IslandStage

    var body: some View {
        VStack(spacing: 0) {
            IslandHeader(layout: stage.layout, phase: .input) {
                Button(action: model.cycleMode) {
                    HStack(spacing: 9) {
                        IslandMark(size: 17)
                        Text(model.l10n(IslandText.modeKey(model.draftMode)))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(IslandColors.tertiaryText)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(model.l10n("island.input.mode.label", model.l10n(IslandText.modeKey(model.draftMode)))))
                .accessibilityHint(Text(model.l10n("island.input.mode.hint")))
            } right: {
                if let name = model.modelName {
                    Text(name).font(.system(size: 12)).foregroundStyle(IslandColors.tertiaryText)
                }
            }
            HStack(spacing: 10) {
                Button { model.onTalk?() } label: {
                    Image(systemName: "mic")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 44, height: 44)
                        .background(IslandColors.primaryButton, in: Circle())
                        .foregroundStyle(Color.white)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(model.onTalk == nil)
                .accessibilityLabel(Text(model.l10n("island.input.talk")))
                IslandField(
                    id: "draft", stage: stage, prompt: model.l10n("island.input.placeholder"),
                    label: model.l10n("island.input.field"), text: $model.draft, onSubmit: model.submit)
                Button(action: model.submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .background(IslandColors.text, in: Circle())
                        .foregroundStyle(IslandColors.background)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(model.l10n("island.input.start")))
            }
            .padding(.top, 8)
            .padding(.bottom, 14)
        }
    }
}

struct ListeningIsland: View {
    let model: AppModel
    let layout: IslandLayout
    static let bars: [CGFloat] = [10, 22, 32, 18, 28, 12, 20]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StateHeader(layout: layout, phase: .listening, title: IslandTitle(text: model.l10n("island.listening.title"), tone: .accent)) {
                IslandStop(model: model)
            }
            HStack(spacing: 16) {
                Waveform(bars: Self.bars, width: 4, color: IslandColors.accent)
                    .frame(height: 34)
                    .accessibilityLabel(Text(model.l10n("island.listening.waveform")))
                Text(model.island.transcript)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(model.island.transcriptFinal ? Color.white : Color.white.opacity(0.92))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 10)
            .padding(.bottom, model.onTalk == nil ? 18 : 12)
            if model.onTalk != nil {
                HStack(spacing: 12) {
                    if model.listeningUntilPressed {
                        Text(model.l10n("island.listening.tapHint"))
                            .font(ZyFont.islandDetail)
                            .foregroundStyle(IslandColors.secondaryText)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    ListeningDoneButton(title: model.l10n("island.listening.done")) { model.onTalk?() }
                }
                .padding(.bottom, 16)
            }
        }
    }
}

/// Ends listening and sends what was heard (the same as releasing the talk key).
struct ListeningDoneButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(ZyFont.islandButton)
                .lineLimit(1)
                .foregroundStyle(IslandColors.text)
                .padding(.horizontal, 14)
                .frame(minHeight: ZyMetrics.islandStopHeight)
                .background(IslandColors.primaryButton, in: Capsule())
                .overlay {
                    if contrast == .increased { Capsule().strokeBorder(IslandColors.contrastBorder) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

struct Waveform: View {
    let bars: [CGFloat]
    let width: CGFloat
    let color: Color

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, h in
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: width, height: h)
            }
        }
        .accessibilityElement(children: .ignore)
    }
}

struct ActingIsland: View {
    let model: AppModel
    let layout: IslandLayout
    let phase: IslandPhase

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StateHeader(layout: layout, phase: phase, title: IslandTitle(text: model.l10n("island.acting.title"), tone: .accent, working: true)) {
                TimeAndStop(model: model)
            }
            TaskTitle(text: model.island.taskTitle)
            StepRows(model: model)
            Color.clear.frame(height: 14)
        }
    }
}

struct CollapsedIsland: View {
    let model: AppModel
    let layout: IslandLayout

    var body: some View {
        let progress = model.island.steps.progress
        let label =
            progress.map { model.l10n("island.collapsed.label", $0.current, $0.total) }
            ?? model.l10n("island.collapsed.noSteps")
        Group {
            if layout.isNotch {
                IslandHeader(layout: layout, phase: .collapsed) {
                    IslandMark(size: 17, working: true)
                } right: {
                    if let progress {
                        Text(model.l10n("island.collapsed.counter", progress.current, progress.total))
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(IslandColors.titleBlue)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(label))
            } else {
                // The capsule has room for the current step and Stop.
                HStack(spacing: 10) {
                    IslandMark(size: 17, working: true)
                    Text(currentStep ?? model.l10n("island.acting.title"))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(Text(label))
                    IslandStop(model: model)
                }
                .frame(height: IslandLayout.capsuleHeaderHeight)
            }
        }
    }

    private var currentStep: String? {
        let rows = model.island.steps.rows
        guard let i = StepList.currentIndex(rows) else { return nil }
        return IslandText.string(rows[i].title, model.l10n)
    }
}

struct ConfirmIsland: View {
    let model: AppModel
    let layout: IslandLayout
    /// Keyboard focus starts on the answer that does nothing.
    @FocusState private var focus: ConfirmAnswer?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StateHeader(layout: layout, phase: .confirm, title: IslandTitle(text: model.l10n("island.confirm.header"), tone: .waiting)) {
                TimeAndStop(model: model)
            }
            if !model.island.taskTitle.isEmpty { TaskTitle(text: model.island.taskTitle) }
            StepRows(model: model, currentTint: IslandColors.waiting)
            if let request = model.island.confirm { card(request) }
        }
    }

    private func card(_ r: ConfirmRequest) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(IslandText.string(r.title, model.l10n))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let left = max(0, Int((r.deadline - model.now()).rounded(.up)))
                // Chinese sentences follow each other without a space.
                let gap = model.l10n.language == .simplifiedChinese ? "" : " "
                Text(IslandText.string(r.consequence, model.l10n) + gap + model.l10n("island.confirm.timeout", left))
                    .font(.system(size: 13))
                    .foregroundStyle(IslandColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 3)
            details(r)
            HStack(spacing: 10) {
                // The answer that does nothing on the left, the action on the right.
                Button { model.answerConfirmByClick(allow: false) } label: { Text(IslandText.string(r.refuseLabel, model.l10n)) }
                    .buttonStyle(IslandLargeButtonStyle())
                    .focused($focus, equals: .refuse)
                Button { model.answerConfirmByClick(allow: true) } label: { Text(IslandText.string(r.allowLabel, model.l10n)) }
                    .buttonStyle(IslandLargeButtonStyle(primary: true))
                    .focused($focus, equals: .allow)
                    .accessibilityHint(Text(model.l10n("island.confirm.shortcut")))
            }
            .defaultFocus($focus, .refuse)
            .onAppear { focus = .refuse }
            .onChange(of: r.id) { focus = .refuse }
            .padding(.top, 12)
            Text(model.l10n("island.confirm.shortcut"))
                .font(.system(size: 11))
                .foregroundStyle(IslandColors.tertiaryText)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 6)
                .accessibilityHidden(true)
        }
        .padding(14)
        .background(IslandColors.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.top, 10)
        .padding(.bottom, 16)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func details(_ r: ConfirmRequest) -> some View {
        let lines = [
            r.target.isEmpty ? nil : model.l10n("island.confirm.target", r.target),
            r.preview.map { model.l10n("island.confirm.preview", $0) },
            r.aiNote.map { model.l10n("island.confirm.aiNote", $0) },
        ].compactMap { $0 }
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(.system(size: 12))
                        .foregroundStyle(IslandColors.tertiaryText)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 8)
        }
    }
}

struct QuestionIsland: View {
    @Bindable var model: AppModel
    let stage: IslandStage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StateHeader(layout: stage.layout, phase: .question, title: IslandTitle(text: model.l10n("island.question.header"), tone: .waiting)) {
                IslandStop(model: model)
            }
            if let q = model.island.question {
                Text(q.question)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                    .padding(.bottom, 16)
                let pairs = stride(from: 0, to: q.options.count, by: 2).map { Array(q.options[$0..<min($0 + 2, q.options.count)]) }
                VStack(spacing: 8) {
                    ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                        HStack(spacing: 8) {
                            ForEach(pair, id: \.self) { option in
                                Button { model.answerQuestionByClick(option) } label: { Text(option) }
                                    .buttonStyle(IslandButtonStyle())
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        IslandField(
                            id: "answer", stage: stage, prompt: model.l10n("island.question.answer"),
                            label: model.l10n("island.question.answer"), text: $model.answerDraft,
                            onSubmit: { model.answerQuestion(model.answerDraft) })
                        Button { model.answerQuestionByClick(model.answerDraft) } label: { Text(model.l10n("island.question.send")) }
                            .buttonStyle(IslandButtonStyle(kind: .primary))
                            .frame(width: 90)
                            .disabled(model.answerDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(.bottom, 16)
            }
        }
    }
}

/// The task waits for the user: they took over, a confirmation went
/// unanswered, or screen capture is paused.
struct PausedIsland: View {
    let model: AppModel
    let layout: IslandLayout

    var body: some View {
        let p = model.island
        let capture = p.phase == .capturePaused
        VStack(alignment: .leading, spacing: 0) {
            StateHeader(layout: layout, phase: p.phase, title: IslandTitle(text: model.l10n(capture ? "island.capturePaused.header" : "island.takeover.header"), tone: .waiting)) {
                ElapsedTime(model: model)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .fixedSize(horizontal: false, vertical: true)
                if let step = stoppedAt {
                    Text(step)
                        .font(.system(size: 13))
                        .foregroundStyle(IslandColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
            .padding(.bottom, 16)
            HStack(spacing: 8) {
                Button(action: model.stop) { Text(model.l10n("island.takeover.end")) }
                    .buttonStyle(IslandButtonStyle())
                if let c = p.capturePause, !c.canContinue {
                    Button(action: openPrivacySettings) { Text(model.l10n("island.capturePaused.settings")) }
                        .buttonStyle(IslandButtonStyle(kind: .primary))
                } else {
                    // After a takeover: usable once the user kept still for a moment.
                    Button(action: model.resume) { Text(model.l10n("island.takeover.continue")) }
                        .buttonStyle(IslandButtonStyle(kind: .primary))
                        .disabled(!p.continueReady)
                }
            }
            .padding(.bottom, 16)
        }
    }

    private var title: String {
        let p = model.island
        if p.phase == .capturePaused, let c = p.capturePause {
            return model.l10n(IslandPresenter.captureKey(c))
        }
        return model.l10n(IslandPresenter.pauseKey(p.pause ?? .userTookOver))
    }

    /// "Step 3, “Choose the folder”, isn't done yet".
    private var stoppedAt: String? {
        guard model.island.phase == .takeover else { return nil }
        let rows = model.island.steps.rows
        guard let i = StepList.currentIndex(rows), rows[i].status != .done else { return nil }
        return model.l10n("island.takeover.step", i + 1, IslandText.string(rows[i].title, model.l10n))
    }

    private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct DoneIsland: View {
    let model: AppModel
    let layout: IslandLayout

    var body: some View {
        let p = model.island
        VStack(alignment: .leading, spacing: 0) {
            StateHeader(layout: layout, phase: .done, title: IslandTitle(text: model.l10n("island.done.header"), tone: .done)) {
                HStack(spacing: 10) {
                    if p.answer != nil {
                        Button(action: model.copyAnswer) {
                            Image(systemName: "doc.on.doc").font(.system(size: 12, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(IslandColors.tertiaryText)
                        .accessibilityLabel(Text(model.l10n("island.done.copy")))
                    }
                    ElapsedTime(model: model)
                }
            }
            Text(headline)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.white)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
            if let body = detail {
                ScrollView {
                    Text(body)
                        .foregroundStyle(IslandColors.secondaryText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: max(80, layout.maxHeight - 160))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            }
            HStack(spacing: 10) {
                Button(action: model.askAgain) { Text(model.l10n("island.done.again")) }
                    .buttonStyle(IslandLargeButtonStyle())
                Button(action: model.dismiss) { Text(model.l10n("island.done.close")) }
                    .buttonStyle(IslandLargeButtonStyle())
                if p.mode == .guide, model.doItMode != nil {
                    // A how-to request was shown, not done: the user may now have it done.
                    Button(action: model.doItForMe) { Text(model.l10n("island.guide.doIt")) }
                        .buttonStyle(IslandLargeButtonStyle(primary: true))
                }
            }
            .padding(.top, 14)
            .padding(.bottom, 16)
        }
    }

    private var headline: String {
        let p = model.island
        return p.answer?.title ?? p.outcome?.summary ?? model.l10n("island.done.summary")
    }

    private var detail: String? { model.island.answer?.body }
}

/// "Couldn't finish" and "Can't confirm": the same layout.
struct ProblemIsland: View {
    let model: AppModel
    let layout: IslandLayout

    var body: some View {
        let p = model.island
        let failed = p.phase == .failed
        VStack(alignment: .leading, spacing: 0) {
            StateHeader(layout: layout, phase: p.phase, title: IslandTitle(text: model.l10n(failed ? "island.failed.header" : "island.unverified.header"), tone: failed ? .stop : .waiting)) {
                EmptyView()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .fixedSize(horizontal: false, vertical: true)
                if failed, let summary = p.outcome?.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 13))
                        .foregroundStyle(IslandColors.secondaryText)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
            .padding(.bottom, 16)
            HStack(spacing: 8) {
                if failed, p.canContinueAfterLimit {
                    Button(action: model.dismiss) { Text(model.l10n("island.failed.close")) }
                        .buttonStyle(IslandButtonStyle())
                    Button { model.runAgain() } label: { Text(model.l10n("island.failed.retry")) }
                        .buttonStyle(IslandButtonStyle())
                        .disabled(model.setupMissing)
                    Button(action: model.resume) { Text(model.l10n("island.failed.continue")) }
                        .buttonStyle(IslandButtonStyle(kind: .primary))
                } else if failed {
                    Button(action: model.dismiss) { Text(model.l10n("island.failed.close")) }
                        .buttonStyle(IslandButtonStyle())
                    Button { model.runAgain() } label: { Text(model.l10n("island.failed.retry")) }
                        .buttonStyle(IslandButtonStyle(kind: .primary))
                        .disabled(model.setupMissing)
                } else {
                    Button(action: model.dismiss) { Text(model.l10n("island.unverified.close")) }
                        .buttonStyle(IslandButtonStyle())
                    Button(action: model.checkAgain) { Text(model.l10n("island.unverified.check")) }
                        .buttonStyle(IslandButtonStyle(kind: .primary))
                }
            }
            .padding(.bottom, 16)
        }
    }

    private var title: String {
        let p = model.island
        guard p.phase == .failed else { return model.l10n("island.unverified.title") }
        if model.setupMissing { return model.l10n("island.failed.noModel") }
        if let vendor = p.quotaVendor { return model.l10n("island.failed.quota", model.vendorName(vendor)) }
        if let problem = p.modelProblem {
            let name = model.vendorName(problem.vendor)
            return model.l10n(problem.signIn ? "island.failed.modelSignIn" : "island.failed.modelUnreachable", name)
        }
        if let o = p.outcome, o.canContinue, let key = IslandText.limitKey(o.reason) {
            return model.l10n(key, o.actionsDone ?? 0)
        }
        return model.l10n(IslandText.failureKey(p.outcome?.failure))
    }
}

struct DryRunIsland: View {
    let model: AppModel
    let layout: IslandLayout

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StateHeader(layout: layout, phase: .dryRun, title: IslandTitle(text: model.l10n("island.dryRun.title"), tone: .neutral)) {
                ElapsedTime(model: model)
            }
            StepRows(model: model, markAsks: true)
            Text(model.l10n("island.dryRun.note"))
                .font(.system(size: 13))
                .foregroundStyle(IslandColors.secondaryText)
                .padding(.top, 4)
                .padding(.bottom, model.island.dryRunReady ? 12 : 16)
            if model.island.dryRunReady {
                HStack(spacing: 8) {
                    Button(action: model.dismiss) { Text(model.l10n("island.dryRun.close")) }
                        .buttonStyle(IslandButtonStyle())
                    Button { model.runAgain(as: .background) } label: { Text(model.l10n("island.dryRun.run")) }
                        .buttonStyle(IslandButtonStyle(kind: .primary))
                }
                .padding(.bottom, 16)
            }
        }
    }
}

/// Guide mode: the step the user is on, in the model's words, a step
/// counter, End, and Next. The marks themselves are on the drawing overlay.
struct GuideIsland: View {
    let model: AppModel
    let layout: IslandLayout

    var body: some View {
        let steps = model.island.guideSteps
        VStack(alignment: .leading, spacing: 0) {
            StateHeader(layout: layout, phase: .guide, title: IslandTitle(text: model.l10n("island.guide.title"), tone: .accent, working: true)) {
                HStack(spacing: 10) {
                    if let p = steps.progress {
                        Text(model.l10n("island.collapsed.counter", p.current, p.total))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(IslandColors.tertiaryText)
                            .accessibilityLabel(Text(model.l10n("island.guide.progress", p.current, p.total)))
                    }
                    StopButton(title: model.l10n("island.guide.end"), action: model.stop)
                }
            }
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(steps.current?.text ?? model.l10n("island.guide.looking"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(model.island.lastSaid ?? model.l10n("island.guide.hint"))
                        .font(.system(size: 13))
                        .foregroundStyle(IslandColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: model.nextGuideStep) { Text(model.l10n("island.guide.next")) }
                    .buttonStyle(IslandButtonStyle(kind: .primary))
                    .fixedSize()
            }
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
    }
}

/// Elapsed time and Stop; beside a notch the time gives way when both do
/// not fit, Stop never does.
struct TimeAndStop: View {
    let model: AppModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                ElapsedTime(model: model)
                IslandStop(model: model).fixedSize()
            }
            IslandStop(model: model).fixedSize()
        }
    }
}
