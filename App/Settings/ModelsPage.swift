import AgentHost
import AppCore
import Providers
import SwiftUI

/// Models: what runs tasks and quick checks, the ChatGPT plan, API keys.
struct ModelsPage: View {
    let services: SettingsServices
    @Environment(L10n.self) private var l10n
    @State private var adding: ModelsModel.VendorCard?
    @State private var showing: ModelsModel.VendorCard?
    @State private var consent: ConsentAsk?
    @State private var addingServer = false

    /// A pending "What gets sent" question.
    struct ConsentAsk: Identifiable {
        let id = UUID()
        /// Display name of the recipient.
        let recipient: String
        let host: String
        /// What to do once the user agrees.
        let agree: @MainActor () -> Void
    }

    var body: some View {
        SettingsPageScaffold(title: l10n("settings.nav.models")) {
            if let models = services.models {
                inUse(models)
                plans(models)
                keys(models)
            } else {
                RowNote(text: l10n("settings.models.unavailable"), kind: .problem)
            }
        }
        .task {
            await services.models?.loadModels()
            await services.agyPlan?.refresh()
        }
        .sheet(item: $adding) { card in
            if let models = services.models {
                AddKeySheet(models: models, card: card, openURL: services.openURL) { adding = nil }
                    .environment(l10n)
            }
        }
        .sheet(item: $showing) { card in
            if let models = services.models {
                VendorSheet(models: models, card: card) { showing = nil }
                    .environment(l10n)
            }
        }
        .sheet(isPresented: $addingServer) {
            if let models = services.models {
                AddServerSheet(models: models) { addingServer = false }
                    .environment(l10n)
            }
        }
        .sheet(item: $consent) { ask in
            ConsentSheet(recipient: ask.recipient, host: ask.host) { agreed in
                if agreed { ask.agree() }
                consent = nil
            }
            .environment(l10n)
        }
    }

    // MARK: In use

    private func inUse(_ models: ModelsModel) -> some View {
        let s = services.settings.settings
        return SettingsSection(title: l10n("settings.models.inUse")) {
            HStack(alignment: .top, spacing: 10) {
                useCard(
                    title: l10n("settings.models.inUse.tasks"), detail: l10n("settings.models.inUse.tasks.detail"),
                    choice: s.taskModel, sameOption: false, models: models, role: .task)
                useCard(
                    title: l10n("settings.models.inUse.checks"), detail: l10n("settings.models.inUse.checks.detail"),
                    choice: s.judgeModel, sameOption: true, models: models, role: .judge)
                liveCard(models)
            }
            .padding(.top, 10)
            SettingsRow(title: l10n("settings.models.single"), detail: l10n("settings.models.single.detail")) {
                SettingsSwitch(title: l10n("settings.models.single"), isOn: s.singleModel) {
                    services.settings.setSingleModel($0)
                }
            }
            SettingsRow(title: l10n("settings.models.fast"), detail: l10n("settings.models.fast.detail"), showsDivider: false) {
                SettingsSwitch(title: l10n("settings.models.fast"), isOn: s.fastReplies) {
                    services.settings.setFastReplies($0)
                }
            }
        }
    }

