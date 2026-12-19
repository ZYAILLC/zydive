import AppCore
import MacBridge
import Providers
import SwiftUI

/// Voice: recognition on this Mac, the spoken language and its speech
/// model, reading replies aloud and the voice.
struct VoicePage: View {
    let services: SettingsServices
    @Environment(L10n.self) private var l10n
    @State private var modelState: SpeechModelState?
    @State private var voices: [SpeechVoice] = []
    @State private var microphones: [InputDevice] = []

    /// Languages offered for speaking to the app (BCP 47).
    static let spokenLanguages = ["en-US", "en-GB", "zh-CN", "zh-TW", "zh-HK", "ja-JP", "ko-KR", "fr-FR", "de-DE", "es-ES"]

    private var spoken: String? { services.settings.settings.voice.spokenLanguage }
    @State private var askingOpenAI = false

    private var recognitionDetail: String {
        guard services.settings.settings.voice.recognizer == .openai else {
            return l10n("settings.voice.recognition.detail")
        }
        return services.models?.hasOpenAIKey == true
            ? l10n("settings.voice.recognition.openai.detail") : l10n("settings.voice.recognition.openai.noKey")
    }

    /// OpenAI is used only after the user agreed to send recordings there.
    private func chooseRecognizer(_ recognizer: VoiceSettings.Recognizer) {
        if recognizer == .openai, let models = services.models, !models.openAIVoiceAgreed {
            askingOpenAI = true
            return
        }
        services.settings.setRecognizer(recognizer)
    }

    /// The language recognition uses: the chosen one, else a non-English
    /// interface language, else the system's, as hold-to-talk resolves it.
    private var effectiveSpoken: Locale {
        SpeechLanguage.recognitionLocale(setting: spoken, interface: services.settings.settings.language.rawValue)
    }

    var body: some View {
        let s = services.settings
        SettingsPageScaffold(title: l10n("settings.nav.voice")) {
            SettingsSection(title: l10n("settings.voice.listening")) {
                SettingsRow(title: l10n("settings.voice.recognition"), detail: recognitionDetail) {
                    PopUpChoice(
                        label: l10n("settings.voice.recognition"),
                        options: [
                            .init(value: VoiceSettings.Recognizer.system, title: l10n("settings.voice.recognition.onDevice")),
                            .init(value: VoiceSettings.Recognizer.openai, title: l10n("settings.voice.recognition.openai")),
                        ],
                        selection: s.settings.voice.recognizer,
                        choose: chooseRecognizer)
                }
                SettingsRow(title: l10n("settings.voice.microphone"), detail: l10n("settings.voice.microphone.detail")) {
                    PopUpChoice(
                        label: l10n("settings.voice.microphone"),
                        options: microphoneOptions(chosen: s.settings.voice.microphoneUID),
                        selection: s.settings.voice.microphoneUID ?? "",
                        choose: { s.setMicrophone($0.isEmpty ? nil : $0) })
                }
                SettingsRow(title: l10n("settings.voice.sounds"), detail: l10n("settings.voice.sounds.detail")) {
                    SettingsSwitch(title: l10n("settings.voice.sounds"), isOn: s.settings.voice.sounds) {
                        s.setPromptSounds($0)
                    }
                }
                SettingsRow(title: l10n("settings.voice.spokenLanguage"), detail: modelState.map(VoiceText.message(for:)), showsDivider: false) {
                    HStack(spacing: 8) {
                        if case .notInstalled? = modelState {
                            downloadButton
                        } else if case .failed? = modelState {
                            downloadButton
                        }
                        PopUpChoice(
                            label: l10n("settings.voice.spokenLanguage"),
                            options: [.init(value: "", title: l10n("settings.voice.spokenLanguage.system"))]
                                + Self.spokenLanguages.map { .init(value: $0, title: languageName($0)) },
                            selection: spoken ?? "",
                            choose: { s.setSpokenLanguage($0.isEmpty ? nil : $0) })
                    }
                }
            }
            CommonWordsSection(services: services)
            SettingsSection(title: l10n("settings.voice.speaking")) {
                SettingsRow(title: l10n("settings.voice.readAloud"), detail: l10n("settings.voice.readAloud.detail")) {
                    SettingsSwitch(title: l10n("settings.voice.readAloud"), isOn: s.settings.voice.readAnswersAloud) {
                        s.setReadAnswersAloud($0)
                    }
                }
                SettingsRow(title: l10n("settings.voice.voice"), detail: l10n("settings.voice.voice.detail"), showsDivider: false) {
                    PopUpChoice(
                        label: l10n("settings.voice.voice"),
                        options: [.init(value: "", title: l10n("settings.voice.voice.automatic"))]
                            + voices.map { .init(value: $0.identifier, title: voiceName($0)) },
                        selection: s.settings.voice.voiceIdentifier ?? "",
                        choose: { s.setVoiceIdentifier($0.isEmpty ? nil : $0) })
                }
            }
        }
        .task {
            microphones = services.inputDevices()
        }
        .sheet(isPresented: $askingOpenAI) {
            VoiceConsentSheet(host: services.models?.openAIVoiceScope?.address.host ?? "api.openai.com") { agreed in
                if agreed, let models = services.models {
                    models.agreeToOpenAIVoice()
                    services.settings.setRecognizer(.openai)
                }
                askingOpenAI = false
            }
            .environment(l10n)
        }
        .task(id: spoken) {
            voices = services.voices()
                .filter { !$0.isNovelty && !$0.isPersonal && ($0.language.hasPrefix("en") || $0.language.hasPrefix("zh")) }
                .sorted { ($0.language, $0.name) < ($1.language, $1.name) }
            guard let store = services.speechModels else { return }
            modelState = await store.refresh(effectiveSpoken)
        }
    }

