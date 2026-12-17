import Foundation
import Testing
import TestSupport

@testable import AppCore

/// A mail window as the prompts see it: a 1280x800 screenshot of Mail with
/// a recipient field, a subject field and a Send button.
enum PromptSamples {
    static let w = 1280, h = 800

    static let to = UIElementInfo(
        id: 1, role: "AXTextField", title: "To", value: "Lin Yue", rect: PixelRect(x: 100, y: 80, width: 400, height: 24))
    static let subject = UIElementInfo(
        id: 2, role: "AXTextField", title: "Subject", value: "Friday", rect: PixelRect(x: 100, y: 110, width: 400, height: 24))
    static let send = UIElementInfo(
        id: 3, role: "AXButton", title: "Send", rect: PixelRect(x: 520, y: 40, width: 60, height: 28))
    static let window = UIElementInfo(
        id: 4, role: "AXGroup", label: "Message", rect: PixelRect(x: 0, y: 0, width: 1280, height: 800))

    static var table: ElementTable {
        ElementTable(
            id: "t1", frameSeq: 7, items: [1: to, 2: subject, 3: send, 4: window], truncated: false, width: w, height: h)
    }

    static var frame: Frame {
        let display = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1280, heightPt: 800, scale: 2)
        return Frame(
            seq: 7, jpeg: Data(), width: w, height: h, capturedAt: 12.5,
            mapping: Mapping(shotW: w, shotH: h, display: display), changed: nil, windowCount: 1,
            frontApp: AppRef(name: "Mail", bundleID: "com.apple.mail", pid: 501))
    }

    /// A context with every section filled in.
    static var fullContext: PlanContext {
        PlanContext(
            task: "Reply to Lin Yue that Friday works",
            followUps: ["and say thanks"],
            preferences: UserPreferences(
                customInstructions: "Keep replies short.\nSign as Sam.",
                memory: ["Lin Yue is a colleague"],
                appNotes: FrontAppNotes(app: "Mail", notes: ["Never send without asking"])),
            steps: [PlanStep("Open the reply", done: true), PlanStep("Write the answer")],
            notes: ["The thread is from Tuesday"],
            screenWidth: w, screenHeight: h,
            pointer: (x: 640, y: 400),
            frontApp: "Mail",
            elements: table,
            heldKeys: [],
            executed: [ExecutedCommand("press cmd+r", ok: true), ExecutedCommand("press #9", ok: false, detail: "stale_target")],
            feedback: ["line 2 refused: #9 is not in this turn's list"],
            mode: .takeover, turn: 3, maxTurns: 30)
    }
}

/// Compares rendered prompt text with a file in `Tests/fixtures/prompts`.
///
/// Run with `ZY_UPDATE_SNAPSHOTS=1` to write the files from the current
/// output instead (then read the diff before committing it).
enum Snapshot {
    static func check(_ text: String, _ name: String, filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation) throws {
        if ProcessInfo.processInfo.environment["ZY_UPDATE_SNAPSHOTS"] == "1" {
            let dir = URL(fileURLWithPath: filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "fixtures/prompts", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try text.write(to: dir.appending(path: "\(name).txt"), atomically: true, encoding: .utf8)
            return
        }
        let expected = try String(contentsOf: Fixtures.url("prompts/\(name).txt", in: .module), encoding: .utf8)
        if text != expected {
            let a = text.components(separatedBy: "\n")
            let b = expected.components(separatedBy: "\n")
            let i = (0..<min(a.count, b.count)).first { a[$0] != b[$0] } ?? min(a.count, b.count)
            let got = i < a.count ? a[i] : "<end>"
            let want = i < b.count ? b[i] : "<end>"
            Issue.record("snapshot \(name) differs at line \(i + 1):\n got: \(got)\nwant: \(want)", sourceLocation: sourceLocation)
        }
    }
}