    /// Live conversations: a realtime model of a vendor whose key is saved,
    /// or Automatic. What a conversation sends is shown and agreed to each
    /// time one starts, so choosing asks nothing.
    private func liveCard(_ models: ModelsModel) -> some View {
        let options = models.liveOptions
        var items: [PopUpChoice<UseValue>.Option] = [.init(value: .same, title: l10n("settings.models.inUse.live.automatic"))]
        for o in options { items.append(.init(value: .model(o.id), title: optionTitle(o, models))) }
        let chosen = models.liveChoice
        let selected: UseValue = chosen.map { .model($0.id) } ?? .same
        let title = l10n("settings.models.inUse.live")
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(ZyFont.bodyEmphasized).foregroundStyle(SurfaceColors.ink)
                Text(l10n("settings.models.inUse.live.detail")).font(ZyFont.caption).foregroundStyle(SurfaceColors.secondaryInk)
            }
            HStack(spacing: 8) {
                if options.isEmpty {
                    Text(l10n("settings.models.inUse.live.needsKey"))
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    PopUpChoice(
                        label: title, options: items, selection: selected,
                        choose: { value in
                            if case .model(let id) = value {
                                models.useForLive(options.first { $0.id == id })
                            } else {
                                models.useForLive(nil)
                            }
                        },
                        placeholder: l10n("settings.models.inUse.live.automatic"))
                    Chip(text: l10n("settings.models.unverified"), kind: .warn)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SurfaceColors.sidebar, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// The value of a pop-up: a model, or "same as Run tasks".
    enum UseValue: Hashable {
        case same
        case none
        case model(String)
    }

    private func useCard(
        title: String, detail: String, choice: ModelChoice?, sameOption: Bool, models: ModelsModel,
        role: ModelsModel.Role
    ) -> some View {
        let options = models.options
        var items: [PopUpChoice<UseValue>.Option] = []
        if sameOption { items.append(.init(value: .same, title: l10n("settings.models.inUse.same"))) }
        // Antigravity runs whole tasks; it is never a quick-check model.
        let agy = role == .task ? services.agyPlan : nil
        let agyOffered = agy.map { $0.availability.path != nil || $0.inUse } ?? false
        if agyOffered, let agy {
            let ready: Bool = if case .ready = agy.availability { true } else { false }
            items.append(
                .init(
                    value: .model(Self.agyOptionID), title: l10n("settings.models.agy.option"), disabled: !ready && !agy.inUse,
                    note: ready ? nil : l10n("settings.models.agy.notReady")))
        }
        for o in options {
            items.append(
                .init(
                    value: .model(o.id), title: optionTitle(o, models), disabled: !o.seesImages,
                    note: o.seesImages ? nil : l10n("settings.models.cannotSeeScreen")))
        }
        let selected: UseValue =
            AgyPlan.isChosen(choice) && role == .task
            ? .model(Self.agyOptionID)
            : choice.flatMap { c in options.first { $0.vendor == c.vendor && $0.model == c.model }.map { .model($0.id) } }
                ?? (sameOption ? .same : .none)
        let current = models.option(for: choice)
        let agyUnverified = role == .task && AgyPlan.isChosen(choice) && !AgySupport.verified
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(ZyFont.bodyEmphasized).foregroundStyle(SurfaceColors.ink)
                Text(detail).font(ZyFont.caption).foregroundStyle(SurfaceColors.secondaryInk)
            }
            HStack(spacing: 8) {
                PopUpChoice(
                    label: title, options: items, selection: selected,
                    choose: { value in pick(value, role: role, models: models) },
                    placeholder: options.isEmpty && !agyOffered
                        ? l10n("settings.models.inUse.connectFirst") : l10n("settings.models.inUse.choose"))
                if let current, !current.verified {
                    Chip(text: l10n("settings.models.unverified"), kind: .warn)
                } else if agyUnverified {
                    Chip(text: l10n("settings.models.unverified"), kind: .warn)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SurfaceColors.sidebar, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func optionTitle(_ o: ModelOption, _ models: ModelsModel) -> String {
        let vendor = models.vendor(o.vendor)?.names.name(for: l10n.language) ?? o.vendor
        return l10n("settings.models.option", vendor, o.displayName)
    }

    private func pick(_ value: UseValue, role: ModelsModel.Role, models: ModelsModel) {
        switch value {
        case .same, .none:
            if role == .judge { models.useTaskModelForChecks() }
        case .model(Self.agyOptionID):
            useAgy()
        case .model(let id):
            guard let option = models.options.first(where: { $0.id == id }) else { return }
            if case .needsConsent(let scope) = models.use(option, as: role) {
                let name = models.vendor(option.vendor)?.names.name(for: l10n.language) ?? option.vendor
                consent = ConsentAsk(recipient: name, host: scope.address.host) {
                    models.agreeAndUse(option, as: role, scope: scope)
                }
            }
        }
    }

    static let agyOptionID = AgyPlan.vendorID + "/" + AgyPlan.defaultModel

    private func useAgy() {
        guard let agy = services.agyPlan else { return }
        if case .needsConsent(let scope) = agy.use() {
            consent = ConsentAsk(recipient: l10n("settings.models.agy.recipient"), host: scope.address.host) {
                agy.agreeAndUse()
            }
        }
    }

    // MARK: Plans

    private func plans(_ models: ModelsModel) -> some View {
        SettingsSection(title: l10n("settings.models.plans"), note: l10n("settings.models.plans.note")) {
            HStack(alignment: .center, spacing: 14) {
                VendorMark(letter: "C")
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text(verbatim: "ChatGPT").font(ZyFont.bodyEmphasized).foregroundStyle(SurfaceColors.ink)  // l10n-ignore
                        if models.chatGPTAccess?.apiVendor.verified == false {
                            Chip(text: l10n("settings.models.unverified"), kind: .warn)
                        }
                    }
                    Text(chatGPTDetail(models))
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                chatGPTControls(models)
            }
            .padding(.vertical, ZyMetrics.rowVerticalPadding)
            if let problem = models.chatGPTProblem {
                RowNote(text: l10n(problem), kind: .problem)
            }
            if models.chatGPTRevocationUnconfirmed {
                RowNote(text: l10n("settings.models.chatgpt.revokeUnconfirmed"))
            }
            if let agy = services.agyPlan {
                Rectangle().fill(SurfaceColors.line).frame(height: 1)
                agyRow(agy)
            }
        }
    }

    /// Antigravity: installed and signed in, or what to do first. The app
    /// never installs agy or signs in for the user.
    private func agyRow(_ agy: AgyPlanModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                VendorMark(letter: "A")
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text(l10n("settings.models.agy.name")).font(ZyFont.bodyEmphasized).foregroundStyle(SurfaceColors.ink)
                        if !AgySupport.verified {
                            Chip(text: l10n("settings.models.unverified"), kind: .warn)
                        }
                    }
                    Text(l10n(Self.agyDetailKey(agy.availability)))
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                agyControls(agy)
            }
            .padding(.vertical, ZyMetrics.rowVerticalPadding)
            RowNote(text: l10n("settings.models.agy.note", Brand.appName))
            agyPathRow(agy)
        }
    }

