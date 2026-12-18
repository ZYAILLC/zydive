import AppCore
import SwiftUI

/// The onboarding window's content: 640 × 560, four steps, the language
/// switch top right. Every control calls `OnboardingModel`, where the rules
/// live and are tested.
struct OnboardingRootView: View {
    let model: OnboardingModel
    let l10n: L10n
    /// Draws the window buttons (only for the off-screen shots: the real
    /// window has its own).
    var drawsWindowButtons = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            SurfaceColors.background
            VStack(alignment: .leading, spacing: 16) {
                OnboardingHeader(title: OnboardingText.title(model.step, l10n), subtitle: subtitle)
                // Larger text or a longer translation scrolls instead of
                // pushing the footer out of the window.
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView(.vertical) { content }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                OnboardingFooter(model: model, l10n: l10n)
            }
            .padding(EdgeInsets(top: 60, leading: 40, bottom: 24, trailing: 40))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityHidden(model.overlay != .none)

            if drawsWindowButtons {
                HStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { i in
                        Circle().fill(OnboardingInk.windowDots[i]).frame(width: 12, height: 12)
                    }
                }
                .padding(18)
                .accessibilityHidden(true)
            }

            LanguagePicker(l10n: l10n)
                .padding(.top, 12)
                .padding(.trailing, 18)
                .frame(maxWidth: .infinity, alignment: .trailing)

            if model.overlay != .none {
                OnboardingPanelHost(model: model, l10n: l10n)
            }
        }
        .frame(width: ZyMetrics.onboardingSize.width, height: ZyMetrics.onboardingSize.height)
        .foregroundStyle(SurfaceColors.ink)
        .font(ZyFont.body)
        .interfaceLanguage(l10n)
    }

    private var subtitle: String {
        switch model.step {
        case .chooseAI: l10n("onboarding.choose.subtitle")
        case .whatIsSent:
            model.selectedConnection?.onThisMac == true
                ? l10n("onboarding.sent.subtitleLocal") : l10n("onboarding.sent.subtitle", Brand.appName)
        case .permissions: l10n("onboarding.permissions.subtitle")
        case .tryIt: l10n("onboarding.try.subtitle")
        }
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .chooseAI: ChooseAIStep(model: model, l10n: l10n)
        case .whatIsSent: WhatIsSentStep(model: model, l10n: l10n)
        case .permissions: PermissionsStep(model: model, l10n: l10n)
        case .tryIt: TryItStep(model: model, l10n: l10n)
        }
    }
}

struct OnboardingHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 24, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .foregroundStyle(SurfaceColors.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Step dots on the left; Back, Set up later and the main button on the right.
struct OnboardingFooter: View {
    let model: OnboardingModel
    let l10n: L10n

    var body: some View {
        HStack(alignment: .center) {
            StepDots(step: model.step)
                .accessibilityElement()
                .accessibilityLabel(Text(l10n("onboarding.step.progress", model.step.number, OnboardingStep.allCases.count)))
            Spacer(minLength: 12)
            HStack(spacing: 10) {
                if model.canGoBack {
                    Button(l10n("onboarding.button.back")) { model.back() }
                        .buttonStyle(OnboardingButtonStyle(kind: .plain))
                }
                if model.step == .permissions && !model.requiredPermissionsGranted {
                    Button(l10n("onboarding.permissions.later")) { model.setUpLater() }
                        .buttonStyle(OnboardingButtonStyle(kind: .plain))
                }
                Button(primaryTitle) { model.continueTapped() }
                    .buttonStyle(OnboardingButtonStyle(kind: .primary))
                    .disabled(!model.canContinue)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityHint(Text(hint))
            }
        }
    }

    private var primaryTitle: String {
        switch model.step {
        case .chooseAI, .permissions: l10n("onboarding.button.continue")
        case .whatIsSent: l10n("onboarding.button.agree")
        case .tryIt: l10n("onboarding.button.done")
        }
    }

    /// Why the main button is off, for VoiceOver.
    private var hint: String {
        guard !model.canContinue else { return "" }
        switch model.step {
        case .chooseAI: return l10n("onboarding.choose.hint")
        case .permissions: return l10n("onboarding.permissions.required", Brand.appName)
        case .whatIsSent, .tryIt: return ""
        }
    }
}

struct StepDots: View {
    let step: OnboardingStep

    var body: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases, id: \.self) { s in
                Capsule()
                    .fill(s == step ? SurfaceColors.accent : OnboardingInk.dot)
                    .frame(width: s == step ? 22 : 8, height: 8)
            }
        }
    }
}

