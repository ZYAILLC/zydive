import AppCore
import Foundation
import TestSupport
import Testing

/// First-run onboarding: every button of the window drives one method of
/// `OnboardingModel`; these tests press them with fake services and check
/// what changes (settings, consents, progress, system requests).
@MainActor @Suite struct OnboardingModelTests {
    // MARK: Step 1

    @Test func continueNeedsTheSelectedAIConnected() async {
        let h = OnboardingHarness()
        h.model.start()
        #expect(h.model.step == .chooseAI)
        #expect(!h.model.canContinue)
        #expect(!h.model.canGoBack)

        h.model.select(.chatGPT)
        #expect(h.model.selected == .chatGPT)
        #expect(!h.model.canContinue, "selected but not connected")
        h.model.continueTapped()
        #expect(h.model.step == .chooseAI, "Continue does nothing while disabled")

        h.model.connectChatGPT()
        #expect(h.model.chatGPT == .working)
        await settle()
        #expect(h.connector.calls.contains("signIn"))
        #expect(h.model.chatGPT == .idle)
        #expect(h.model.connection(.chatGPT) == FakeConnector.chatGPT)
        #expect(h.model.canContinue)

        h.model.continueTapped()
        #expect(h.model.step == .whatIsSent)
        #expect(h.store.current.step == .whatIsSent, "saved at once")
    }

    @Test func connectingDoesNotAgreeToSendTaskContent() async {
        let h = OnboardingHarness()
        h.model.start()
        h.model.connectChatGPT()
        await settle()
        let consents = ConsentStore(settings: h.settings)
        for target in FakeConnector.chatGPT.taskConsents {
            #expect(consents.check(target.scope!).isGranted == false, "\(target.vendor) before Agree")
        }
        #expect(h.settings.current.taskModel == nil)
    }

    @Test func planUsageLeftOffAsksForItOnTheNextClick() async {
        let h = OnboardingHarness()
        h.connector.signInResult = .failure(.planUsageNotEnabled)
        h.model.start()
        h.model.connectChatGPT()
        await settle()
        #expect(h.model.chatGPT == .failed(.planUsageNotEnabled))
        #expect(h.model.connection(.chatGPT) == nil)
        #expect(!h.model.canContinue)

        h.connector.signInResult = .success(FakeConnector.chatGPT)
        h.model.connectChatGPT()
        await settle()
        #expect(h.connector.calls == ["agyInstalled", "signIn", "signIn(enablePlanUsage)"])
        #expect(h.model.canContinue)
    }

    @Test func cancellingTheBrowserSignInLeavesNothingConnected() async {
        let h = OnboardingHarness()
        h.connector.holdSignIn = true
        h.model.start()
        h.model.connectChatGPT()
        await settle()
        h.model.connectChatGPT()
        #expect(h.connector.calls.filter { $0 == "signIn" }.count == 1, "a second click while waiting starts nothing")
        h.model.cancelChatGPT()
        await settle()
        #expect(h.model.chatGPT == .failed(.cancelled))
        #expect(h.model.connection(.chatGPT) == nil)
        #expect(!h.model.canContinue)
    }

    @Test func antigravityOnlyExplainsAndIsNeverSelected() {
        let h = OnboardingHarness()
        h.connector.agy = false
        h.model.start()
        #expect(h.model.agyIsInstalled == false)
        h.model.select(.antigravity)
        #expect(h.model.overlay == .antigravity)
        #expect(h.model.selected == nil)
        #expect(!h.model.canContinue)
        h.model.closeOverlay()
        #expect(h.model.overlay == .none)
        #expect(h.connector.calls == ["agyInstalled"], "agy is only looked up: nothing is installed or run")

        let installed = OnboardingHarness()
        installed.connector.agy = true
        installed.model.start()
        #expect(installed.model.agyIsInstalled)
        installed.model.select(.antigravity)
        #expect(installed.model.selected == nil, "not offered even when installed: untested with this app")
    }

