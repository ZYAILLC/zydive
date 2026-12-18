import AppCore
import AppKit
import ApplicationServices
import Foundation
import Synchronization

/// A running app as the vocabulary sees it.
public struct VisibleApp: Equatable, Sendable {
    public var name: String
    public var bundleID: String?
    public var pid: pid_t

    public init(name: String, bundleID: String?, pid: pid_t) {
        self.name = name
        self.bundleID = bundleID
        self.pid = pid
    }
}

/// The facts on this Mac the speech vocabulary is built from.
/// `MacVocabularyFacts` asks the system; tests use fakes.
public protocol VocabularyFacts: Sendable {
    /// The app with the keyboard focus.
    func frontApp() async -> VisibleApp?
    /// The title of `pid`'s focused window, or nil.
    func windowTitle(pid: pid_t) async -> String?
    /// Running apps with a Dock icon.
    func runningApps() async -> [VisibleApp]
    func installedApps() async -> [InstalledApp]
}

/// Gathers `VocabularyInputs` when the talk key goes down (push-to-talk
/// asks after the microphone is open, so this never delays listening).
///
/// Apps on the never-look list are left out entirely: not their names, and
/// not their window titles.
public struct SpeechVocabularySource: Sendable {
    private let facts: any VocabularyFacts
    private let commonWords: @Sendable () -> [String]
    private let isNeverLook: @Sendable (_ bundleID: String?, _ pid: pid_t?) -> Bool

    /// `commonWords`: the user's own words, read on every recording so
    /// edits apply at once. `isNeverLook`: whether an app (by bundle id,
    /// and pid when running) is on the never-look list.
    public init(
        facts: any VocabularyFacts = MacVocabularyFacts(),
        commonWords: @escaping @Sendable () -> [String] = { [] },
        isNeverLook: @escaping @Sendable (_ bundleID: String?, _ pid: pid_t?) -> Bool
    ) {
        self.facts = facts
        self.commonWords = commonWords
        self.isNeverLook = isNeverLook
    }

    /// Leaves out what `neverLook` keeps from the model.
    public init(
        facts: any VocabularyFacts = MacVocabularyFacts(), commonWords: @escaping @Sendable () -> [String] = { [] },
        neverLook: NeverLookGuard
    ) {
        self.init(facts: facts, commonWords: commonWords) { bundleID, pid in
            if neverLook.list.contains(bundleID) { return true }
            if let pid { return neverLook.isNeverLook(pid: pid) }
            return false
        }
    }

    public func inputs() async -> VocabularyInputs {
        let front = await facts.frontApp().flatMap { isNeverLook($0.bundleID, $0.pid) ? nil : $0 }
        let title = await front.asyncMap { await facts.windowTitle(pid: $0.pid) } ?? nil
        var running = await facts.runningApps().filter { !isNeverLook($0.bundleID, $0.pid) }
        if let front, let i = running.firstIndex(where: { $0.pid == front.pid }) {
            running.insert(running.remove(at: i), at: 0)
        } else if let front {
            running.insert(front, at: 0)
        }
        let installed = await facts.installedApps().filter { !isNeverLook($0.bundleID, nil) }
        // Apple's own apps are names the speech model already knows.
        let notApple = installed.filter { !Self.isApple($0.bundleID) }
        let apple = installed.filter { Self.isApple($0.bundleID) }
        return VocabularyInputs(
            commonWords: commonWords(), windowTitle: title, runningApps: running.map(\.name),
            installedApps: (notApple + apple).map(\.name))
    }

    /// The contextual strings for this recording.
    public func words() async -> [String] {
        SpeechVocabulary.words(await inputs())
    }

    static func isApple(_ bundleID: String?) -> Bool {
        bundleID?.hasPrefix("com.apple.") ?? false
    }
}

extension Optional {
    fileprivate func asyncMap<T>(_ transform: (Wrapped) async -> T) async -> T? {
        guard let self else { return nil }
        return await transform(self)
    }
}

