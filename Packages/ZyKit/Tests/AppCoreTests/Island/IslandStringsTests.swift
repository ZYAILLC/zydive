import AppCore
import Foundation
import Testing

/// Keys that code in this package hands to the island (confirmations, step
/// titles, pause reasons, announcements) must exist in the island's string
/// table in English and Chinese, with as many placeholders as the code
/// fills in. The app's own `scripts/check_strings.py` cannot see these: the
/// keys are built here, not written in the app's sources.
@Suite struct IslandStringsTests {
    static let table: [String: [String: String]] = {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "App/Resources/Strings/Island.xcstrings")
        guard let data = try? Data(contentsOf: url),
            let doc = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = doc["strings"] as? [String: Any]
        else { return [:] }
        var out: [String: [String: String]] = [:]
        for (key, entry) in strings {
            let locs = (entry as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            for (lang, loc) in locs {
                let unit = (loc as? [String: Any])?["stringUnit"] as? [String: Any]
                if let value = unit?["value"] as? String { out[key, default: [:]][lang] = value }
            }
        }
        return out
    }()

    /// Number of distinct argument positions (%@, %1$@, %lld ...).
    static func placeholders(_ s: String) -> Int {
        let re = /%(?:(\d+)\$)?[-+ 0#]*\d*(?:\.\d+)?(?:ll|l|q|z|t|j|h|hh)?([@dDiuUxXoOfeEgGcCsSpaA%])/
        var positions = Set<Int>()
        var next = 0
        for m in s.matches(of: re) where m.output.2 != "%" {
            if let n = m.output.1.flatMap({ Int($0) }) {
                positions.insert(n)
            } else {
                next += 1
                positions.insert(next)
            }
        }
        return positions.count
    }

    func check(_ key: String, args: Int) {
        guard let texts = Self.table[key] else {
            Issue.record("\(key) is missing from Island.xcstrings")
            return
        }
        for lang in ["en", "zh-Hans"] {
            guard let text = texts[lang], !text.isEmpty else {
                Issue.record("\(key) has no \(lang) text")
                continue
            }
            #expect(Self.placeholders(text) == args, "\(key) [\(lang)]: \(text)")
        }
    }

    @Test func tableIsReadable() { #expect(Self.table.count > 100) }

    @Test func confirmationKeys() {
        for (key, args) in ConfirmBuilder.allKeys { check(key, args: args) }
    }

    @Test func stepTitleKeys() {
        for (key, args) in StepPhrase.allKeys { check(key, args: args) }
    }

    @Test func pauseAndAnnouncementKeys() {
        for p in CapturePause.allCases { check(IslandPresenter.captureKey(p), args: 0) }
        for r in [PauseReason.userTookOver, .confirmUnanswered, .captureHeld, .secureInput] {
            check(IslandPresenter.pauseKey(r), args: 0)
        }
        for key in [
            "island.announce.done", "island.announce.stopped", "island.failed.title", "island.unverified.title",
            "island.listening.title", "island.acting.title", "island.dryRun.title", "island.live.title",
        ] {
            check(key, args: 0)
        }
        check("island.announce.question", args: 1)
    }

    /// Every failure code has its own sentence.
    @Test func failureKeys() {
        for code in FailureCode.allCases { check("island.failure.\(code.rawValue)", args: 0) }
    }
}
