import AppCore
import AppKit
import SwiftUI

/// Renders every onboarding step (and its panels) to PNG files without
/// showing a window, capturing the screen or contacting any service: the
/// model runs on stand-in services and each scene is drawn into an
/// off-screen bitmap. Used by `scripts/onboarding-shots.sh`:
///
///     ZyDive --onboarding-shots OUTPUT_DIR SAMPLES_JSON
///
/// SAMPLES_JSON holds the example data (model names, an app name) per
/// language. Writes one PNG per scene, language and appearance, plus
/// `accessibility.json` (every control's role and label per shot).
@MainActor
enum OnboardingShots {
    struct Samples: Decodable {
        let chatGPTModel: String
        let keyVendor: String
        let keyModels: [String]
        let localModels: [String]
        let sharedApp: String
    }

    struct Scene {
        let name: String
        let setup: @MainActor (OnboardingModel, ShotServices) async -> Void
    }

    static func run(arguments: [String]) -> Int32 {
        guard let i = arguments.firstIndex(of: "--onboarding-shots"), i + 2 < arguments.count else {
            FileHandle.standardError.write(Data("usage: \(Brand.appName) --onboarding-shots OUTPUT_DIR SAMPLES_JSON\n".utf8))
            return 2
        }
        let out = URL(filePath: arguments[i + 1], directoryHint: .isDirectory)
        do {
            let all = try JSONDecoder().decode(
                [String: Samples].self, from: Data(contentsOf: URL(filePath: arguments[i + 2])))
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            var report: [[String: Any]] = []
            for language in AppLanguage.allCases {
                let code = language == .english ? "en" : "zh-Hans"
                guard let samples = all[code] else { continue }
                let suite = "\(Brand.slug)-onboarding-shots-\(code)"
                let defaults = UserDefaults(suiteName: suite) ?? .standard
                let l10n = L10n(defaults: defaults)
                l10n.setLanguage(language)
                for scene in scenes {
                    for dark in [false, true] {
                        let file = "\(scene.name)-\(code)-\(dark ? "dark" : "light").png"
                        let elements = try render(
                            scene, samples: samples, l10n: l10n, dark: dark, to: out.appending(path: file))
                        report.append(["shot": file, "elements": elements])
                    }
                }
                defaults.removePersistentDomain(forName: suite)
            }
            let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: out.appending(path: "accessibility.json"))
            print("wrote \(report.count) shots to \(out.path)")
            return 0
        } catch {
            FileHandle.standardError.write(Data("onboarding shots failed: \(error)\n".utf8))
            return 1
        }
    }

    static let scenes: [Scene] = [
        Scene(name: "1-choose") { m, _ in m.select(.chatGPT) },
        Scene(name: "1-choose-waiting") { m, s in
            s.holdSignIn = true
            m.connectChatGPT()
            await settleShots()
        },
        Scene(name: "1-choose-plan-usage-off") { m, s in
            s.signInFailure = .planUsageNotEnabled
            m.connectChatGPT()
            await settleShots()
        },
        Scene(name: "1-choose-connected") { m, _ in
            m.connectChatGPT()
            await settleShots()
        },
        Scene(name: "1-key-panel") { m, _ in
            m.openKeyForm()
            m.keyDraft = String(repeating: "x", count: 24)
            await m.checkKey()
        },
        Scene(name: "1-local-panel-not-running") { m, s in
            s.localFailure = .notRunning
            m.openLocalForm()
            await m.findLocalModels()
        },
        Scene(name: "1-antigravity") { m, _ in m.select(.antigravity) },
        Scene(name: "2-sent") { m, _ in
            m.connectChatGPT()
            await settleShots()
            m.continueTapped()
        },
        Scene(name: "2-sent-local-one-app") { m, s in
            m.openLocalForm()
            await m.findLocalModels()
            m.useLocalModel()
            m.continueTapped()
            m.setShareScope(.app(bundleID: s.samples.sharedAppID))
        },
        Scene(name: "3-permissions") { m, s in
            s.statuses[.screenRecording] = .granted
            await toPermissions(m)
        },
        Scene(name: "3-permissions-later") { m, s in
            await toPermissions(m)
            await m.tapPermission(.screenRecording)
            m.setUpLater()
            s.statuses[.accessibility] = .granted
            m.start(at: .permissions)
        },
        Scene(name: "4-try") { m, s in
            s.grantAll()
            await toPermissions(m)
            m.continueTapped()
        },
    ]

    static func toPermissions(_ m: OnboardingModel) async {
        m.connectChatGPT()
        await settleShots()
        m.continueTapped()
        m.continueTapped()
    }

    /// Draws one scene: the window with its buttons, on a plain backdrop.
    static func render(_ scene: Scene, samples: Samples, l10n: L10n, dark: Bool, to url: URL) throws -> [[String: String]] {
        let backend = MemorySettingsBackend()
        let settings = SettingsStore(backend: backend)
        let store = OnboardingProgressStore(backend: backend)
        let services = ShotServices(samples: ShotSamples(samples))
        let model = OnboardingModel(
            settings: settings, store: store, connector: services, access: services, clock: ManualShotClock(),
            listApps: { [ShareableApp(bundleID: ShotSamples.appID, name: samples.sharedApp)] })
        model.start()
        let done = AsyncFlag()
        Task { @MainActor in
            await scene.setup(model, services)
            done.set()
        }
        let deadline = Date().addingTimeInterval(5)
        while !done.value, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

        let margin: CGFloat = 40
        let size = CGSize(
            width: ZyMetrics.onboardingSize.width + 2 * margin, height: ZyMetrics.onboardingSize.height + 2 * margin)
        let shape = RoundedRectangle(cornerRadius: ZyMetrics.windowCornerRadius, style: .continuous)
        let sceneView = ZStack {
            RGB(0x133954).color
            OnboardingRootView(model: model, l10n: l10n, drawsWindowButtons: true)
                .clipShape(shape)
                .background(shape.fill(SurfaceColors.background).shadow(color: OnboardingInk.shadow, radius: 30, y: 24))
        }
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, dark ? .dark : .light)

        let host = NSHostingView(rootView: sceneView)
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // Never shown: the window only gives the view a backing store.
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)
        else { throw CocoaError(.fileWriteUnknown) }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
        let elements = IslandShots.accessibility(of: host)
        window.contentView = nil
        model.windowClosed()
        services.release()
        return elements
    }
}

