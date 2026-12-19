import AppCore
import AppKit
import MacBridge
import SwiftUI

/// Renders every island state to PNG files without showing a window or
/// capturing the screen: each scene is drawn into an off-screen bitmap.
/// Used by `scripts/shots.sh`:
///
///     ZyDive --island-shots OUTPUT_DIR SAMPLES_JSON
///
/// SAMPLES_JSON holds the example content (task, steps, names) per
/// language, so no sample text lives in the app. Writes one PNG per state,
/// language and screen style, plus `accessibility.json`: every control's
/// role and label per shot, for checking that each button has a name.
@MainActor
enum IslandShots {
    struct Samples: Decodable {
        let task: String
        let transcript: String
        let model: String
        let app: String
        let element: String
        let preview: String
        let steps: [String]
        let dryRunSteps: [String]
        let question: String
        let options: [String]
        let summary: String
        let answer: String
        let said: String
        let guideSaid: String
        let guideSteps: [String]
        let liveRecipient: String
    }

    struct Shot {
        let name: String
        let notch: Bool
        var contrast = false
        let setup: (AppModel, Samples) -> Void
    }

    static func run(arguments: [String]) -> Int32 {
        guard let i = arguments.firstIndex(of: "--island-shots"), i + 2 < arguments.count else {
            FileHandle.standardError.write(Data("usage: \(Brand.appName) --island-shots OUTPUT_DIR SAMPLES_JSON\n".utf8))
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
                let suite = "\(Brand.slug)-island-shots-\(code)"
                let defaults = UserDefaults(suiteName: suite) ?? .standard
                let l10n = L10n(defaults: defaults)
                l10n.setLanguage(language)
                for shot in shots {
                    let file = "\(shot.name)-\(code).png"
                    let elements = try render(shot, samples: samples, l10n: l10n, to: out.appending(path: file))
                    report.append(["shot": file, "elements": elements])
                }
                defaults.removePersistentDomain(forName: suite)
            }
            let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: out.appending(path: "accessibility.json"))
            print("wrote \(report.count) shots to \(out.path)")
            return 0
        } catch {
            FileHandle.standardError.write(Data("island shots failed: \(error)\n".utf8))
            return 1
        }
    }

    static let now = 100.0

    static func confirm(_ s: Samples) -> ConfirmRequest {
        ConfirmRequest(
            kind: .send, reason: .riskyName(.send),
            title: LocalizedText("island.confirm.send.title", [s.element, s.app]),
            consequence: LocalizedText("island.confirm.send.consequence"),
            allowLabel: LocalizedText("island.confirm.send.allow"),
            refuseLabel: LocalizedText("island.confirm.send.refuse"), target: s.element, appName: s.app,
            preview: s.preview, deadline: now + 21, timeout: 30)
    }

    static func steps(_ lines: [String], current: Int, confirming: Bool = false) -> [EngineEvent] {
        lines.enumerated().map { i, line in
            let status: StepUpdate.Status =
                i < current ? .done : i == current ? (confirming ? .confirming : .active) : .pending
            return .step(StepUpdate(id: i + 1, text: line, status: status, durationMs: i < current ? 800 + i * 1300 : nil))
        }
    }

    /// A guide's steps in the model's words, `current` the one the user is on.
    static func guideSteps(_ titles: [String], current: Int) -> [EngineEvent] {
        titles.enumerated().map { i, title in
            let status: StepUpdate.Status = i < current ? .done : i == current ? .active : .pending
            return .step(StepUpdate(id: i + 1, text: title, status: status))
        }
    }

    static let shots: [Shot] = [
        Shot(name: "idle", notch: true) { _, _ in },
        Shot(name: "idle-capsule", notch: false) { _, _ in },
        Shot(name: "input", notch: true) { m, s in
            m.modelName = s.model
            m.onTalk = {}
            m.openTextBox()
        },
        Shot(name: "listening", notch: true) { m, s in
            m.onTalk = {}
            m.replay([.state(.listening), .heard(s.transcript, final: false)], task: nil, at: now)
        },
        Shot(name: "listening-tap", notch: true) { m, s in
            m.onTalk = {}
            m.listeningUntilPressed = true
            m.replay([.state(.listening), .heard(s.transcript, final: false)], task: nil, at: now)
        },
        Shot(name: "acting", notch: true) { m, s in
            m.replay([.state(.working)] + steps(s.steps, current: 1), task: s.task, at: now)
        },
        Shot(name: "collapsed", notch: true) { m, s in
            m.replay([.state(.working)] + steps(s.steps, current: 1), task: s.task, at: now)
            m.mutateForRendering { p in
                p.tick(at: now)
                p.tick(at: now + 4)
            }
        },
        Shot(name: "collapsed-capsule", notch: false) { m, s in
            m.replay([.state(.working)] + steps(s.steps, current: 1), task: s.task, at: now)
            m.mutateForRendering { p in
                p.tick(at: now)
                p.tick(at: now + 4)
            }
        },
        Shot(name: "confirm", notch: true) { m, s in
            m.replay(
                [.state(.working)] + steps(s.steps, current: 2, confirming: true) + [.confirm(confirm(s))], task: s.task,
                at: now)
        },
        Shot(name: "confirm-contrast", notch: true, contrast: true) { m, s in
            m.replay(
                [.state(.working)] + steps(s.steps, current: 2, confirming: true) + [.confirm(confirm(s))], task: s.task,
                at: now)
        },
        Shot(name: "question", notch: true) { m, s in
            m.replay(
                [.state(.working), .question(QuestionRequest(question: s.question, options: s.options))], task: s.task,
                at: now)
        },
        Shot(name: "takeover", notch: true) { m, s in
            m.replay([.state(.working)] + steps(s.steps, current: 2) + [.paused(.userTookOver)], task: s.task, at: now)
        },
        Shot(name: "done", notch: true) { m, s in
            m.replay(
                [.state(.working)] + steps(s.steps, current: 4)
                    + [.finished(TaskOutcome(state: .done, summary: s.summary, failure: nil))],
                task: s.task, at: now)
        },
        Shot(name: "done-answer", notch: true) { m, s in
            m.replay(
                [.state(.working), .answer(AnswerCard(title: s.summary, body: s.answer)),
                 .finished(TaskOutcome(state: .done, summary: s.summary, failure: nil))],
                task: s.task, at: now)
        },
        Shot(name: "unverified", notch: true) { m, s in
            m.replay(
                [.state(.working), .finished(TaskOutcome(state: .unverified, summary: nil, failure: nil))], task: s.task,
                at: now)
        },
        Shot(name: "failed", notch: true) { m, s in
            m.replay(
                [.state(.working), .finished(TaskOutcome(state: .failed, summary: nil, failure: .notFound))], task: s.task,
                at: now)
        },
        Shot(name: "failed-signin", notch: true) { m, s in
            m.vendorName = { $0 == "chatgpt" ? "ChatGPT" : $0 }
            m.replay(
                [.state(.working), .notice(.modelFailed(vendor: "chatgpt", .fatal)),
                 .finished(TaskOutcome(state: .failed, summary: nil, failure: nil, reason: .modelFailed))], task: s.task,
                at: now)
        },
        Shot(name: "dry-run", notch: true) { m, s in
            m.replay(
                [.state(.working),
                 .step(StepUpdate(id: 1, text: s.dryRunSteps[0], status: .pending)),
                 .step(StepUpdate(id: 2, text: s.dryRunSteps[1], status: .confirming))],
                task: s.task, mode: .dryRun, at: now)
        },
        Shot(name: "dry-run-ready", notch: true) { m, s in
            m.replay(
                [.state(.working),
                 .step(StepUpdate(id: 1, text: s.dryRunSteps[0], status: .pending)),
                 .step(StepUpdate(id: 2, text: s.dryRunSteps[1], status: .confirming)),
                 .finished(TaskOutcome(state: .done, summary: nil, failure: nil))],
                task: s.task, mode: .dryRun, at: now)
        },
        Shot(name: "guide", notch: true) { m, s in
            m.replay([.state(.working)] + guideSteps(s.guideSteps, current: 1), task: s.task, mode: .guide, at: now)
        },
        Shot(name: "guide-said", notch: true) { m, s in
            m.replay(
                [.state(.working)] + guideSteps(s.guideSteps, current: 0) + [.say(s.guideSaid)], task: s.task, mode: .guide,
                at: now)
        },
        Shot(name: "guide-capsule", notch: false) { m, s in
            m.replay([.state(.working)] + guideSteps(s.guideSteps, current: 1), task: s.task, mode: .guide, at: now)
        },
        Shot(name: "live-offer", notch: true) { m, s in
            m.mutateForRendering { p in _ = p.offerLive(recipient: s.liveRecipient, needsConsent: true) }
        },
        Shot(name: "live-offer-again", notch: true) { m, s in
            m.mutateForRendering { p in _ = p.offerLive(recipient: s.liveRecipient, needsConsent: false) }
        },
        Shot(name: "live-connecting", notch: true) { m, s in
            m.mutateForRendering { p in p.beginLive(recipient: s.liveRecipient, at: now - 1) }
        },
        Shot(name: "live", notch: true) { m, s in
            m.mutateForRendering { p in
                p.beginLive(recipient: s.liveRecipient, at: now - 43)
                p.applyLive(.connected, at: now - 42)
                p.applyLive(.modelSaid(s.said), at: now)
                p.applyLive(.modelVoice(seconds: 3600), at: now)
            }
        },
        Shot(name: "live-listening", notch: true) { m, s in
            m.mutateForRendering { p in
                p.beginLive(recipient: s.liveRecipient, at: now - 43)
                p.applyLive(.connected, at: now - 42)
                p.applyLive(.modelSaid(s.said), at: now)
                p.applyLive(.engine(.step(StepUpdate(id: 1, text: "press #7", status: .done, durationMs: 300))), at: now)
            }
        },
        Shot(name: "live-you", notch: true) { m, s in
            m.mutateForRendering { p in
                p.beginLive(recipient: s.liveRecipient, at: now - 43)
                p.applyLive(.connected, at: now - 42)
                p.applyLive(.userSpeaking(true), at: now)
                p.applyLive(.userSaid(s.transcript, final: false), at: now)
            }
        },
        Shot(name: "live-capsule", notch: false) { m, s in
            m.mutateForRendering { p in
                p.beginLive(recipient: s.liveRecipient, at: now - 43)
                p.applyLive(.connected, at: now - 42)
                p.applyLive(.modelSaid(s.said), at: now)
            }
        },
        Shot(name: "live-reconnecting", notch: true) { m, s in
            m.mutateForRendering { p in
                p.beginLive(recipient: s.liveRecipient, at: now - 43)
                p.applyLive(.connected, at: now - 42)
                p.applyLive(.reconnecting(attempt: 1), at: now)
            }
        },
        Shot(name: "live-confirm", notch: true) { m, s in
            m.mutateForRendering { p in
                p.beginLive(recipient: s.liveRecipient, at: now - 43)
                p.applyLive(.connected, at: now - 42)
                p.applyLive(.engine(.confirm(confirm(s))), at: now)
            }
        },
        Shot(name: "live-ended", notch: true) { m, s in
            m.mutateForRendering { p in
                p.beginLive(recipient: s.liveRecipient, at: now - 43)
                p.applyLive(.connected, at: now - 42)
                p.applyLive(.ended(.lost), at: now)
            }
        },
        Shot(name: "live-unavailable", notch: true) { m, _ in
            m.mutateForRendering { p in p.liveUnavailable(recipient: "", .unavailable) }
        },
        Shot(name: "capture-paused", notch: true) { m, s in
            m.replay([.state(.working)] + steps(s.steps, current: 1) + [.notice(.captureHeld(.cannotMask))], task: s.task, at: now)
        },
        Shot(name: "capture-paused-permission", notch: true) { m, s in
            m.replay(
                [.state(.working)] + steps(s.steps, current: 1) + [.notice(.captureHeld(.permissionMissing))], task: s.task,
                at: now)
        },
    ]

    /// Draws one scene off screen: the island over a plain desktop colour,
    /// cropped below the island.
    static func render(_ shot: Shot, samples: Samples, l10n: L10n, to url: URL) throws -> [[String: String]] {
        let metrics: ScreenMetrics = shot.notch ? .notchedLaptop : .external
        let layout = IslandPlacement.layout(for: metrics)
        let model = AppModel(l10n: l10n)
        model.frozenNow = now
        model.increaseContrast = shot.contrast
        shot.setup(model, samples)
        let stage = IslandStage(layout: layout)
        let width = min(layout.panelSize.width, 640)
        let size = CGSize(width: width, height: layout.panelSize.height)
        let scene = ZStack(alignment: .top) {
            VStack(spacing: 0) {
                RGB(0x174260).color
                RGB(0x102F47).color
            }
            if !layout.isNotch {
                // The menu bar strip above the capsule.
                RGB(0x06121E).color.opacity(0.55).frame(height: metrics.menuBarHeight)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            IslandRootView(model: model, stage: stage)
                .frame(width: layout.panelSize.width)
        }
        .frame(width: size.width, height: size.height)
        .clipped()

        let host = NSHostingView(rootView: scene)
        host.frame = CGRect(origin: .zero, size: size)
        // Never shown: the window only gives the view a backing store.
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()

        let island = stage.islandRect
        let cropHeight = island.isNull ? 120 : min(size.height, ceil(island.maxY + 36))
        let scale: CGFloat = 2
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)
        else { throw CocoaError(.fileWriteUnknown) }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let full = rep.cgImage,
            let cropped = full.cropping(
                to: CGRect(x: 0, y: 0, width: Int(size.width * scale), height: Int(cropHeight * scale)))
        else { throw CocoaError(.fileWriteUnknown) }
        let out = NSBitmapImageRep(cgImage: cropped)
        guard let png = out.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
        let elements = accessibility(of: host)
        window.contentView = nil
        return elements
    }

    /// Role and label of every accessibility element under `root`.
    static func accessibility(of root: NSView) -> [[String: String]] {
        var out: [[String: String]] = []
        func walk(_ element: Any, depth: Int) {
            guard depth < 40, let e = element as? NSAccessibilityProtocol else { return }
            let roleGetter: (() -> NSAccessibility.Role?)? = e.accessibilityRole
            let labelGetter: (() -> String?)? = e.accessibilityLabel
            let roleValue = roleGetter?() ?? nil
            let labelValue = labelGetter?() ?? nil
            let role = roleValue?.rawValue ?? ""
            let label = labelValue ?? ""
            if !role.isEmpty, role != NSAccessibility.Role.group.rawValue || !label.isEmpty {
                out.append(["role": role, "label": label])
            }
            let childrenGetter: (() -> [Any]?)? = e.accessibilityChildren
            let children = childrenGetter?() ?? nil
            for k in children ?? [] { walk(k, depth: depth + 1) }
        }
        walk(root, depth: 0)
        return out
    }
}
