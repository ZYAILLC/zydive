// Portions derived from Freefall (MIT). See NOTICE.
import AppKit

// FixtureApp: the app automated tests capture and drive instead of the
// user's own apps. Three windows (main, chat, movable) hold every kind of
// target the tests need; every action is appended to a JSON-lines log (see
// ActionLog) so tests can check what happened.
//
// Environment:
//   ZY_FIXTURE_LOG=<path>        where the action log goes
//   ZY_FIXTURE_LANG=en|zh-Hans   starting language (English by default)
//   ZY_FIXTURE_SECTION=<name>    starting section of the main window:
//                                search form controls list web canvas about
//   ZY_FIXTURE_ACTIVATE=1        bring the app to the front at launch
//                                (by default it shows its windows without
//                                activating, so another app stays frontmost)
//   ZY_FIXTURE_FLOATING=1        keep the windows above normal windows, so
//                                they stay on screen (and reachable through
//                                accessibility) next to a full-screen app
//
// The windows always use the light appearance, whatever the Mac is set to,
// so tests that check pixels of a capture see the same colors everywhere.
//
// `FixtureApp --describe` prints the fixed test data (search catalog,
// contacts, icon meanings, about-page key points in both languages) as JSON.

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = FixtureState()
    lazy var main = MainWindow(state: state)
    lazy var chat = ChatWindow(state: state)
    lazy var movable = MovableWindow(state: state)
    var windows: [FixtureWindow] { [main, chat, movable] }
    private var monitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        NSApp.appearance = NSAppearance(named: .aqua)
        FixtureStrings.shared.setLanguage(FixtureLanguage(code: env["ZY_FIXTURE_LANG"]))
        if let name = env["ZY_FIXTURE_SECTION"], let section = Section(rawValue: name) {
            state.section = section
            state.delayedDue = Date().addingTimeInterval(2)
        }
        logAction("app.launched", ["pid": Int(getpid()), "section": state.section.rawValue])

        main.onLanguage = { [weak self] language in self?.setLanguage(language) }
        installMenu()
        windows.forEach { $0.rebuild() }
        place()
        startInputLog()

        for fixture in windows {
            if env["ZY_FIXTURE_FLOATING"] == "1" { fixture.window.level = .floating }
            // In front of other apps' windows, so nothing covers them, but
            // without activating the app.
            fixture.window.orderFrontRegardless()
        }
        if env["ZY_FIXTURE_ACTIVATE"] == "1" {
            NSApp.activate()
            main.window.makeKeyAndOrderFront(nil)
        }
        quitWithTheTestRun()
        logAction(
            "app.ready",
            ["windows": Dictionary(uniqueKeysWithValues: windows.map { ($0.name, $0.topLeft) }), "log": ActionLog.shared.url.path])
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Started by a test run (it set ZY_FIXTURE_LOG): quits as soon as the
    /// process that started it is gone, so a run that crashed or was killed
    /// leaves no FixtureApp behind. Opened by hand, it stays.
    private func quitWithTheTestRun() {
        guard ProcessInfo.processInfo.environment["ZY_FIXTURE_LOG"] != nil else { return }
        let parent = getppid()
        guard parent > 1 else { return }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            if getppid() != parent { exit(0) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) { logAction("app.terminating") }

    /// Switches every window to `language`, keeping all typed text and state.
    func setLanguage(_ language: FixtureLanguage) {
        guard language != FixtureStrings.shared.language else { return }
        windows.forEach { $0.sync() }
        FixtureStrings.shared.setLanguage(language)
        installMenu()
        windows.forEach { $0.rebuild() }
        logAction("language.changed", ["to": language.rawValue])
    }

    /// Bottom right of the main display, away from where people work: the
    /// main window in the corner, the chat window left of it, the movable
    /// window above the chat window.
    private func place() {
        guard let visible = NSScreen.main?.visibleFrame else { return }
        let gap: CGFloat = 20
        let m = main.window.frame.size
        let c = chat.window.frame.size
        let mainOrigin = CGPoint(x: visible.maxX - m.width - gap, y: visible.minY + gap)
        main.window.setFrameOrigin(mainOrigin)
        let chatOrigin = CGPoint(x: max(visible.minX, mainOrigin.x - c.width - gap), y: visible.minY + gap)
        chat.window.setFrameOrigin(chatOrigin)
        movable.window.setFrameOrigin(CGPoint(x: chatOrigin.x, y: chatOrigin.y + c.height + gap))
    }

    private func installMenu() {
        let bar = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: tr("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        bar.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: tr("menu.edit"))
        edit.addItem(withTitle: tr("menu.undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(.separator())
        edit.addItem(withTitle: tr("menu.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: tr("menu.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: tr("menu.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: tr("menu.selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        bar.addItem(editItem)
        NSApp.mainMenu = bar
    }

    /// Logs every mouse button press, scroll and key press the app receives,
    /// so tests can tell input events from accessibility actions and count
    /// clicks. Keys are logged by key code only, never as text.
    private func startInputLog() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            MainActor.assumeIsolated { AppDelegate.log(event) }
            return event
        }
    }

    private static func log(_ event: NSEvent) {
        let window = event.window?.identifier?.rawValue ?? ""
        let height = event.window?.contentView?.bounds.height ?? 0
        let at = [event.locationInWindow.x.rounded(), (height - event.locationInWindow.y).rounded()]
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            logAction(
                "input.mouseDown",
                ["button": event.buttonNumber, "clicks": event.clickCount, "window": window, "at": at])
        case .scrollWheel:
            logAction(
                "input.scroll",
                ["dx": event.scrollingDeltaX, "dy": event.scrollingDeltaY, "window": window, "at": at])
        case .keyDown:
            logAction(
                "input.keyDown",
                ["keyCode": Int(event.keyCode), "modifiers": Int(event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue),
                 "window": window])
        default:
            break
        }
    }
}

/// `--describe`: the fixed data tests compare against, in both languages.
@MainActor
func describeFixture() -> String {
    func both(_ key: String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: FixtureLanguage.allCases.map { ($0.rawValue, FixtureStrings.lookup(key, in: $0)) })
    }
    let description: [String: Any] = [
        "searchCatalog": FixtureContent.searchCatalog,
        "contacts": FixtureContent.contacts.map {
            ["id": $0.id, "name": $0.name, "department": $0.department, "departmentText": both($0.departmentKey)]
        },
        "icons": FixtureContent.icons.map { ["id": $0.id, "meaning": $0.meaning] },
        "aboutKeyPoints": Dictionary(
            uniqueKeysWithValues: FixtureLanguage.allCases.map { language in
                (language.rawValue, FixtureContent.aboutPointKeys.map { FixtureStrings.lookup($0, in: language) })
            }),
        "deleteDialogTitle": Dictionary(
            uniqueKeysWithValues: FixtureLanguage.allCases.map { language in
                (language.rawValue, String(format: FixtureStrings.lookup("delete.title", in: language), FixtureContent.deleteFileCount))
            }),
        "sections": Section.allCases.map(\.rawValue),
        "listCount": FixtureContent.listCount,
        "delayedButtonSeconds": 2,
    ]
    let data = (try? JSONSerialization.data(withJSONObject: description, options: [.sortedKeys, .prettyPrinted])) ?? Data()
    return String(decoding: data, as: UTF8.self)
}

if CommandLine.arguments.contains("--describe") {
    print(describeFixture())
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// An accessory app (LSUIElement, so from the very start): no Dock icon, and
// not activated at launch. A regular
// app launched by a process of the app in front (a terminal, an editor
// running the tests) is activated by macOS at launch, which would take the
// front from the user's app; and the tests start and quit FixtureApp dozens
// of times a run, which would pile up Dock icons that the Dock removes only
// after a while. It can still be brought to the front, and its Edit menu's
// shortcuts still work.
app.setActivationPolicy(.accessory)
app.run()