    @Test func anAPIKeyIsCheckedThenSavedAndTheFormForgetsIt() async {
        let h = OnboardingHarness()
        h.model.start()
        h.model.openKeyForm()
        #expect(h.model.overlay == .apiKey)
        #expect(h.model.selected == .apiKey)
        #expect(h.model.keyVendorID == "openai")
        #expect(!h.model.canCheckKey, "no key typed")
        #expect(!h.model.canContinue, "Continue waits while the form is open")

        h.model.keyDraft = "  sk-test-onboarding-0000  "
        #expect(h.model.canCheckKey)
        #expect(!h.model.canSaveKey, "not checked yet")
        await h.model.checkKey()
        #expect(h.model.keyModels == ["gpt-5.2", "gpt-5.2-mini"])
        #expect(h.model.keyModel == "gpt-5.2")
        h.model.keyModel = "gpt-5.2-mini"
        #expect(h.model.canSaveKey)

        h.model.saveKey()
        #expect(h.connector.calls.contains("saveKey(openai,gpt-5.2-mini)"))
        #expect(h.connector.keysSeen == ["sk-test-onboarding-0000", "sk-test-onboarding-0000"], "trimmed, only to check and save")
        #expect(h.model.overlay == .none)
        #expect(h.model.keyDraft.isEmpty, "the typed key is gone once saved")
        #expect(h.model.connection(.apiKey)?.model == ModelChoice(vendor: "openai", model: "gpt-5.2-mini"))
        #expect(h.model.selected == .apiKey)
        #expect(h.model.canContinue)
        let stored = String(decoding: h.backend.data(forKey: OnboardingProgressStore.defaultsKey) ?? Data(), as: UTF8.self)
        #expect(!stored.contains("sk-test"), "the key is never kept with the progress")
    }

    @Test func aRefusedKeyIsNotSavedAndEditingClearsTheResult() async {
        let h = OnboardingHarness()
        h.connector.keyResult = .failure(.badKey)
        h.model.start()
        h.model.openKeyForm()
        h.model.keyDraft = "sk-wrong-000000000000"
        await h.model.checkKey()
        #expect(h.model.keyCheck == .failed(.badKey))
        #expect(!h.model.canSaveKey)
        h.model.saveKey()
        #expect(!h.connector.calls.contains { $0.hasPrefix("saveKey") })

        h.model.keyDraft = "sk-right-00000000000"
        #expect(h.model.keyCheck == .idle, "typing again clears the old answer")

        h.connector.keyResult = .success(["m1"])
        await h.model.checkKey()
        #expect(h.model.canSaveKey)
        h.model.keyVendorID = "qwen-cn"
        #expect(h.model.keyModels.isEmpty, "another vendor needs its own check")
        #expect(!h.model.canSaveKey)

        h.model.closeOverlay()
        #expect(h.model.keyDraft.isEmpty, "Cancel forgets the typed key")
        #expect(h.model.connection(.apiKey) == nil)
    }

    @Test func aKeyWithNoModelsOrAKeychainErrorShowsWhy() async {
        let h = OnboardingHarness()
        h.connector.keyResult = .success([])
        h.model.start()
        h.model.openKeyForm()
        h.model.keyDraft = "sk-test-0000000000000"
        await h.model.checkKey()
        #expect(h.model.keyCheck == .failed(.noModels))

        h.connector.keyResult = .success(["m"])
        h.connector.saveFailure = .keychain
        await h.model.checkKey()
        h.model.saveKey()
        #expect(h.model.keyCheck == .failed(.keychain))
        #expect(h.model.overlay == .apiKey, "the form stays open")
        #expect(h.model.connection(.apiKey) == nil)
    }

    @Test func aLocalModelIsFoundAndUsed() async {
        let h = OnboardingHarness()
        h.connector.localResult = .failure(.notRunning)
        h.model.start()
        h.model.openLocalForm()
        #expect(h.model.overlay == .local)
        #expect(h.model.localServerID == "ollama")
        await h.model.findLocalModels()
        #expect(h.model.localSearch == .failed(.notRunning))
        #expect(!h.model.canUseLocal)

        h.connector.localResult = .success(["llava:13b", "qwen3-vl:8b"])
        h.model.localServerID = "lmstudio"
        #expect(h.model.localSearch == .idle)
        await h.model.findLocalModels()
        #expect(h.connector.calls.contains("localModels(lmstudio)"))
        h.model.localModel = "qwen3-vl:8b"
        h.model.useLocalModel()
        #expect(h.connector.calls.contains("useLocal(lmstudio,qwen3-vl:8b)"))
        #expect(h.model.overlay == .none)
        #expect(h.model.selected == .local)
        #expect(h.model.selectedConnection?.onThisMac == true)
        #expect(h.model.canContinue)
    }

