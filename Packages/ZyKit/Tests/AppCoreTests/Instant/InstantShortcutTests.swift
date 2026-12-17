// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

/// Browser shortcuts (find bar, back, forward, reload, new tab) run locally
/// only when a known browser is the app input goes to. Elsewhere the same
/// keys do something else, so the phrase goes to the model. Undo is global.
@Suite struct InstantBrowserOnlyTests {
    static let browserPhrases = ["Open the find bar.", "find", "go back", "go forward", "reload", "refresh", "new tab", "atrás"]
    static let notBrowsers: [String?] = [
        "Xcode", "Mail", "Visual Studio Code", "Code", "Cursor", "Sublime Text", "Outlook", "Finder",
        "Arcade",  // a name that only starts like a browser
        "", nil,  // nothing known about the app
    ]
    static let browsers = [
        "Safari", "Safari Technology Preview", "Google Chrome", "Google Chrome Canary", "Chromium", "Firefox",
        "Firefox Developer Edition", "firefox", "Microsoft Edge", "Arc", "Brave Browser", "Opera", "Vivaldi", "Orion",
        "Zen",
    ]

    @Test(arguments: notBrowsers)
    func browserShortcutsGoToTheModelOutsideABrowser(_ app: String?) {
        for text in Self.browserPhrases {
            #expect(instant(text, app: app) == nil, "\(String(describing: app)) \(text)")
        }
    }

    @Test(arguments: browsers)
    func browserShortcutsRunLocallyInABrowser(_ app: String) {
        #expect(Browsers.isBrowser(name: app))
        #expect(instant("reload", app: app) == .press(["cmd", "r"]))
        #expect(instant("go back", app: app) == .press(["cmd", "["]))
    }

    @Test func browsersAreAlsoKnownByBundleIdentifier() {
        let chrome = InstantContext(app: InstantApp(name: "谷歌浏览器", bundleID: "com.google.Chrome"))
        #expect(Instant.match("reload", context: chrome) == .press(["cmd", "r"]))
        #expect(Browsers.isBrowser(bundleID: "com.apple.Safari"))
        #expect(Browsers.isBrowser(bundleID: "com.google.Chrome.canary"))
        #expect(!Browsers.isBrowser(bundleID: "com.apple.dt.Xcode"))
        #expect(!Browsers.isBrowser(bundleID: "com.google.Chromecast"))  // not a channel of Chrome
        let xcode = InstantContext(app: InstantApp(AppRef(name: "Xcode", bundleID: "com.apple.dt.Xcode", pid: 1)))
        #expect(Instant.match("reload", context: xcode) == nil)
    }

    @Test(arguments: ["Xcode", "Mail", "Visual Studio Code", nil] as [String?])
    func undoStaysGlobal(_ app: String?) {
        #expect(instant("undo", app: app) == .press(["cmd", "z"]))
        #expect(instant("deshacer", app: app) == .press(["cmd", "z"]))
    }

    @Test(arguments: ["Xcode", nil] as [String?])
    func openTheFindBarIsNotOpenedAsAnApp(_ app: String?) {
        // Without the shortcut, "open the find bar" must not fall through to `open "find bar"`.
        #expect(instant("open the find bar", app: app) == nil)
    }
}

/// Local shortcuts, English and Spanish: one key chord each, matched without a model.
@Suite struct InstantShortcutPhraseTests {
    static let keys: [String: [String]] = [
        "find": ["cmd", "f"], "back": ["cmd", "["], "forward": ["cmd", "]"], "reload": ["cmd", "r"],
        "newTab": ["cmd", "t"], "undo": ["cmd", "z"],
    ]

    static let phrases: [(String, String?)] = [
        ("Open the find bar.", "find"),
        ("find", "find"),
        ("Find on this page", "find"),
        ("search this page", "find"),
        ("show find", "find"),
        ("Abre la barra de búsqueda", "find"),
        ("abre la barra de busqueda", "find"),  // no accent
        ("buscar en esta página", "find"),
        ("Go back", "back"),
        ("back", "back"),
        ("Atrás", "back"),
        ("atras", "back"),
        ("volver atrás", "back"),
        ("go forward", "forward"),
        ("adelante", "forward"),
        ("Reload the page", "reload"),
        ("refresh", "reload"),
        ("Recarga la página", "reload"),
        ("actualizar", "reload"),
        ("New tab", "newTab"),
        ("open a new tab", "newTab"),
        ("Nueva pestaña", "newTab"),
        ("abre una nueva pestana", "newTab"),
        ("undo", "undo"),
        ("Undo that, please", "undo"),
        ("Deshacer", "undo"),
        ("¡Deshaz eso!", nil),  // imperative "deshaz" is not in the list: the model decides
    ]

    @Test(arguments: phrases.indices)
    func shortcutPhrasesMapToOneChord(_ i: Int) {
        let (text, name) = Self.phrases[i]
        let got = instant(text, app: "Safari")
        if let name {
            #expect(got == .press(Self.keys[name]!), "\(text)")
            #expect(instant(text, app: "Firefox") == got)
        } else {
            #expect(got == nil, "\(text)")
        }
    }

    @Test(arguments: [
        "find Jev on this page",  // text to search for: the model types it into a field it checked
        "find the cheapest flight to Lisbon",
        "go back to the inbox",
        "go back and close it",
        "undo the last three edits",
        "forward",  // could mean forwarding an email
        "forward this to Anna",
        "reload the app",
        "new tab with gmail",
        #""undo""#,  // quoted: words to act on, never a shortcut
        "search 'this page'",
        "\u{201C}go back\u{201D}",
        "¿Puedes volver atrás?",
        "busca Jev en esta página",
    ])
    func ambiguousQuotedOrLongerRequestsGoToTheModel(_ text: String) {
        #expect(instant(text, app: "Safari") == nil, "\(text)")
    }

    @Test func everyShortcutPlansOnePressLine() {
        for text in ["find", "go back", "go forward", "reload", "new tab", "undo"] {
            let lines = planned(instant(text, app: "Google Chrome"), 640, 400)
            #expect(lines?.count == 1 && lines?[0].hasPrefix("press ") == true, "\(text)")
            #expect(CommandParser.parse(lines?[0] ?? "", width: 640, height: 400)?.parsed != nil, "\(text)")
        }
    }

    @Test(arguments: [("Atrás", "back"), ("Nueva pestaña", "newTab"), ("buscar en esta página", "find"),
        ("Recarga la página", "reload")])
    func decomposedAccentFormsMatchToo(_ text: String, _ name: String) {
        // Dictation and some keyboards emit NFD (a + combining accent).
        let decomposed = text.decomposedStringWithCanonicalMapping
        #expect(!Array(decomposed.unicodeScalars).elementsEqual(text.unicodeScalars))
        #expect(instant(decomposed, app: "Safari") == .press(Self.keys[name]!), "\(text)")
    }

    @Test(arguments: ["\u{2126}", "R = 4.7 k\u{2126}", "atra\u{0301}s"])
    func typedTextIsNotNormalised(_ body: String) {
        // Only the copy matched against the shortcut phrases is normalised:
        // the Ohm sign and a combining accent reach `type` unchanged.
        for text in ["type \(body)", "type \"\(body)\""] {
            guard case .type(let got)? = instant(text, app: "Safari") else {
                Issue.record("not a type command: \(text)")
                continue
            }
            #expect(Array(got.unicodeScalars) == Array(body.unicodeScalars), "\(text)")
        }
    }
}