/// The real facts: `NSWorkspace` for running apps, accessibility for the
/// front window's title (nothing without the permission), and the
/// application folders for installed apps (scanned once, then kept until
/// `forgetInstalledApps()`).
public final class MacVocabularyFacts: VocabularyFacts {
    private let roots: [URL]
    private let installed = Mutex<[InstalledApp]?>(nil)

    public init(roots: [URL] = InstalledAppScanner.standardRoots) {
        self.roots = roots
    }

    public func frontApp() async -> VisibleApp? {
        guard let pid = FrontApp.pid(), let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return VisibleApp(name: app.localizedName ?? "", bundleID: app.bundleIdentifier, pid: pid)
    }

    public func windowTitle(pid: pid_t) async -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let title = AXNode.application(pid: pid).node(kAXFocusedWindowAttribute as String)?.title ?? ""
        return title.isEmpty ? nil : title
    }

    public func runningApps() async -> [VisibleApp] {
        await MainActor.run {
            NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.activationPolicy == .regular, let name = app.localizedName, !name.isEmpty else { return nil }
                return VisibleApp(name: name, bundleID: app.bundleIdentifier, pid: app.processIdentifier)
            }
        }
    }

    public func installedApps() async -> [InstalledApp] {
        if let known = installed.withLock({ $0 }) { return known }
        let apps = InstalledAppScanner.scan(roots)
        installed.withLock { $0 = apps }
        return apps
    }

    /// Scan the folders again next time (an app was installed or removed).
    public func forgetInstalledApps() {
        installed.withLock { $0 = nil }
    }
}

/// Lists the apps in the application folders by their bundles' names. Used
/// for the speech vocabulary and the "open X" app catalog.
public enum InstalledAppScanner {
    public static var standardRoots: [URL] {
        [
            URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Applications"), URL(fileURLWithPath: "/System/Applications/Utilities"),
            FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications"),
        ]
    }

    /// The apps in `roots` and in their plain subfolders (one level, for
    /// suites like "/Applications/Microsoft Office/"), sorted by name, each
    /// bundle id once.
    public static func scan(_ roots: [URL]) -> [InstalledApp] {
        let fm = FileManager.default
        var bundles: [URL] = []
        for root in roots {
            guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
            else { continue }
            for item in items {
                if item.pathExtension == "app" {
                    bundles.append(item)
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                    !item.lastPathComponent.hasPrefix("."),
                    let inner = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)
                {
                    bundles += inner.filter { $0.pathExtension == "app" }
                }
            }
        }
        var seen = Set<String>()
        var apps: [InstalledApp] = []
        for url in bundles {
            guard let app = app(at: url) else { continue }
            let key = app.bundleID ?? url.standardizedFileURL.path
            guard seen.insert(key).inserted else { continue }
            apps.append(app)
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// One bundle: its display name, other names (the file name, the bundle
    /// name, the name Finder shows in the user's language) and bundle id.
    static func app(at url: URL) -> InstalledApp? {
        let plist = url.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        if (info["LSUIElement"] as? Bool) == true || (info["LSBackgroundOnly"] as? Bool) == true { return nil }
        let file = url.deletingPathExtension().lastPathComponent
        let display = (info["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespaces)
        let bundleName = (info["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespaces)
        let name = [display, bundleName, file].compactMap { $0 }.first { !$0.isEmpty } ?? file
        var finder = FileManager.default.displayName(atPath: url.path)
        if finder.hasSuffix(".app") { finder = String(finder.dropLast(4)) }
        var others: [String] = []
        for n in [finder, file, bundleName ?? "", display ?? ""] where !n.isEmpty && n != name && !others.contains(n) {
            others.append(n)
        }
        return InstalledApp(name: name, otherNames: others, bundleID: info["CFBundleIdentifier"] as? String)
    }
}