@MainActor
private func settleShots() async {
    for _ in 0..<50 { await Task.yield() }
}

@MainActor
private final class AsyncFlag {
    var value = false
    func set() { value = true }
}

/// A clock that never moves: the shots need no polling.
private final class ManualShotClock: SessionClock {
    func now() -> Double { 0 }
    func sleep(seconds: Double) async throws {
        try await Task.sleep(for: .seconds(3600))
    }
}

struct ShotSamples {
    static let appID = "app.sample.shared"
    let chatGPTModel: String
    let keyVendor: String
    let keyModels: [String]
    let localModels: [String]
    var sharedAppID: String { Self.appID }

    init(_ s: OnboardingShots.Samples) {
        chatGPTModel = s.chatGPTModel
        keyVendor = s.keyVendor
        keyModels = s.keyModels
        localModels = s.localModels
    }
}

/// Stand-in services for the shots: fixed answers, no network, no keychain,
/// no system request.
@MainActor
final class ShotServices: OnboardingConnecting, PermissionAccess {
    let samples: ShotSamples
    var holdSignIn = false
    var signInFailure: ConnectFailure?
    var localFailure: ConnectFailure?
    var statuses: [PermissionKind: PermissionStatus] = [
        .screenRecording: .notGranted, .accessibility: .notGranted, .inputMonitoring: .notGranted,
        .microphone: .notDetermined,
    ]
    private var pending: CheckedContinuation<ConnectedAI, any Error>?

    init(samples: ShotSamples) { self.samples = samples }

    func release() {
        pending?.resume(throwing: ConnectFailure.cancelled)
        pending = nil
    }

    func grantAll() { for k in PermissionKind.allCases { statuses[k] = .granted } }

    func signInWithChatGPT(enablePlanUsage: Bool) async throws -> ConnectedAI {
        if holdSignIn { return try await withCheckedThrowingContinuation { pending = $0 } }
        if let signInFailure { throw signInFailure }
        return ConnectedAI(
            kind: .chatGPT, model: ModelChoice(vendor: "chatgpt", model: samples.chatGPTModel),
            recipient: RecipientName(en: "OpenAI", zhHans: "OpenAI"), onThisMac: false, taskConsents: [])
    }

    func cancelSignIn() { release() }

    func keyVendors() -> [KeyVendor] {
        [KeyVendor(id: "openai", name: RecipientName(en: samples.keyVendor, zhHans: samples.keyVendor), region: nil, docsURL: nil)]
    }

    func checkKey(_ key: String, vendor: String) async throws -> [String] { samples.keyModels }

    func saveKey(_ key: String, vendor: String, model: String) throws -> ConnectedAI { throw ConnectFailure.other }

    func localServers() -> [LocalServer] {
        [
            LocalServer(id: "ollama", name: RecipientName(en: "Ollama", zhHans: "Ollama")),
            LocalServer(id: "lmstudio", name: RecipientName(en: "LM Studio", zhHans: "LM Studio")),
        ]
    }

    func localModels(server: String) async throws -> [String] {
        if let localFailure { throw localFailure }
        return samples.localModels
    }

    func useLocal(server: String, model: String) -> ConnectedAI {
        ConnectedAI(
            kind: .local, model: ModelChoice(vendor: server, model: model),
            recipient: RecipientName(en: "Ollama", zhHans: "Ollama"), onThisMac: true, taskConsents: [])
    }

    func agyInstalled() -> Bool { false }

    func status(_ kind: PermissionKind) -> PermissionStatus { statuses[kind] ?? .notGranted }
    func request(_ kind: PermissionKind) async {}
    func openSettings(_ kind: PermissionKind) {}
}