/// A window button 40 high (footer) or 38/34 high (rows), as the layouts draw them.
struct OnboardingButtonStyle: ButtonStyle {
    enum Kind { case plain, primary }
    var kind: Kind
    var height: CGFloat = 40

    func makeBody(configuration: Configuration) -> some View {
        OnboardingButtonBody(kind: kind, height: height, configuration: configuration)
    }
}

private struct OnboardingButtonBody: View {
    let kind: OnboardingButtonStyle.Kind
    let height: CGFloat
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZyMetrics.buttonCornerRadius, style: .continuous)
        configuration.label
            .font(ZyFont.button)
            .lineLimit(1)
            .foregroundStyle(kind == .primary ? SurfaceColors.onAccent : SurfaceColors.ink)
            .padding(.horizontal, ZyMetrics.buttonPadding)
            .frame(minHeight: height)
            .background(kind == .primary ? SurfaceColors.accent : SurfaceColors.field, in: shape)
            .overlay(shape.strokeBorder(kind == .primary ? SurfaceColors.accent : SurfaceColors.line))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .contentShape(shape)
    }
}

// MARK: - Step 1: choose your AI

struct ChooseAIStep: View {
    let model: OnboardingModel
    let l10n: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            card(.chatGPT, icon: "arrow.up.forward.square", title: l10n("onboarding.choose.chatgpt.title")) {
                chatGPTTrailing
            }
            card(.antigravity, icon: "arrow.up.forward.square", title: l10n("onboarding.choose.antigravity.title")) {
                Chip(
                    text: model.agyIsInstalled
                        ? l10n("onboarding.choose.antigravity.notYet") : l10n("onboarding.choose.antigravity.notInstalled"),
                    kind: .warn)
            }
            card(.apiKey, icon: "key", title: l10n("onboarding.choose.apiKey.title")) {
                connectButton(.apiKey, title: l10n("onboarding.choose.apiKey.add")) { model.openKeyForm() }
            }
            card(.local, icon: "cpu", title: l10n("onboarding.choose.local.title")) {
                connectButton(.local, title: l10n("onboarding.choose.local.setUp")) { model.openLocalForm() }
            }
        }
    }

    @ViewBuilder private var chatGPTTrailing: some View {
        if model.chatGPT == .working {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Button(l10n("onboarding.button.cancel")) { model.cancelChatGPT() }
                    .buttonStyle(OnboardingButtonStyle(kind: .plain, height: 38))
            }
        } else if model.connection(.chatGPT) != nil {
            Chip(text: l10n("onboarding.choose.connected"), kind: .ok)
        } else if model.chatGPT.failure == .planUsageNotEnabled {
            Button(l10n("onboarding.choose.chatgpt.enable")) { model.connectChatGPT() }
                .buttonStyle(OnboardingButtonStyle(kind: .primary, height: 38))
        } else {
            Button(l10n("onboarding.choose.chatgpt.signIn")) { model.connectChatGPT() }
                .buttonStyle(OnboardingButtonStyle(kind: .primary, height: 38))
        }
    }

    /// "Add key" / "Set up", or "Connected" and "Change" once connected.
    @ViewBuilder private func connectButton(_ kind: AIKind, title: String, action: @escaping () -> Void) -> some View {
        if model.connection(kind) != nil {
            HStack(spacing: 10) {
                Chip(text: l10n("onboarding.choose.connected"), kind: .ok)
                Button(l10n("onboarding.choose.change"), action: action)
                    .buttonStyle(OnboardingButtonStyle(kind: .plain, height: 38))
            }
        } else {
            Button(title, action: action)
                .buttonStyle(OnboardingButtonStyle(kind: .plain, height: 38))
        }
    }

    private func detail(_ kind: AIKind) -> String {
        if let ai = model.connection(kind) {
            let who = kind == .chatGPT ? l10n("onboarding.choose.chatgpt.title") : ai.recipient.name(for: l10n.language)
            return l10n("onboarding.choose.using", who, ai.model.model)
        }
        switch kind {
        case .chatGPT:
            return model.chatGPT == .working
                ? l10n("onboarding.choose.chatgpt.waiting") : l10n("onboarding.choose.chatgpt.detail")
        case .antigravity: return l10n("onboarding.choose.antigravity.detail")
        case .apiKey: return l10n("onboarding.choose.apiKey.detail")
        case .local: return l10n("onboarding.choose.local.detail")
        }
    }

    private func failure(_ kind: AIKind) -> String? {
        guard kind == .chatGPT, model.connection(.chatGPT) == nil, let f = model.chatGPT.failure else { return nil }
        return OnboardingText.failure(f, l10n)
    }

    private func card<Trailing: View>(
        _ kind: AIKind, icon: String, title: String, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        let selected = model.selected == kind
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(SurfaceColors.accent)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(detail(kind))
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                if let failure = failure(kind) {
                    Text(failure)
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.warn)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.horizontal, selected ? 15 : 16)
        .padding(.vertical, selected ? 14 : 15)
        .background(selected ? OnboardingInk.selectedCard : SurfaceColors.card, in: shape)
        .overlay(shape.strokeBorder(selected ? SurfaceColors.accent : SurfaceColors.line, lineWidth: selected ? 2 : 1))
        .contentShape(shape)
        .onTapGesture { model.select(kind) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityAction(named: Text(l10n("onboarding.choose.select"))) { model.select(kind) }
    }
}