    /// The system default, every microphone connected now, and the chosen
    /// one when it is not connected.
    private func microphoneOptions(chosen: String?) -> [PopUpChoice<String>.Option] {
        var options: [PopUpChoice<String>.Option] = [.init(value: "", title: l10n("settings.voice.microphone.system"))]
        options += microphones.map { .init(value: $0.uid, title: $0.name) }
        if let chosen, !microphones.contains(where: { $0.uid == chosen }) {
            options.append(.init(value: chosen, title: l10n("settings.voice.microphone.missing")))
        }
        return options
    }

    private var downloadButton: some View {
        Button(VoiceText.downloadModel) {
            guard let store = services.speechModels else { return }
            let locale = effectiveSpoken
            Task {
                let updates = await store.updates()
                let install = Task { await store.install(locale) }
                for await state in updates {
                    modelState = state
                    if state == .installed || state == .failed || state == .unsupported { break }
                }
                modelState = await install.value
            }
        }
        .buttonStyle(.zyPlain)
    }

    private func languageName(_ id: String) -> String {
        l10n.locale.localizedString(forIdentifier: id) ?? id
    }

    private func voiceName(_ v: SpeechVoice) -> String {
        l10n("settings.voice.voice.option", v.name, languageName(v.language))
    }
}

/// Safety and privacy: how tasks act, when they ask first, what is shared.
struct SafetyPage: View {
    let services: SettingsServices
    @Environment(L10n.self) private var l10n
    @State private var askOffNotice: [LocalizedText]?
    @State private var choosingApps = false

