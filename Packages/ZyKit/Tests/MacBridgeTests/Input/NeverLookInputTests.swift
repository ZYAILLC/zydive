import Foundation
import TestSupport
import Testing

@testable import AppCore
@testable import MacBridge

/// Apps on the never-look list are never operated: the input backend
/// refuses every command aimed at them, in background and takeover mode,
/// and `open` of them, before any event goes out. Letting go of held keys
/// still works. All with fakes: nothing reaches the system.
@Suite struct NeverLookInputTests {
    static let vault = "com.example.vault"
    /// The fake target, as an app on the list.
    static let vaultTarget = TargetProcess(
        pid: InputTesting.fakeTarget.pid, startedAt: InputTesting.fakeTarget.startedAt, bundleID: vault)

    static let commands: [Command] = [
        .click(x: 100, y: 100, button: .left, count: 1),
        .double(x: 100, y: 100),
        .drag(x1: 100, y1: 100, x2: 300, y2: 300),
        .scroll(x: 100, y: 100, dx: 0, dy: 3),
        .move(x: 100, y: 100),
        .type("open sesame"),
        .press(keys: ["return"]),
        .press(keys: ["cmd", "c"]),
        .hold(key: "shift"),
        .holdMouse(.left),
        .pressElement(ElementRef(number: 1, table: "t1")),
        .focusElement(ElementRef(number: 1, table: "t1")),
        .typeElement(ElementRef(number: 1, table: "t1"), text: "secret"),
    ]

    @Test(arguments: commands)
    func backgroundCommandsAimedAtANeverLookAppAreRefused(_ command: Command) async {
        let (backend, poster) = InputTesting.backend(neverLook: InputTesting.noNeverLook([Self.vault]))
        let r = await InputTesting.run(backend, command, target: Self.vaultTarget)
        #expect(!r.ok && r.code == .denied, "\(command)")
        #expect(r.detail == MacInputBackend.neverLookDetail)
        #expect(poster.count == 0)
    }

    @Test(arguments: commands)
    func takeoverCommandsAimedAtANeverLookAppAreRefused(_ command: Command) async {
        let rig = TakeoverRig(neverLook: InputTesting.noNeverLook([Self.vault]))
        let r = await rig.run(command, target: Self.vaultTarget)
        #expect(!r.ok && r.code == .denied, "\(command)")
        #expect(rig.events.isEmpty)
        #expect(rig.front.activations.isEmpty, "nothing was brought forward")
    }

    /// A never-look process the registry holds is refused even when the
    /// target carries no bundle id (or another one).
    @Test func aProcessTheRegistryHoldsIsRefusedWhateverItsBundleID() async {
        let guardian = InputTesting.noNeverLook([], pids: [InputTesting.fakeTarget.pid])
        let (backend, poster) = InputTesting.backend(neverLook: guardian)
        let r = await InputTesting.run(backend, .type("hello"))
        #expect(r.code == .denied)
        let unnamed = TargetProcess(pid: InputTesting.fakeTarget.pid, startedAt: InputTesting.fakeTarget.startedAt, bundleID: nil)
        #expect(await InputTesting.run(backend, .press(keys: ["a"]), target: unnamed).code == .denied)
        #expect(poster.count == 0)
    }

    @Test func otherAppsAreOperatedAsBefore() async {
        let (backend, poster) = InputTesting.backend(neverLook: InputTesting.noNeverLook([Self.vault]))
        let r = await InputTesting.run(backend, .type("hello"))
        #expect(r.ok)
        #expect(poster.count > 0)
    }

    /// The user adds the app to the list while a key is held for it: no
    /// further command goes there, but letting go still does.
    @Test func lettingGoOfHeldKeysStillWorks() async {
        let guardian = InputTesting.noNeverLook()
        let (backend, poster) = InputTesting.backend(neverLook: guardian)
        #expect(await InputTesting.run(backend, .hold(key: "shift"), target: Self.vaultTarget).ok)
        guardian.setList(NeverLookList(bundleIDs: [Self.vault]))
        #expect(await InputTesting.run(backend, .press(keys: ["a"]), target: Self.vaultTarget).code == .denied)
        let before = poster.count
        let r = await InputTesting.run(backend, .releaseAll, target: Self.vaultTarget)
        #expect(r.ok)
        #expect(poster.log.dropFirst(before).contains { $0.event.kind == .keyUp })
    }

    /// `open` of the app, by name or bundle id, or of a file that opens in
    /// it, is refused before anything launches.
    @Test(arguments: ["Vault", "com.example.vault", "~/Documents/backup.vaultexport"])
    func openingANeverLookAppIsRefusedBeforeItLaunches(_ name: String) async {
        let opener = RecordingOpener(apps: [
            "Vault": Self.vault, "com.example.vault": Self.vault, "~/Documents/backup.vaultexport": Self.vault,
        ])
        let (backend, _) = InputTesting.backend(opener: opener, neverLook: InputTesting.noNeverLook([Self.vault]))
        let r = await InputTesting.run(backend, .open(name))
        #expect(r.code == .denied && r.detail == MacInputBackend.neverLookDetail)
        #expect(opener.calls.isEmpty, "nothing launched")
    }

    @Test func openingAnotherAppStillWorks() async {
        let opener = RecordingOpener(apps: ["Notes": "com.example.notes"])
        let (backend, _) = InputTesting.backend(opener: opener, neverLook: InputTesting.noNeverLook([Self.vault]))
        let r = await InputTesting.run(backend, .open("Notes"))
        #expect(r.ok && r.via == .launch)
        #expect(opener.calls.map(\.name) == ["Notes"])
    }

    /// The name could not be resolved beforehand but what opened is on the
    /// list: reported as refused, so nothing goes on to operate it.
    @Test func anAppThatTurnsOutToBeOnTheListAfterOpeningIsReportedRefused() async {
        let (backend, _) = InputTesting.backend(
            opener: SurpriseOpener(opens: Self.vault), neverLook: InputTesting.noNeverLook([Self.vault]))
        let r = await InputTesting.run(backend, .open("my passwords"))
        #expect(r.code == .denied)
    }

    /// The command runner hands the refusal on as it came: the task loop
    /// tells the model the line was refused by a safety rule.
    @Test func theRunnerReportsTheRefusal() async {
        let clock = ManualClock()
        let (backend, poster) = InputTesting.backend(clock: clock, neverLook: InputTesting.noNeverLook([Self.vault]))
        let runner = CommandRunner(gate: SafetyGate(judge: nil, clock: clock), input: backend, userGate: AllowingUsers(), clock: clock)
        let line = CommandParser.parse(#"type "hello""#, width: 1000, height: 1000)!.parsed!
        let report = await runner.run(
            line, context: RunContext(mode: .background, target: Self.vaultTarget, frame: InputTesting.frame()))
        #expect(report.sent)
        #expect(report.result.code == .denied)
        #expect(report.result.detail?.contains("never-look") == true)
        #expect(poster.count == 0)
    }
}

/// Opens an app it could not name beforehand.
struct SurpriseOpener: AppOpening {
    let opens: String
    func open(_ name: String, activate: Bool) async -> OpenOutcome { .opened(bundleID: opens) }
    func bundleID(for name: String) async -> String? { nil }
}

/// Allows every confirmation; answers no questions.
struct AllowingUsers: UserGate {
    func confirm(_ request: ConfirmRequest) async -> ConfirmAnswer { .allow }
    func choose(_ request: QuestionRequest) async -> String? { nil }
}
