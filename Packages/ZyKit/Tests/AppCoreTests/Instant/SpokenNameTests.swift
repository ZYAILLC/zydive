import Foundation
import Testing
import TestSupport

@testable import AppCore

/// "Open X" after speech recognition: a misheard app name may be up to two
/// edits away from the installed app's name, as long as exactly one app is
/// that close. Typed text keeps the tighter allowance, and nothing but the
/// app name of "open X" is ever changed.
@Suite struct SpokenNameTests {
    static let apps = AppCatalog(apps: [
        InstalledApp(name: "Notion", bundleID: "notion.id"),
        InstalledApp(name: "Slack", bundleID: "com.tinyspeck.slackmacgap"),
        InstalledApp(name: "Google Chrome", bundleID: "com.google.Chrome"),
        InstalledApp(name: "Visual Studio Code", bundleID: "com.microsoft.VSCode"),
        InstalledApp(name: "Maps", bundleID: "com.apple.Maps"),
        InstalledApp(name: "Mail", bundleID: "com.apple.mail"),
        InstalledApp(name: "System Settings", otherNames: ["系统设置"], bundleID: "com.apple.systempreferences"),
    ])

    static func spoken(_ text: String, _ catalog: AppCatalog = apps) -> InstantIntent? {
        Instant.match(text, context: InstantContext(resolver: catalog, spoken: true))
    }

    static func typed(_ text: String, _ catalog: AppCatalog = apps) -> InstantIntent? {
        Instant.match(text, context: InstantContext(resolver: catalog))
    }

    @Test func limitsByNameLength() {
        #expect((0...3).allSatisfy { len in NameTolerance.allCases.allSatisfy { $0.limit(forLength: len) == 0 } })
        #expect(NameTolerance.exact.limit(forLength: 20) == 0)
        #expect([4, 5, 6, 7].map(NameTolerance.typed.limit(forLength:)) == [1, 1, 1, 2])
        #expect([4, 5, 6, 7].map(NameTolerance.spoken.limit(forLength:)) == [0, 2, 2, 2])
        #expect(NameTolerance.spoken.steps(forLength: 6) == [1, 2])
        #expect(NameTolerance.typed.steps(forLength: 9) == [2])
    }

    @Test func theOneCloseAppWinsOverFartherOnes() {
        // "Notin" is one edit from Notion and two from Nothing: the closer
        // one is taken, as typed text already would.
        let catalog = AppCatalog(apps: [InstalledApp(name: "Notion"), InstalledApp(name: "Nothing")], aliases: [])
        #expect(Self.typed("打开 Notin", catalog) == .open("Notion"))
        #expect(Self.spoken("打开 Notin", catalog) == .open("Notion"))
        // Two apps one edit away: no guess, and the search stops there.
        let pair = AppCatalog(apps: [InstalledApp(name: "Notion"), InstalledApp(name: "Notin2")], aliases: [])
        #expect(Self.spoken("打开 Notin", pair) == nil)
    }

    @Test func twoEditsOnAShortNameNeedSpeech() {
        // "Notoin" and "Slakc" are two edits from Notion and Slack.
        #expect(Self.spoken("打开 Notoin") == .open("Notion"))
        #expect(Self.typed("打开 Notoin") == nil)
        #expect(Self.spoken("打开Slakc。") == .open("Slack"))
        #expect(Self.spoken("open Notoin") == .open("Notion"))
        // Typed English passes an unknown name on unchanged; the Mac side
        // then refuses it.
        #expect(Self.typed("open Notoin") == .open("Notoin"))
    }

    @Test func recognizerSpellingsOfAliases() {
        // Heard by the system transcriber for "打开 Chrome" and "打开 VS Code".
        #expect(Self.spoken("打开 Crome") == .open("Google Chrome"))
        #expect(Self.spoken("打开 VS coate。") == .open("Visual Studio Code"))
    }