    @Test func theLastConnectedAIIsTheSelectedOneAndCardsSwitchSelection() async {
        let h = OnboardingHarness()
        h.model.start()
        h.model.connectChatGPT()
        await settle()
        h.model.openLocalForm()
        await h.model.findLocalModels()
        h.model.useLocalModel()
        #expect(h.model.selected == .local)
        h.model.select(.chatGPT)
        #expect(h.model.selectedConnection?.kind == .chatGPT)
        h.model.select(.apiKey)
        #expect(!h.model.canContinue, "the key card is not connected")
    }

    // MARK: Step 2

    @Test func agreeRecordsTheConsentAndTheTaskModel() async throws {
        let h = OnboardingHarness()
        h.model.start()
        h.model.connectChatGPT()
        await settle()
        h.model.continueTapped()
        #expect(h.model.step == .whatIsSent)
        #expect(h.settings.current.consents.isEmpty)

        let before = Date()
        h.model.continueTapped()
        #expect(h.model.step == .permissions)
        let consents = ConsentStore(settings: h.settings)
        for target in FakeConnector.chatGPT.taskConsents {
            #expect(consents.check(try #require(target.scope)).isGranted, "\(target.vendor)")
        }
        let record = try #require(h.settings.current.consents.first { $0.vendor == "chatgpt" })
        #expect(record.noticeVersion == ConsentNotice.version)
        #expect(record.categories == ConsentCategory.task)
        #expect(record.agreedAt >= before.addingTimeInterval(-1))
        #expect(h.settings.current.taskModel == ModelChoice(vendor: "chatgpt", model: "gpt-5.2"))
    }

    @Test func theShareScopeCanBeOneApp() async {
        let apps = [ShareableApp(bundleID: "com.apple.Notes", name: "Notes")]
        let h = OnboardingHarness(apps: apps)
        h.model.start()
        #expect(h.model.shareableApps == apps)
        #expect(h.model.sharedAppName == nil)
        h.model.setShareScope(.app(bundleID: "com.apple.Notes"))
        #expect(h.settings.current.shareScope == .app(bundleID: "com.apple.Notes"))
        #expect(h.model.sharedAppName == "Notes")
        h.model.setShareScope(.screen)
        #expect(h.settings.current.shareScope == .screen)
    }

    // MARK: Step 3

    func atPermissions(_ h: OnboardingHarness) async {
        h.model.start()
        h.model.connectChatGPT()
        await settle()
        h.model.continueTapped()
        h.model.continueTapped()
    }

    @Test func requiredPermissionsGateContinueAndTheMicrophoneCanBeSkipped() async {
        let h = OnboardingHarness()
        await atPermissions(h)
        #expect(h.model.step == .permissions)
        #expect(!h.model.canContinue)
        h.permissions.statuses[.screenRecording] = .granted
        h.permissions.statuses[.accessibility] = .granted
        h.model.refreshPermissions()
        #expect(!h.model.canContinue, "Input Monitoring is still needed")
        h.permissions.statuses[.inputMonitoring] = .granted
        h.model.refreshPermissions()
        #expect(h.model.canContinue, "the microphone is optional")
        #expect(h.model.action(.microphone) == .allow)

        h.model.continueTapped()
        #expect(h.model.step == .tryIt)
        #expect(h.store.current.microphoneSkipped)
        #expect(!h.model.isWatchingPermissions, "no polling after the step")
    }

    @Test func eachRowCallsTheOfficialRequestFirstThenSystemSettings() async {
        let h = OnboardingHarness()
        await atPermissions(h)
        #expect(h.model.action(.screenRecording) == .allow)
        await h.model.tapPermission(.screenRecording)
        #expect(h.permissions.requests == [.screenRecording])
        #expect(h.model.action(.screenRecording) == .openSettings)
        #expect(h.model.suggestReopen, "asked, still off: offer to reopen")
        await h.model.tapPermission(.screenRecording)
        #expect(h.permissions.opened == [.screenRecording])

        #expect(h.model.action(.accessibility) == .openSettings)
        await h.model.tapPermission(.accessibility)
        #expect(h.permissions.requests == [.screenRecording, .accessibility], "the prompting check, once")
        await h.model.tapPermission(.accessibility)
        #expect(h.permissions.opened == [.screenRecording, .accessibility])

        await h.model.tapPermission(.inputMonitoring)
        #expect(h.permissions.requests.last == .inputMonitoring)

        h.permissions.answers[.microphone] = .granted
        await h.model.tapPermission(.microphone)
        #expect(h.permissions.requests.last == .microphone)
        #expect(h.model.status(.microphone) == .granted, "read again right after the answer")
        #expect(h.model.action(.microphone) == .none)
        await h.model.tapPermission(.microphone)
        #expect(h.permissions.requests.filter { $0 == .microphone }.count == 1, "an allowed row has no button")

        h.permissions.statuses[.microphone] = .notGranted
        h.model.refreshPermissions()
        #expect(h.model.action(.microphone) == .openSettings, "after a refusal only System Settings can change it")
    }