    var body: some View {
        let s = services.settings
        SettingsPageScaffold(title: l10n("settings.nav.safety")) {
            SettingsSection(title: l10n("settings.safety.howItWorks")) {
                SettingsRow(title: l10n("settings.safety.defaultMode"), detail: l10n(Self.modeDetailKey(s.settings.effectiveDefaultMode))) {
                    SegmentedChoice(
                        options: RunMode.defaultModeChoices(allowTakeover: s.settings.allowTakeover)
                            .map { .init(value: $0, title: l10n(Self.modeKey($0))) },
                        selection: Binding(get: { s.settings.effectiveDefaultMode }, set: { s.setDefaultMode($0) }))
                    .accessibilityLabel(Text(l10n("settings.safety.defaultMode")))
                }
                SettingsRow(title: l10n("settings.safety.allowTakeover"), detail: l10n("settings.safety.allowTakeover.detail")) {
                    SettingsSwitch(title: l10n("settings.safety.allowTakeover"), isOn: s.settings.allowTakeover) {
                        s.setAllowTakeover($0)
                    }
                }
                if s.settings.allowTakeover {
                    SettingsRow(title: l10n("settings.safety.sensitivity"), detail: l10n("settings.safety.sensitivity.detail")) {
                        SegmentedChoice(
                            options: [
                                .init(value: TakeoverSensitivity.low, title: l10n("settings.safety.sensitivity.low")),
                                .init(value: .normal, title: l10n("settings.safety.sensitivity.normal")),
                                .init(value: .high, title: l10n("settings.safety.sensitivity.high")),
                            ],
                            selection: Binding(get: { s.settings.takeoverSensitivity }, set: { s.setTakeoverSensitivity($0) }))
                        .accessibilityLabel(Text(l10n("settings.safety.sensitivity")))
                    }
                }
                SettingsRow(title: l10n("settings.safety.stop"), detail: l10n("settings.safety.stop.detail"), showsDivider: false) {
                    HStack(spacing: 6) {
                        KeyCap(text: l10n("settings.shortcuts.key.escape"))
                        KeyCap(text: l10n("settings.shortcuts.key.escape"))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(l10n("settings.safety.stop.keys")))
                }
            }
            SettingsSection(title: l10n("settings.safety.askFirst")) {
                SettingsRow(title: l10n("settings.safety.askFirst.row"), detail: l10n("settings.safety.askFirst.detail")) {
                    SettingsSwitch(title: l10n("settings.safety.askFirst"), isOn: s.settings.askMeFirst) { on in
                        if case .needsConfirmation(let lines) = s.setAskMeFirst(on) { askOffNotice = lines }
                    }
                }
                SettingsRow(title: l10n("settings.safety.judgeDecides"), detail: l10n("settings.safety.judgeDecides.detail")) {
                    SettingsSwitch(title: l10n("settings.safety.judgeDecides"), isOn: s.settings.judgeDecides) {
                        s.setJudgeDecides($0)
                    }
                }
                SettingsRow(title: l10n("settings.safety.wait"), detail: l10n("settings.safety.wait.detail"), showsDivider: false) {
                    PopUpChoice(
                        label: l10n("settings.safety.wait"),
                        options: AppSettings.confirmWaitChoices.map { .init(value: $0, title: l10n("settings.safety.wait.seconds", $0)) },
                        selection: s.settings.confirmWaitSeconds, choose: { s.setConfirmWait($0) })
                }
            }
            SettingsSection(title: l10n("settings.safety.shared")) {
                SettingsRow(title: l10n("settings.safety.shareScope"), detail: recipientLine) {
                    PopUpChoice(
                        label: l10n("settings.safety.shareScope"), options: scopeOptions,
                        selection: scopeValue, choose: { s.setShareScope($0.isEmpty ? .screen : .app(bundleID: $0)) })
                }
                SettingsRow(title: l10n("settings.safety.neverLook"), detail: l10n("settings.safety.neverLook.detail"), showsDivider: false) {
                    Button(l10n("settings.safety.neverLook.choose")) { choosingApps = true }
                        .buttonStyle(.zyPlain)
                }
                let apps = s.neverLookApps(defaults: services.defaultNeverLook())
                if !apps.isEmpty {
                    Text(apps.map(services.appName).joined(separator: l10n("settings.common.listSeparator")))
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                        .padding(.bottom, 8)
                }
            }
            OtherToolsSection(services: services)
        }
        .sheet(isPresented: Binding(get: { askOffNotice != nil }, set: { if !$0 { askOffNotice = nil } })) {
            AskMeFirstOffSheet(lines: askOffNotice ?? []) { confirmed in
                if confirmed { s.confirmAskMeFirstOff() }
                askOffNotice = nil
            }
            .environment(l10n)
        }
        .sheet(isPresented: $choosingApps) {
            NeverLookSheet(services: services) { choosingApps = false }
                .environment(l10n)
        }
    }

    private var scopeValue: String {
        if case .app(let id) = services.settings.settings.shareScope { return id }
        return ""
    }

    private var scopeOptions: [PopUpChoice<String>.Option] {
        var out: [PopUpChoice<String>.Option] = [.init(value: "", title: l10n("settings.safety.shareScope.screen"))]
        var apps = services.runningApps()
        if !scopeValue.isEmpty, !apps.contains(where: { $0.bundleID == scopeValue }) {
            apps.insert(AppChoice(bundleID: scopeValue, name: services.appName(scopeValue)), at: 0)
        }
        out += apps.map { .init(value: $0.bundleID, title: l10n("settings.safety.shareScope.app", $0.name)) }
        return out
    }

    /// "Currently sent to: <vendor>".
    private var recipientLine: String {
        guard let task = services.settings.settings.taskModel else { return l10n("settings.safety.shareScope.nobody") }
        let name = services.models?.vendor(task.vendor)?.names.name(for: l10n.language) ?? task.vendor
        return l10n("settings.safety.shareScope.sentTo", name)
    }

