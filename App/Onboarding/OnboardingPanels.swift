import AppCore
import SwiftUI

/// The panel over the window: the API key form, the local model form, or
/// the Antigravity explanation. Drawn inside the window (not a sheet), so
/// Esc and Cancel close it and the off-screen shots show it.
struct OnboardingPanelHost: View {
    let model: OnboardingModel
    let l10n: L10n

    var body: some View {
        ZStack {
            OnboardingInk.shade
                .contentShape(Rectangle())
                .onTapGesture { model.closeOverlay() }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                switch model.overlay {
                case .apiKey: KeyPanel(model: model, l10n: l10n)
                case .local: LocalPanel(model: model, l10n: l10n)
                case .antigravity: AntigravityPanel(model: model, l10n: l10n)
                case .none: EmptyView()
                }
            }
            .padding(24)
            .frame(width: 480, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(SurfaceColors.card)
                    .shadow(color: OnboardingInk.shadow, radius: 24, y: 12)
            )
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(SurfaceColors.line))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .onExitCommand { model.closeOverlay() }
    }
}

struct PanelTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 18, weight: .bold))
            .accessibilityAddTraits(.isHeader)
    }
}

/// A label above a control.
struct PanelField<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(ZyFont.caption).fontWeight(.semibold).foregroundStyle(SurfaceColors.secondaryInk)
            content
        }
    }
}

/// A text field drawn like the window's fields.
struct PanelFieldBox<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(SurfaceColors.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(SurfaceColors.line))
    }
}

struct PanelProblem: View {
    let text: String

    var body: some View {
        Text(text)
            .font(ZyFont.caption)
            .foregroundStyle(SurfaceColors.warn)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - API key

struct KeyPanel: View {
    @Bindable var model: OnboardingModel
    let l10n: L10n

    var body: some View {
        PanelTitle(text: l10n("onboarding.key.title"))
        PanelField(label: l10n("onboarding.key.vendor")) {
            Picker(selection: $model.keyVendorID) {
                ForEach(model.keyVendors) { vendor in
                    Text(OnboardingText.vendorName(vendor, l10n)).tag(vendor.id)
                }
            } label: {
                Text(l10n("onboarding.key.vendor"))
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        PanelField(label: l10n("onboarding.key.field")) {
            PanelFieldBox {
                SecureField(text: $model.keyDraft, prompt: Text(l10n("onboarding.key.placeholder"))) {
                    Text(l10n("onboarding.key.field"))
                }
                .onSubmit { Task { await model.checkKey() } }
            }
        }
        HStack(spacing: 12) {
            if let docs = vendor?.docsURL {
                Link(l10n("onboarding.key.where"), destination: docs)
                    .font(ZyFont.caption)
            }
            Spacer(minLength: 0)
            if model.keyCheck == .working {
                ProgressView().controlSize(.small)
            }
            Button(model.keyCheck == .working ? l10n("onboarding.key.checking") : l10n("onboarding.key.check")) {
                Task { await model.checkKey() }
            }
            .buttonStyle(OnboardingButtonStyle(kind: .plain, height: 34))
            .disabled(!model.canCheckKey)
        }
        if let failure = model.keyCheck.failure {
            PanelProblem(text: OnboardingText.failure(failure, l10n))
        }
        if !model.keyModels.isEmpty {
            PanelField(label: l10n("onboarding.form.model")) {
                ModelPicker(models: model.keyModels, selection: $model.keyModel, l10n: l10n)
            }
        }
        Text(l10n("onboarding.key.note", vendorName))
            .font(ZyFont.caption)
            .foregroundStyle(SurfaceColors.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
        PanelButtons(
            l10n: l10n, primary: l10n("onboarding.key.save"), primaryEnabled: model.canSaveKey,
            cancel: { model.closeOverlay() }, confirm: { model.saveKey() })
    }

    private var vendor: KeyVendor? { model.keyVendors.first { $0.id == model.keyVendorID } }

    private var vendorName: String { vendor.map { $0.name.name(for: l10n.language) } ?? "" }
}

// MARK: - Local model

struct LocalPanel: View {
    @Bindable var model: OnboardingModel
    let l10n: L10n

    var body: some View {
        PanelTitle(text: l10n("onboarding.local.title"))
        PanelField(label: l10n("onboarding.local.server")) {
            SegmentedChoice(
                options: model.localServers.map { .init(value: $0.id, title: $0.name.name(for: l10n.language)) },
                selection: $model.localServerID)
        }
        HStack(spacing: 12) {
            Text(l10n("onboarding.local.note", Brand.appName, serverName))
                .font(ZyFont.caption)
                .foregroundStyle(SurfaceColors.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if model.localSearch == .working {
                ProgressView().controlSize(.small)
            }
            Button(model.localSearch == .working ? l10n("onboarding.local.finding") : l10n("onboarding.local.find")) {
                Task { await model.findLocalModels() }
            }
            .buttonStyle(OnboardingButtonStyle(kind: .plain, height: 34))
            .disabled(model.localSearch == .working || model.localServerID.isEmpty)
        }
        if let failure = model.localSearch.failure {
            PanelProblem(text: OnboardingText.failure(failure, server: serverName, l10n))
        }
        if !model.localModels.isEmpty {
            PanelField(label: l10n("onboarding.form.model")) {
                ModelPicker(models: model.localModels, selection: $model.localModel, l10n: l10n)
            }
        }
        PanelButtons(
            l10n: l10n, primary: l10n("onboarding.local.use"), primaryEnabled: model.canUseLocal,
            cancel: { model.closeOverlay() }, confirm: { model.useLocalModel() })
    }

    private var serverName: String {
        model.localServers.first { $0.id == model.localServerID }?.name.name(for: l10n.language) ?? ""
    }
}

// MARK: - Antigravity

struct AntigravityPanel: View {
    let model: OnboardingModel
    let l10n: L10n

    var body: some View {
        PanelTitle(text: l10n("onboarding.agy.title"))
        Text(l10n("onboarding.agy.untested", Brand.appName))
            .fixedSize(horizontal: false, vertical: true)
        Text(model.agyIsInstalled ? l10n("onboarding.agy.installed") : l10n("onboarding.agy.notInstalled", Brand.appName))
            .foregroundStyle(SurfaceColors.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
        Text(l10n("onboarding.agy.howTo"))
            .foregroundStyle(SurfaceColors.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button(l10n("onboarding.button.close")) { model.closeOverlay() }
                .buttonStyle(OnboardingButtonStyle(kind: .primary, height: 34))
                .keyboardShortcut(.cancelAction)
        }
    }
}

// MARK: - Shared

struct ModelPicker: View {
    let models: [String]
    @Binding var selection: String?
    let l10n: L10n

    var body: some View {
        Picker(selection: $selection) {
            ForEach(models, id: \.self) { m in
                Text(verbatim: m).tag(Optional(m))
            }
        } label: {
            Text(l10n("onboarding.form.model"))
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PanelButtons: View {
    let l10n: L10n
    let primary: String
    let primaryEnabled: Bool
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Spacer()
            Button(l10n("onboarding.button.cancel"), action: cancel)
                .buttonStyle(OnboardingButtonStyle(kind: .plain, height: 34))
                .keyboardShortcut(.cancelAction)
            Button(primary, action: confirm)
                .buttonStyle(OnboardingButtonStyle(kind: .primary, height: 34))
                .disabled(!primaryEnabled)
        }
        .padding(.top, 4)
    }
}