    @Test func rowsTurnAllowedByThemselvesOncePerSecond() async {
        let h = OnboardingHarness()
        await atPermissions(h)
        #expect(h.model.isWatchingPermissions)
        #expect(await h.clock.waitForSleepers(1))
        h.permissions.grantAll()
        #expect(!h.model.canContinue, "not read yet")
        h.clock.advance(by: 0.5)
        await settle()
        #expect(!h.model.canContinue, "half a second: not yet")
        h.clock.advance(by: 0.5)
        await settle()
        #expect(h.model.status(.accessibility) == .granted)
        #expect(h.model.canContinue)
        #expect(!h.model.suggestReopen)

        h.model.back()
        #expect(h.model.step == .whatIsSent)
        #expect(!h.model.isWatchingPermissions, "polling stops when the step is left")
    }

    @Test func setUpLaterClosesAndTheNextLaunchReturnsToPermissions() async {
        let h = OnboardingHarness()
        await atPermissions(h)
        h.model.setUpLater()
        #expect(h.endings.value == [.setUpLater])
        #expect(!h.model.isWatchingPermissions)
        #expect(h.store.current.permissionsDeferred)
        #expect(h.settings.current.onboardingDone == false)

        let next = h.relaunch()
        #expect(OnboardingLaunch.decide(settings: next.settings.current, progress: next.store.current) == .show(.permissions))
        next.model.start()
        #expect(next.model.step == .permissions)
        #expect(next.model.progress.permissionsDeferred, "the step says why it is needed")
        #expect(next.model.isWatchingPermissions)
        next.permissions.grantAll()
        next.model.refreshPermissions()
        next.model.continueTapped()
        #expect(!next.store.current.permissionsDeferred)
    }

    // MARK: Step 4 and the end

    @Test func doneEndsOnboardingAndTheFirstTaskIsADryRun() async {
        let h = OnboardingHarness()
        await atPermissions(h)
        h.permissions.grantAll()
        h.model.refreshPermissions()
        h.model.continueTapped()
        #expect(h.model.talkShortcut == Shortcut.defaultTalk)
        h.model.continueTapped()
        #expect(h.endings.value == [.finished])
        #expect(h.settings.current.onboardingDone)
        #expect(OnboardingLaunch.decide(settings: h.settings.current, progress: h.store.current) == .none)

        let firstRun = FirstRunDryRun(progress: h.store)
        #expect(firstRun.mode(for: .background) == .dryRun)
        #expect(firstRun.mode(for: .background) == .background, "only the first task")
        #expect(firstRun.mode(for: .takeover) == .takeover)
    }

    @Test func anExampleSentenceEndsOnboardingAndIsTried() async {
        let h = OnboardingHarness()
        h.model.tryExample("Scroll down")
        #expect(h.endings.value.isEmpty, "only on the last step")
        await atPermissions(h)
        h.permissions.grantAll()
        h.model.refreshPermissions()
        h.model.continueTapped()
        h.model.tryExample("Scroll down")
        #expect(h.endings.value == [.tryExample("Scroll down")])
        #expect(FirstRunDryRun(progress: h.store).mode(for: .background) == .dryRun)
        h.model.continueTapped()
        #expect(h.endings.value.count == 1, "ends once")
    }

    @Test func theTalkShortcutShownIsTheSavedOne() {
        let h = OnboardingHarness()
        let moved = Shortcut(keyCode: 49, modifiers: [.control, .shift])
        h.settings.update { $0.shortcuts.talk = moved }
        let again = h.relaunch()
        #expect(again.model.talkShortcut == moved)
    }

    // MARK: Resume