    /// Where agy is, when it is not in a usual place.
    private func agyPathRow(_ agy: AgyPlanModel) -> some View {
        let path = services.settings.settings.agyPath
        return SettingsRow(
            title: l10n("settings.models.agy.path"),
            detail: path.map { l10n("settings.models.agy.path.chosen", $0) } ?? l10n("settings.models.agy.path.auto"),
            showsDivider: false
        ) {
            HStack(spacing: 8) {
                if path != nil {
                    Button(l10n("settings.models.agy.path.reset")) {
                        services.settings.setAgyPath(nil)
                        Task { await agy.refresh() }
                    }
                    .buttonStyle(.zyPlain)
                }
                Button(l10n("settings.models.agy.path.choose")) {
                    guard let picked = services.chooseProgram() else { return }
                    services.settings.setAgyPath(picked)
                    Task { await agy.refresh() }
                }
                .buttonStyle(.zyPlain)
            }
        }
    }

    @ViewBuilder private func agyControls(_ agy: AgyPlanModel) -> some View {
        switch agy.availability {
        case .unknown, .checking:
            ProgressView().controlSize(.small)
        case .notInstalled:
            Button(l10n("settings.models.agy.howToInstall")) { services.openURL(AgyPlan.installURL) }
                .buttonStyle(.zyPlain)
            Button(l10n("settings.models.agy.checkAgain")) { Task { await agy.refresh() } }
                .buttonStyle(.zyPlain)
        case .signedOut, .noAnswer:
            Button(l10n("settings.models.agy.openTerminal")) { services.openTerminal() }
                .buttonStyle(.zyPlain)
            Button(l10n("settings.models.agy.checkAgain")) { Task { await agy.refresh() } }
                .buttonStyle(.zyPlain)
        case .ready:
            if agy.inUse {
                Chip(text: l10n("settings.models.agy.inUse"), kind: .ok)
                Button(l10n("settings.models.agy.stopUsing")) { agy.stopUsing() }
                    .buttonStyle(.zyPlain)
            } else {
                Button(l10n("settings.models.agy.use")) { useAgy() }
                    .buttonStyle(.zyPrimary)
            }
        }
    }

    static func agyDetailKey(_ a: AgyAvailability) -> String {
        switch a {
        case .unknown, .checking: "settings.models.agy.checking"
        case .notInstalled: "settings.models.agy.notInstalled"
        case .signedOut: "settings.models.agy.signedOut"
        case .noAnswer: "settings.models.agy.noAnswer"
        case .ready: "settings.models.agy.ready"
        }
    }