    @Test func neverMoreThanTwoEdits() {
        #expect(Self.spoken("打开 Nxtxxn") == nil)  // three edits from Notion
        #expect(Self.spoken("open Expote") == .open("Expote"))  // nothing close: unchanged, refused later
        #expect(Self.spoken("打开 Expote") == nil)
    }

    @Test func onlyOneCandidateMayBeThatClose() {
        let twins = AppCatalog(
            apps: [InstalledApp(name: "Notion"), InstalledApp(name: "Motion")], aliases: [])
        // "Lotion" is one edit from each; "Nogion" one from Notion only.
        #expect(Self.spoken("打开 Lotion", twins) == nil)
        #expect(Self.spoken("打开 Nogion", twins) == .open("Notion"))
        // "Lottion" is two edits from each and one from neither.
        #expect(Self.spoken("打开 Lottion", twins) == nil)
        // "Notoin": two from Notion, three from Motion.
        #expect(Self.spoken("打开 Notoin", twins) == .open("Notion"))
    }

    @Test func shortHeardNamesTakeNoGuess() {
        // Heard for "打开 Chrome" with an English voice: "come" is one edit
        // from Code, the bundle name of Visual Studio Code. Typed text
        // would take that guess; speech does not.
        let catalog = AppCatalog(apps: [
            InstalledApp(name: "Visual Studio Code", otherNames: ["Code"]), InstalledApp(name: "Google Chrome"),
        ])
        #expect(Self.spoken("打开come", catalog) == nil)
        #expect(Self.typed("打开come", catalog) == .open("Visual Studio Code"))
        #expect(Self.spoken("打开 Mpa") == nil)
        // A four-character Chinese name needs the exact name too.
        #expect(Self.spoken("打开系统设置") == .open("System Settings"))
        #expect(Self.spoken("打开系统设定") == nil)
        // Five characters or more: one or two edits.
        #expect(Self.spoken("打开 Excod") == nil)  // Xcode is not installed here
        #expect(Self.spoken("打开 Excod", AppCatalog(apps: [InstalledApp(name: "Xcode")])) == .open("Xcode"))
    }

    @Test func foldersAndAddressesNeedTheExactName() {
        let catalog = AppCatalog(apps: [])
        #expect(Self.spoken("打开下载文件夹", catalog) == .open("~/Downloads"))
        #expect(Self.spoken("打开下栽文件夹", catalog) == nil)
        #expect(catalog.resolve("Downlaods", folderOnly: true, tolerance: .spoken) == nil)
        #expect(catalog.resolve("Downlaods", folderOnly: false, tolerance: .spoken) == nil)
    }

    @Test func otherCommandsAreNotChanged() {
        // Speech changes nothing but the app name of "open X".
        #expect(Self.spoken("打开 Notoin 并新建页面") == nil)
        #expect(Self.spoken("type Notoin") == .type("Notoin"))
        #expect(Self.spoken("向下滚动") == .scroll(dx: 0, dy: Instant.notchPixels * Instant.defaultNotches))
    }

    @Test func exactToleranceTakesNoGuess() {
        #expect(Self.apps.resolve("Crome", folderOnly: false, tolerance: .exact) == nil)
        #expect(Self.apps.resolve("chrome", folderOnly: false, tolerance: .exact) == "Google Chrome")
        #expect(Self.apps.resolve("Notoin", folderOnly: false, tolerance: .spoken) == "Notion")
        // The two-argument form is the typed allowance.
        #expect(Self.apps.resolve("Notoin", folderOnly: false) == nil)
        #expect(Self.apps.resolve("Notio", folderOnly: false) == "Notion")
    }

    @Test func resolversWithoutNearMissesIgnoreTheTolerance() {
        let fake = FakeResolver(["Notion": "Notion"])
        #expect(Instant.match("打开 Notion", context: InstantContext(resolver: fake, spoken: true)) == .open("Notion"))
        #expect(Instant.match("打开 Notoin", context: InstantContext(resolver: fake, spoken: true)) == nil)
        #expect(fake.questions == ["Notion", "Notoin"])
    }
}