    @Test func closingTheWindowKeepsTheStepForTheNextLaunch() async {
        let h = OnboardingHarness()
        h.model.start()
        h.model.connectChatGPT()
        await settle()
        h.model.continueTapped()
        h.model.windowClosed()
        #expect(h.endings.value == [.closed])

        let next = h.relaunch()
        let launch = OnboardingLaunch.decide(settings: next.settings.current, progress: next.store.current)
        #expect(launch == .show(.whatIsSent))
        next.model.start()
        #expect(next.model.selectedConnection == FakeConnector.chatGPT, "the connection is remembered")
        #expect(next.model.canContinue)
    }

    @Test func aStepWhoseEarlierStepIsMissingFallsBack() {
        var progress = OnboardingProgress()
        progress.step = .permissions
        var settings = AppSettings()
        #expect(OnboardingLaunch.decide(settings: settings, progress: progress) == .show(.chooseAI))
        progress.selected = .chatGPT
        progress.connections[.chatGPT] = FakeConnector.chatGPT
        #expect(OnboardingLaunch.decide(settings: settings, progress: progress) == .show(.whatIsSent), "not agreed yet")
        settings.taskModel = FakeConnector.chatGPT.model
        #expect(OnboardingLaunch.decide(settings: settings, progress: progress) == .show(.permissions))
        settings.onboardingDone = true
        #expect(OnboardingLaunch.decide(settings: settings, progress: progress) == .none)
    }

    @Test func backWalksTheStepsAndTheFirstStepHasNoBack() async {
        let h = OnboardingHarness()
        await atPermissions(h)
        h.model.back()
        h.model.back()
        #expect(h.model.step == .chooseAI)
        h.model.back()
        #expect(h.model.step == .chooseAI)
    }

    @Test func endingStopsAWaitingSignIn() async {
        let h = OnboardingHarness()
        h.connector.holdSignIn = true
        h.model.start()
        h.model.connectChatGPT()
        await settle()
        h.model.windowClosed()
        #expect(h.connector.calls.contains("cancelSignIn"))
        h.model.windowClosed()
        #expect(h.endings.value == [.closed])
    }

    // MARK: Stored progress

    @Test func progressReadsFieldByFieldAndKeepsNoUnknownKinds() throws {
        let json = """
            {"step": 2, "selected": "chatGPT", "requested": ["screenRecording", "teleport"],
             "permissionsDeferred": "yes", "connections": "broken", "firstRunIsDryRun": true}
            """
        let p = try JSONDecoder().decode(OnboardingProgress.self, from: Data(json.utf8))
        #expect(p.step == .permissions)
        #expect(p.selected == .chatGPT)
        #expect(p.requested == [.screenRecording])
        #expect(p.permissionsDeferred == false)
        #expect(p.connections.isEmpty)
        #expect(p.firstRunIsDryRun)

        let backend = MemorySettingsBackend()
        backend.set(Data("not json".utf8), forKey: OnboardingProgressStore.defaultsKey)
        #expect(OnboardingProgressStore(backend: backend).current == OnboardingProgress())
    }

    @Test func progressRoundTripsAndErases() {
        let backend = MemorySettingsBackend()
        let store = OnboardingProgressStore(backend: backend)
        store.update { p in
            p.step = .tryIt
            p.connections[.local] = FakeConnector.chatGPT
            p.requested = [.microphone]
        }
        let again = OnboardingProgressStore(backend: backend).current
        #expect(again.step == .tryIt)
        #expect(again.connections[.chatGPT] == FakeConnector.chatGPT, "keyed by the connection's own kind")
        #expect(again.requested == [.microphone])
        store.erase()
        #expect(backend.data(forKey: OnboardingProgressStore.defaultsKey) == nil)
        #expect(OnboardingProgressStore(backend: backend).current == OnboardingProgress())
    }

    @Test func permissionButtonsFollowTheRules() {
        #expect(PermissionAction.for(.screenRecording, status: .granted, requestedBefore: false) == .none)
        #expect(PermissionAction.for(.screenRecording, status: .notGranted, requestedBefore: false) == .allow)
        #expect(PermissionAction.for(.screenRecording, status: .notGranted, requestedBefore: true) == .openSettings)
        #expect(PermissionAction.for(.accessibility, status: .notGranted, requestedBefore: false) == .openSettings)
        #expect(PermissionAction.for(.microphone, status: .notDetermined, requestedBefore: true) == .allow)
        #expect(PermissionAction.for(.microphone, status: .notGranted, requestedBefore: false) == .openSettings)
        #expect(PermissionKind.required == [.screenRecording, .accessibility, .inputMonitoring])
    }
}