    private func chatGPTDetail(_ models: ModelsModel) -> String {
        switch models.chatGPT {
        case .ready(let a)?, .planUsageNotEnabled(let a)?, .signInRequired(let a)?:
            if let email = a.email { return l10n("settings.models.chatgpt.account", email) }
        default: break
        }
        return l10n("settings.models.chatgpt.detail")
    }

    @ViewBuilder private func chatGPTControls(_ models: ModelsModel) -> some View {
        switch models.chatGPT {
        case .ready?:
            Chip(text: l10n("settings.models.connected"), kind: .ok)
            Button(l10n("settings.models.chatgpt.manageUsage")) { services.openURL(ChatGPTEndpoints.manageUsageURL) }
                .buttonStyle(.zyPlain)
            Button(l10n("settings.models.chatgpt.disconnect")) { Task { await models.signOutOfChatGPT() } }
                .buttonStyle(.zyPlain)
        case .planUsageNotEnabled?:
            Chip(text: l10n("settings.models.chatgpt.planUsageOff"), kind: .warn)
            Button(l10n("settings.models.chatgpt.enablePlanUsage")) { signIn(models, .enablePlanUsage) }
                .buttonStyle(.zyPrimary)
            Button(l10n("settings.models.chatgpt.disconnect")) { Task { await models.signOutOfChatGPT() } }
                .buttonStyle(.zyPlain)
        case .signingIn?:
            ProgressView().controlSize(.small)
            Text(l10n("settings.models.chatgpt.waiting")).font(ZyFont.caption).foregroundStyle(SurfaceColors.secondaryInk)
            Button(l10n("settings.common.cancel")) { Task { await models.cancelChatGPTSignIn() } }
                .buttonStyle(.zyPlain)
        case .signInRequired?:
            Button(l10n("settings.models.chatgpt.signInAgain")) { signIn(models, .automatic) }
                .buttonStyle(.zyPrimary)
        case .signedOut?, nil:
            Button(l10n("settings.models.chatgpt.continue")) { signIn(models, .automatic) }
                .buttonStyle(.zyPrimary)
        }
    }

    private func signIn(_ models: ModelsModel, _ target: ChatGPTLoginTarget) {
        let page = CallbackPage(
            successTitle: l10n("settings.models.chatgpt.callback.successTitle"),
            successBody: l10n("settings.models.chatgpt.callback.successBody", Brand.appName),
            failureTitle: l10n("settings.models.chatgpt.callback.failureTitle"),
            failureBody: l10n("settings.models.chatgpt.callback.failureBody", Brand.appName),
            language: l10n.language.rawValue)
        let open = services.openBrowser
        let start: @MainActor () -> Void = {
            Task { await models.signInToChatGPT(target, page: page, openBrowser: open) }
        }
        if models.chatGPTNeedsConsent {
            let host = models.chatGPTAccess?.apiVendor.baseURL?.host ?? ""
            consent = ConsentAsk(recipient: l10n("settings.models.chatgpt.recipient"), host: host) {
                models.agreeToChatGPT()
                start()
            }
        } else {
            start()
        }
    }

    // MARK: API keys

