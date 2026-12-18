import AppCore
import Foundation
import Observation
import TestSupport
import Testing

/// Interface language choice: English first, immediate switching, and the
/// app's own `AppleLanguages` kept in step. Every test uses its own defaults
/// domain, never the app's or the user's real preferences.
@MainActor @Suite struct LanguagePreferenceTests {
    let suiteName = "zy-test-language-\(UUID().uuidString)"

    func freshDefaults() throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    func ownDomain() -> [String: Any] {
        UserDefaults.standard.persistentDomain(forName: suiteName) ?? [:]
    }

    func cleanUp() { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

    func bundle() throws -> Bundle {
        try #require(Bundle(url: try Fixtures.url("l10n", in: .module)))
    }

    @Test func firstLaunchOnAChineseSystemShowsEnglish() throws {
        defer { cleanUp() }
        let defaults = try freshDefaults()
        // What a Chinese system hands the app before it has preferences of its own.
        defaults.register(defaults: [
            LanguagePreference.systemLanguagesKey: ["zh-Hans-CN", "en-CN"],
            "AppleLocale": "zh_CN",
        ])

        let preference = LanguagePreference(defaults: defaults, bundle: try bundle())

        #expect(preference.isFirstLaunch)
        #expect(preference.language == .english)
        #expect(preference.locale.identifier == "en")
        #expect(preference.text("demo.greeting", table: "Demo", arguments: ["Ada"]) == "Hello, Ada")
        // The choice and the app's own preferred languages are written on first launch.
        #expect(ownDomain()[LanguagePreference.storageKey] as? String == "en")
        #expect(ownDomain()[LanguagePreference.systemLanguagesKey] as? [String] == ["en"])
        #expect(defaults.stringArray(forKey: LanguagePreference.systemLanguagesKey) == ["en"])
    }

    @Test func aChineseValueLeftInTheAppDomainIsReplacedOnFirstLaunch() throws {
        defer { cleanUp() }
        let defaults = try freshDefaults()
        defaults.set(["zh-Hans"], forKey: LanguagePreference.systemLanguagesKey)

        let preference = LanguagePreference(defaults: defaults, bundle: try bundle())

        #expect(preference.language == .english)
        #expect(ownDomain()[LanguagePreference.systemLanguagesKey] as? [String] == ["en"])
    }

    @Test func switchingTakesEffectImmediatelyAndNotifiesReaders() throws {
        defer { cleanUp() }
        let preference = LanguagePreference(defaults: try freshDefaults(), bundle: try bundle())
        #expect(preference.text("demo.greeting", table: "Demo", arguments: ["Ada"]) == "Hello, Ada")

        // A view that rendered the greeting is told to render again...
        final class Flag: @unchecked Sendable { var fired = 0 }
        let flag = Flag()
        withObservationTracking {
            _ = preference.text("demo.greeting", table: "Demo", arguments: ["Ada"])
        } onChange: {
            flag.fired += 1
        }

        preference.setLanguage(.simplifiedChinese)

        #expect(flag.fired == 1)
        // ...and the very next lookup is already Chinese, with no restart.
        #expect(preference.language == .simplifiedChinese)
        #expect(preference.text("demo.greeting", table: "Demo", arguments: ["Ada"]) == "你好，Ada")
        #expect(preference.text("demo.files", table: "Demo", arguments: [3]) == "3 个文件")
        #expect(preference.locale.identifier == "zh-Hans")
        #expect(ownDomain()[LanguagePreference.storageKey] as? String == "zh-Hans")
        #expect(ownDomain()[LanguagePreference.systemLanguagesKey] as? [String] == ["zh-Hans"])

        // Switching back works the same way.
        preference.setLanguage(.english)
        #expect(preference.text("demo.greeting", table: "Demo", arguments: ["Ada"]) == "Hello, Ada")
        #expect(ownDomain()[LanguagePreference.systemLanguagesKey] as? [String] == ["en"])
    }

    @Test func choosingTheCurrentLanguageChangesNothing() throws {
        defer { cleanUp() }
        let preference = LanguagePreference(defaults: try freshDefaults(), bundle: try bundle())
        final class Flag: @unchecked Sendable { var fired = false }
        let flag = Flag()
        withObservationTracking { _ = preference.language } onChange: { flag.fired = true }

        preference.setLanguage(.english)

        #expect(!flag.fired)
    }

    @Test func theChoiceSurvivesARelaunch() throws {
        defer { cleanUp() }
        let defaults = try freshDefaults()
        LanguagePreference(defaults: defaults, bundle: try bundle()).setLanguage(.simplifiedChinese)

        let relaunched = LanguagePreference(defaults: defaults, bundle: try bundle())

        #expect(!relaunched.isFirstLaunch)
        #expect(relaunched.language == .simplifiedChinese)
        #expect(relaunched.text("demo.greeting", table: "Demo", arguments: ["Ada"]) == "你好，Ada")
    }

    @Test func anUnknownStoredValueFallsBackToEnglishAndIsRewritten() throws {
        defer { cleanUp() }
        let defaults = try freshDefaults()
        defaults.set("fr", forKey: LanguagePreference.storageKey)

        let preference = LanguagePreference(defaults: defaults, bundle: try bundle())

        #expect(!preference.isFirstLaunch)
        #expect(preference.language == .english)
        #expect(ownDomain()[LanguagePreference.storageKey] as? String == "en")
    }
}