// MARK: - Step 2: what gets sent

struct WhatIsSentStep: View {
    let model: OnboardingModel
    let l10n: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 0) {
                row(l10n("onboarding.sent.screen"), screenDetail)
                row(l10n("onboarding.sent.windowText"), l10n("onboarding.sent.windowText.detail"))
                row(l10n("onboarding.sent.voice"), l10n("onboarding.sent.voice.detail"))
                row(l10n("onboarding.sent.passwords"), l10n("onboarding.sent.passwords.detail"))
            }
            HStack(spacing: 12) {
                Text(l10n("onboarding.sent.share"))
                    .foregroundStyle(SurfaceColors.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ShareScopeMenu(model: model, l10n: l10n)
            }
        }
    }

    private var recipient: String {
        model.selectedConnection?.recipient.name(for: l10n.language) ?? ""
    }

    private var screenDetail: String {
        let local = model.selectedConnection?.onThisMac == true
        switch (model.sharedAppName, local) {
        case (let app?, true): return l10n("onboarding.sent.screen.detailLocalApp", app, recipient)
        case (let app?, false): return l10n("onboarding.sent.screen.detailApp", app, recipient)
        case (nil, true): return l10n("onboarding.sent.screen.detailLocal", recipient)
        case (nil, false): return l10n("onboarding.sent.screen.detail", recipient)
        }
    }

    private func row(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(title).fontWeight(.semibold).frame(width: 130, alignment: .leading)
            Text(detail)
                .foregroundStyle(SurfaceColors.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(SurfaceColors.line).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }
}

/// "Whole screen" or one app, as a pop-up button.
struct ShareScopeMenu: View {
    let model: OnboardingModel
    let l10n: L10n