    private func keys(_ models: ModelsModel) -> some View {
        SettingsSection(title: l10n("settings.models.keys"), note: l10n("settings.models.keys.note")) {
            ForEach(ModelsModel.VendorCard.Group.allCases, id: \.self) { group in
                let cards = models.allCards.filter { $0.group == group }
                if group == .custom {
                    HStack {
                        Text(l10n(Self.groupKey(group)))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(SurfaceColors.secondaryInk)
                        Spacer()
                        Button(l10n("settings.models.custom.add")) { addingServer = true }
                            .buttonStyle(ZyButtonStyle(kind: .plain))
                    }
                    .padding(.top, 12)
                    if !cards.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                            ForEach(cards) { card in vendorCard(card, models) }
                        }
                        .padding(.top, 8)
                    }
                } else if !cards.isEmpty {
                    Text(l10n(Self.groupKey(group)))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SurfaceColors.secondaryInk)
                        .padding(.top, 12)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(cards) { card in vendorCard(card, models) }
                    }
                    .padding(.top, 8)
                }
            }
            if models.keychainFailed {
                RowNote(text: l10n("settings.models.keychainFailed"), kind: .problem)
            }
        }
    }

    static func groupKey(_ g: ModelsModel.VendorCard.Group) -> String {
        switch g {
        case .international: "settings.models.keys.international"
        case .china: "settings.models.keys.china"
        case .local: "settings.models.keys.local"
        case .custom: "settings.models.keys.custom"
        }
    }

    private func vendorCard(_ card: ModelsModel.VendorCard, _ models: ModelsModel) -> some View {
        let name = card.name(l10n.language)
        let connected = models.connectedVendor(of: card)
        return HStack(spacing: 11) {
            VendorMark(letter: String(name.prefix(1)).uppercased())
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(ZyFont.bodyEmphasized).foregroundStyle(SurfaceColors.ink).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if !card.verified {
                    Chip(text: l10n("settings.models.unverified"), kind: .warn)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if connected != nil {
                Button {
                    showing = card
                } label: {
                    Chip(text: l10n("settings.models.connected"), kind: .ok)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(l10n("settings.models.manage", name)))
            } else {
                Button(l10n("settings.models.add")) { adding = card }
                    .buttonStyle(ZyButtonStyle(kind: .plain))
                    .accessibilityLabel(Text(l10n("settings.models.addFor", name)))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(SurfaceColors.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(SurfaceColors.line))
    }
}

// MARK: - Sheets

/// Keys `ModelsModel.problemKey` hands over for ChatGPT problems, spelled
/// out so the string check sees them in the app's sources.
enum ChatGPTProblemText {
    static let builtByThePackage = [
        "settings.models.chatgpt.problem.network", "settings.models.chatgpt.problem.inProgress",
        "settings.models.chatgpt.problem.timedOut", "settings.models.chatgpt.problem.denied",
        "settings.models.chatgpt.problem.browser", "settings.models.chatgpt.problem.notEligible",
        "settings.models.chatgpt.problem.consent", "settings.models.chatgpt.problem.other",
    ]
}

/// What a check failure says, for the add-key form and the vendor sheet.
@MainActor
enum KeyCheckText {
    static func message(_ failure: KeyCheckFailure, vendor: String, _ l10n: L10n) -> String {
        switch failure {
        case .notAKey: l10n("settings.models.check.notAKey")
        case .wrongKey: l10n("settings.models.check.wrongKey", vendor)
        case .noQuota: l10n("settings.models.check.noQuota", vendor)
        case .network: l10n("settings.models.check.network", vendor)
        case .region: l10n("settings.models.check.region", vendor)
        case .refused: l10n("settings.models.check.refused", vendor)
        case .noModels: l10n("settings.models.check.noModels")
        case .consentNeeded: l10n("settings.models.check.consent", vendor)
        case .other(let detail): l10n("settings.models.check.other", detail)
        }
    }
}

/// Add a key: the region when the vendor has two, the key, where to get
/// one, and the check that runs before anything is saved.
struct AddKeySheet: View {
    let models: ModelsModel
    let card: ModelsModel.VendorCard
    let openURL: (URL) -> Void
    let close: () -> Void
    @Environment(L10n.self) private var l10n
    @State private var region: String
    @State private var typed = ""
    @State private var failure: KeyCheckFailure?
    @State private var running = false

    init(
        models: ModelsModel, card: ModelsModel.VendorCard, openURL: @escaping (URL) -> Void, close: @escaping () -> Void,
        shownFailure: KeyCheckFailure? = nil
    ) {
        self.models = models
        self.card = card
        self.openURL = openURL
        self.close = close
        _region = State(initialValue: card.vendors.first?.id ?? card.id)
        _failure = State(initialValue: shownFailure)
    }

    private var vendor: VendorDescriptor? { card.vendors.first { $0.id == region } }

    /// A local server that may need no key: the field is optional.
    private var keyOptional: Bool { vendor.map(ModelsModel.keyOptional) ?? false }

    var body: some View {
        let name = card.name(l10n.language)
        SettingsSheet(title: l10n("settings.models.addKey.title", name)) {
            if card.needsRegion {
                VStack(alignment: .leading, spacing: 6) {
                    Text(l10n("settings.models.addKey.region")).font(ZyFont.bodyEmphasized).foregroundStyle(SurfaceColors.ink)
                    SegmentedChoice(
                        options: card.vendors.map { .init(value: $0.id, title: l10n(Self.regionKey($0.region))) },
                        selection: $region)
                    Text(l10n("settings.models.addKey.region.detail"))
                        .font(ZyFont.caption).foregroundStyle(SurfaceColors.secondaryInk)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                let field = keyOptional ? l10n("settings.models.addKey.token") : l10n("settings.models.addKey.key")
                Text(field).font(ZyFont.bodyEmphasized).foregroundStyle(SurfaceColors.ink)
                SecureField(field, text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .disabled(running)
                    .onSubmit(check)
                if keyOptional {
                    Text(l10n("settings.models.addKey.token.detail"))
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let docs = vendor?.docsURL {
                    Button(l10n("settings.models.addKey.whereToGet")) { openURL(docs) }
                        .buttonStyle(.link)
                        .font(ZyFont.caption)
                }
            }
            if let vendor, let host = vendor.baseURL?.host {
                Text(l10n("settings.models.addKey.notice", vendor.names.name(for: l10n.language), host))
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(l10n("settings.models.addKey.checking")).font(ZyFont.caption).foregroundStyle(SurfaceColors.secondaryInk)
                }
            } else if let failure {
                Text(KeyCheckText.message(failure, vendor: name, l10n))
                    .font(ZyFont.caption)
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } buttons: {
            Button(l10n("settings.common.cancel"), action: close)
                .buttonStyle(.zyPlain)
                .keyboardShortcut(.cancelAction)
            Button(l10n(keyOptional ? "settings.models.addKey.connect" : "settings.models.addKey.save"), action: check)
                .buttonStyle(.zyPrimary)
                .disabled(running || (!keyOptional && typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
    }

    private func check() {
        guard !running else { return }
        running = true
        failure = nil
        let text = typed
        let vendorID = region
        Task {
            let result = await models.addKey(text, for: vendorID)
            running = false
            if let f = result.failure {
                failure = f
            } else {
                typed = ""
                close()
            }
        }
    }

    static func regionKey(_ r: VendorRegion) -> String {
        r == .cn ? "settings.models.region.china" : "settings.models.region.international"
    }
}

/// A connected vendor: the key's last characters, a fresh check, removal.
struct VendorSheet: View {
    let models: ModelsModel
    let card: ModelsModel.VendorCard
    let close: () -> Void
    @Environment(L10n.self) private var l10n
    @State private var confirmRemove = false

    var body: some View {
        let name = card.name(l10n.language)
        let vendor = models.connectedVendor(of: card)
        SettingsSheet(title: name) {
            if let vendor {
                SettingsRow(title: l10n("settings.models.vendor.key"), detail: card.needsRegion ? l10n(AddKeySheet.regionKey(vendor.region)) : nil) {
                    Text(models.keys[vendor.id]?.masked ?? l10n("settings.models.vendor.noKey"))
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(SurfaceColors.secondaryInk)
                }
                SettingsRow(title: l10n("settings.models.vendor.models"), showsDivider: false) {
                    Text(l10n("settings.models.vendor.modelCount", models.models[vendor.id]?.count ?? 0))
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                }
                if models.checking.contains(vendor.id) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(l10n("settings.models.addKey.checking")).font(ZyFont.caption)
                    }
                } else if let result = models.lastCheck[vendor.id] {
                    if let f = result.failure {
                        RowNote(text: KeyCheckText.message(f, vendor: name, l10n), kind: .problem)
                    } else {
                        RowNote(text: l10n("settings.models.vendor.ok"))
                    }
                }
            }
        } buttons: {
            if let vendor {
                Button(l10n("settings.models.vendor.remove")) { confirmRemove = true }
                    .buttonStyle(.zyPlain)
                Button(l10n("settings.models.vendor.check")) { Task { await models.recheck(vendor.id) } }
                    .buttonStyle(.zyPlain)
                    .disabled(models.checking.contains(vendor.id))
            }
            Button(l10n("settings.common.done"), action: close)
                .buttonStyle(.zyPrimary)
                .keyboardShortcut(.defaultAction)
        }
        .confirmationDialog(l10n("settings.models.vendor.remove.title", name), isPresented: $confirmRemove) {
            Button(l10n("settings.models.vendor.remove"), role: .destructive) {
                if let vendor { models.removeKey(vendor.id) }
                close()
            }
            Button(l10n("settings.common.cancel"), role: .cancel) {}
        } message: {
            Text(l10n("settings.models.vendor.remove.detail"))
        }
    }
}

/// "What gets sent": shown before a vendor first gets task content.
struct ConsentSheet: View {
    let recipient: String
    let host: String
    let answer: (Bool) -> Void
    @Environment(L10n.self) private var l10n

    var body: some View {
        SettingsSheet(
            title: l10n("settings.consent.title", recipient),
            subtitle: l10n("settings.consent.subtitle", recipient, host, Brand.appName)
        ) {
            VStack(alignment: .leading, spacing: 0) {
                line("settings.consent.screen", "settings.consent.screen.detail")
                line("settings.consent.appText", "settings.consent.appText.detail")
                line("settings.consent.request", "settings.consent.request.detail")
                line("settings.consent.personal", "settings.consent.personal.detail")
                line("settings.consent.passwords", "settings.consent.passwords.detail", last: true)
            }
        } buttons: {
            Button(l10n("settings.common.cancel")) { answer(false) }
                .buttonStyle(.zyPlain)
                .keyboardShortcut(.cancelAction)
            Button(l10n("settings.consent.agree")) { answer(true) }
                .buttonStyle(.zyPrimary)
        }
    }

    private func line(_ title: String, _ detail: String, last: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(l10n(title)).font(ZyFont.bodyEmphasized).foregroundStyle(SurfaceColors.ink).frame(width: 110, alignment: .leading)
            Text(l10n(detail)).font(ZyFont.caption).foregroundStyle(SurfaceColors.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) {
            if !last { Rectangle().fill(SurfaceColors.line).frame(height: 1) }
        }
    }
}

/// Add an OpenAI-compatible server at an address the user enters: https
/// (plain http only on this Mac), an optional name and key, and whether its
/// models see images. The check lists its models before anything is kept.
struct AddServerSheet: View {
    let models: ModelsModel
    let close: () -> Void
    @Environment(L10n.self) private var l10n
    @State private var address = ""
    @State private var name = ""
    @State private var key = ""
    @State private var seesImages = true
    @State private var problem: ModelsModel.CustomProblem?
    @State private var running = false

    private var host: String? { try? ServiceAddress(address).host }

    var body: some View {
        SettingsSheet(title: l10n("settings.models.custom.title")) {
            field(l10n("settings.models.custom.address"), detail: l10n("settings.models.custom.address.detail")) {
                TextField(l10n("settings.models.custom.address"), text: $address)
                    .textFieldStyle(.roundedBorder)
                    .disabled(running)
            }
            field(l10n("settings.models.custom.name"), detail: nil) {
                TextField(l10n("settings.models.custom.name.placeholder"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .disabled(running)
            }
            field(l10n("settings.models.custom.key"), detail: nil) {
                SecureField(l10n("settings.models.custom.key"), text: $key)
                    .textFieldStyle(.roundedBorder)
                    .disabled(running)
            }
            Toggle(l10n("settings.models.custom.seesImages"), isOn: $seesImages)
                .toggleStyle(.checkbox)
                .disabled(running)
            Text(l10n("settings.models.custom.seesImages.detail"))
                .font(ZyFont.caption)
                .foregroundStyle(SurfaceColors.secondaryInk)
            if let host {
                Text(l10n("settings.models.custom.notice", host))
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(l10n("settings.models.addKey.checking")).font(ZyFont.caption).foregroundStyle(SurfaceColors.secondaryInk)
                }
            } else if let problem {
                Text(message(problem))
                    .font(ZyFont.caption)
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } buttons: {
            Button(l10n("settings.common.cancel"), action: close)
                .buttonStyle(.zyPlain)
                .keyboardShortcut(.cancelAction)
            Button(l10n("settings.models.custom.check"), action: check)
                .buttonStyle(.zyPrimary)
                .disabled(running || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func field<Content: View>(_ title: String, detail: String?, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(ZyFont.bodyEmphasized).foregroundStyle(SurfaceColors.ink)
            content()
            if let detail {
                Text(detail)
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func message(_ p: ModelsModel.CustomProblem) -> String {
        switch p {
        case .address: l10n("settings.models.custom.problem.address")
        case .full: l10n("settings.models.custom.problem.full", AppSettings.customEndpointLimit)
        case .check(let f): KeyCheckText.message(f, vendor: host ?? address, l10n)
        }
    }

    private func check() {
        guard !running else { return }
        running = true
        problem = nil
        let (a, n, k, images) = (address, name, key, seesImages)
        Task {
            let result = await models.addCustom(address: a, name: n, key: k, seesImages: images)
            running = false
            if let result {
                problem = result
            } else {
                key = ""
                close()
            }
        }
    }
}