    static func modeKey(_ m: RunMode) -> String {
        switch m {
        case .dryRun: "settings.safety.mode.dryRun"
        case .background: "settings.safety.mode.background"
        case .takeover: "settings.safety.mode.takeover"
        case .guide: "settings.safety.mode.guide"
        }
    }

    static func modeDetailKey(_ m: RunMode) -> String {
        switch m {
        case .dryRun: "settings.safety.mode.dryRun.detail"
        case .background: "settings.safety.mode.background.detail"
        case .takeover: "settings.safety.mode.takeover.detail"
        case .guide: "settings.safety.mode.guide.detail"
        }
    }
}

/// The notice before "Ask me first" goes off: what runs without asking,
/// what still asks.
struct AskMeFirstOffSheet: View {
    let lines: [LocalizedText]
    let answer: (Bool) -> Void
    @Environment(L10n.self) private var l10n

    var body: some View {
        SettingsSheet(title: lines.first.map { text($0) } ?? "") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(lines.dropFirst().enumerated()), id: \.offset) { _, line in
                    Text(text(line))
                        .font(ZyFont.body)
                        .foregroundStyle(SurfaceColors.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } buttons: {
            Button(l10n("settings.safety.askFirst.keepOn")) { answer(false) }
                .buttonStyle(.zyPrimary)
                .keyboardShortcut(.defaultAction)
            Button(l10n("settings.safety.askFirst.turnOff")) { answer(true) }
                .buttonStyle(.zyPlain)
        }
    }

    private func text(_ t: LocalizedText) -> String {
        l10n.preference.text(t.key, table: StringTable(key: t.key)?.fileName ?? "", arguments: t.args)
    }

    /// Keys the package hands over (`AskMeFirst.offNotice`), spelled out so
    /// the string check sees them in the app's sources.
    static let builtByThePackage = [
        "settings.safety.askMeFirst.offNotice.title", "settings.safety.askMeFirst.offNotice.runs",
        "settings.safety.askMeFirst.offNotice.stillAsks", "settings.safety.askMeFirst.offNotice.otherTools",
    ]
}

/// The apps the model never sees: remove one, or add one from Applications.
struct NeverLookSheet: View {
    let services: SettingsServices
    let close: () -> Void
    @Environment(L10n.self) private var l10n

    var body: some View {
        let s = services.settings
        let defaults = services.defaultNeverLook()
        let apps = s.neverLookApps(defaults: defaults)
        SettingsSheet(title: l10n("settings.safety.neverLook"), subtitle: l10n("settings.safety.neverLook.detail")) {
            VStack(alignment: .leading, spacing: 0) {
                if apps.isEmpty {
                    Text(l10n("settings.safety.neverLook.empty"))
                        .font(ZyFont.caption).foregroundStyle(SurfaceColors.secondaryInk)
                        .padding(.vertical, 8)
                }
                ForEach(apps, id: \.self) { id in
                    HStack {
                        Text(services.appName(id)).font(ZyFont.body).foregroundStyle(SurfaceColors.ink)
                        Spacer()
                        Button(l10n("settings.safety.neverLook.remove")) { s.removeNeverLookApp(id, defaults: defaults) }
                            .buttonStyle(.zyPlain)
                            .accessibilityLabel(Text(l10n("settings.safety.neverLook.removeNamed", services.appName(id))))
                    }
                    .padding(.vertical, 6)
                }
            }
        } buttons: {
            Button(l10n("settings.safety.neverLook.add")) {
                if let id = services.chooseApp() { s.addNeverLookApp(id, defaults: defaults) }
            }
            .buttonStyle(.zyPlain)
            Button(l10n("settings.common.done"), action: close)
                .buttonStyle(.zyPrimary)
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// "Send your recordings to OpenAI?": shown before OpenAI recognition is
/// first used.
struct VoiceConsentSheet: View {
    let host: String
    let answer: (Bool) -> Void
    @Environment(L10n.self) private var l10n

    var body: some View {
        SettingsSheet(
            title: l10n("settings.voice.consent.title"),
            subtitle: l10n("settings.voice.consent.subtitle", host, Brand.appName)
        ) {
            VStack(alignment: .leading, spacing: 0) {
                line("settings.voice.consent.voice", "settings.voice.consent.voice.detail")
                line("settings.voice.consent.hints", "settings.voice.consent.hints.detail", last: true)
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