    var body: some View {
        Menu {
            Button(l10n("onboarding.sent.share.screen")) { model.setShareScope(.screen) }
            if !model.shareableApps.isEmpty { Divider() }
            ForEach(model.shareableApps) { app in
                Button(app.name) { model.setShareScope(.app(bundleID: app.bundleID)) }
            }
        } label: {
            HStack(spacing: 9) {
                Text(model.sharedAppName ?? l10n("onboarding.sent.share.screen"))
                    .font(ZyFont.popUp)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(SurfaceColors.ink)
            .padding(.leading, 13)
            .padding(.trailing, 10)
            .frame(height: 34)
            .background(SurfaceColors.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(SurfaceColors.line))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text(l10n("onboarding.sent.share.label")))
        .accessibilityValue(Text(model.sharedAppName ?? l10n("onboarding.sent.share.screen")))
    }
}

// MARK: - Step 3: permissions

struct PermissionsStep: View {
    let model: OnboardingModel
    let l10n: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.progress.permissionsDeferred && !model.requiredPermissionsGranted {
                Text(l10n("onboarding.permissions.required", Brand.appName))
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.warn)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(SurfaceColors.warnBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                ForEach(PermissionKind.allCases, id: \.self) { kind in
                    PermissionRow(model: model, l10n: l10n, kind: kind)
                }
            }
            if model.suggestReopen {
                HStack(spacing: 12) {
                    Text(l10n("onboarding.permissions.reopen.note", Brand.appName))
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(l10n("onboarding.permissions.reopen", Brand.appName)) { model.reopenApp() }
                        .buttonStyle(OnboardingButtonStyle(kind: .plain, height: 30))
                }
            }
            Text(l10n("onboarding.permissions.fullDisk", Brand.appName))
                .foregroundStyle(SurfaceColors.secondaryInk)
        }
    }
}

struct PermissionRow: View {
    let model: OnboardingModel
    let l10n: L10n
    let kind: PermissionKind

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17))
                .foregroundStyle(SurfaceColors.accent)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text(OnboardingText.permissionTitle(kind, l10n)).fontWeight(.semibold)
                    if !kind.isRequired {
                        Chip(text: l10n("onboarding.permissions.optional"))
                    }
                }
                Text(OnboardingText.permissionDetail(kind, l10n))
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(SurfaceColors.line).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var trailing: some View {
        switch model.action(kind) {
        case .none:
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).accessibilityHidden(true)
                Text(l10n("onboarding.permissions.allowed"))
            }
            .fontWeight(.semibold)
            .foregroundStyle(SurfaceColors.ok)
        case .allow:
            Button(l10n("onboarding.permissions.allow")) { Task { await model.tapPermission(kind) } }
                .buttonStyle(OnboardingButtonStyle(kind: kind.isRequired ? .primary : .plain, height: 34))
                .accessibilityLabel(Text(l10n("onboarding.permissions.allowNamed", OnboardingText.permissionTitle(kind, l10n))))
        case .openSettings:
            Button(l10n("onboarding.permissions.openSettings")) { Task { await model.tapPermission(kind) } }
                .buttonStyle(OnboardingButtonStyle(kind: kind.isRequired ? .primary : .plain, height: 34))
                .accessibilityLabel(
                    Text(l10n("onboarding.permissions.openSettingsNamed", OnboardingText.permissionTitle(kind, l10n))))
        }
    }

    private var icon: String {
        switch kind {
        case .screenRecording: "display"
        case .accessibility: "accessibility"
        case .inputMonitoring: "keyboard"
        case .microphone: "mic"
        }
    }
}

// MARK: - Step 4: try it

struct TryItStep: View {
    let model: OnboardingModel
    let l10n: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            let caps = OnboardingText.keycaps(model.talkShortcut, l10n)
            HStack(spacing: 10) {
                ForEach(Array(caps.enumerated()), id: \.offset) { i, cap in
                    if i > 0 {
                        Text(verbatim: "+").foregroundStyle(SurfaceColors.secondaryInk)  // l10n-ignore
                    }
                    Keycap(text: cap)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .background(SurfaceColors.sidebar, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(l10n("onboarding.try.keysLabel", caps.joined(separator: " "))))

            Text(l10n("onboarding.try.hold")).fontWeight(.semibold)
            VStack(spacing: 8) {
                ForEach(OnboardingText.examples(l10n), id: \.self) { example in
                    Button {
                        model.tryExample(example)
                    } label: {
                        Text(example)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 11)
                            .background(SurfaceColors.sidebar, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text(l10n("onboarding.try.exampleHint")))
                }
            }
            Text(l10n("onboarding.try.dryRun"))
                .foregroundStyle(SurfaceColors.secondaryInk)
        }
    }
}

struct Keycap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 18, weight: .semibold))
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(SurfaceColors.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(OnboardingInk.dot, lineWidth: 1)
            )
            .overlay(alignment: .bottom) {
                UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10, style: .continuous)
                    .fill(OnboardingInk.dot)
                    .frame(height: 3)
            }
    }
}
