@testable import AppCore
import Foundation
import Testing

/// Keys built in this package for the settings window (shortcut conflicts,
/// shortcut notices, key names, the "Ask me first" notice) exist in the
/// settings string table in English and Chinese, with the placeholders the
/// code fills in. The app's string check cannot see keys built here.
@Suite struct SettingsStringsTests {
    static let table: [String: [String: [String]]] = {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "App/Resources/Strings/Settings.xcstrings")
        guard let data = try? Data(contentsOf: url),
            let doc = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = doc["strings"] as? [String: Any]
        else { return [:] }
        var out: [String: [String: [String]]] = [:]
        for (key, entry) in strings {
            let locs = (entry as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            for (lang, loc) in locs {
                var values: [String] = []
                if let v = ((loc as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String { values.append(v) }
                let plural = (((loc as? [String: Any])?["variations"] as? [String: Any])?["plural"] as? [String: Any]) ?? [:]
                for case let variant as [String: Any] in plural.values {
                    if let v = (variant["stringUnit"] as? [String: Any])?["value"] as? String { values.append(v) }
                }
                out[key, default: [:]][lang] = values
            }
        }
        return out
    }()

    static func placeholders(_ s: String) -> Int {
        let re = /%(?:(\d+)\$)?[-+ 0#]*\d*(?:\.\d+)?(?:ll|l|q|z|t|j|h|hh)?([@dDiuUxXoOfeEgGcCsSpaA%])/
        var positions = Set<Int>()
        var next = 0
        for m in s.matches(of: re) where m.output.2 != "%" {
            if let n = m.output.1.flatMap({ Int($0) }) { positions.insert(n) } else {
                next += 1
                positions.insert(next)
            }
        }
        return positions.count
    }

    func check(_ key: String, args: Int) {
        guard let texts = Self.table[key] else {
            Issue.record("\(key) is missing from Settings.xcstrings")
            return
        }
        for lang in ["en", "zh-Hans"] {
            guard let values = texts[lang], !values.isEmpty, values.allSatisfy({ !$0.isEmpty }) else {
                Issue.record("\(key) has no \(lang) text")
                continue
            }
            for v in values { #expect(Self.placeholders(v) == args, "\(key) [\(lang)]: \(v)") }
        }
    }

    @Test func everyShortcutConflictHasItsText() {
        var reasons: [ShortcutConflict.Reason] = [.escapeIsReserved, .needsModifier]
        reasons += ShortcutAction.allCases.map { .usedByThisApp($0) }
        reasons += ShortcutConflict.SystemUse.allCases.map { .system($0) }
        for r in reasons { check(ShortcutConflict(reason: r, blocking: true).l10nKey, args: 0) }
    }

    @Test func everyShortcutNoticeHasItsText() {
        let s = Shortcut.defaultOpenBox
        check(ShortcutNotice.talkMoved(from: .defaultTalk, to: SystemShortcuts.fallbackTalk).l10nKey, args: 2)
        for a in ShortcutAction.allCases {
            check(ShortcutNotice.taken(a, s).l10nKey, args: 1)
            check(ShortcutNotice.failed(a, s).l10nKey, args: 1)
        }
    }

    @Test func everyNamedKeyHasItsName() {
        for code: UInt16 in [49, 36, 48, 51, 53, 117, 115, 119, 116, 121, 123, 124, 125, 126] {
            guard let key = ShortcutKeyName(keyCode: code).l10nKey else {
                Issue.record("key \(code) has no name")
                continue
            }
            check(key, args: 0)
        }
    }

    @Test func theAskMeFirstNoticeHasItsText() {
        for line in AskMeFirst.offNotice { check(line.key, args: line.args.count) }
    }
}
