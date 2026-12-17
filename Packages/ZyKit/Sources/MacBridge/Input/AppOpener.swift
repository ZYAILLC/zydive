// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import Foundation

/// What `open "name"` did.
public enum OpenOutcome: Equatable, Sendable {
    /// The app is running (launched or already open); its bundle id.
    case opened(bundleID: String?)
    case notFound
    case failed
    /// A link the link rules refuse.
    case unsupported
}

/// Opens what `open "name"` names. Background mode asks Launch Services
/// not to bring anything forward.
public protocol AppOpening: Sendable {
    func open(_ name: String, activate: Bool) async -> OpenOutcome

    /// The bundle id of the app `open(name)` would start or bring up (for a
    /// file or folder, the app that opens it), found without launching
    /// anything; nil when nothing matches. Checked against the never-look
    /// list before `open`.
    func bundleID(for name: String) async -> String?
}

/// Opens what `open "name"` names through Launch Services: an http(s) link
/// or a mailto draft in the default app, a plain folder in Finder, or an app
/// found by bundle id or by name (running apps first, then the usual
/// Applications folders). Never a file, a package or a program by path, and
/// never a link the link rules refuse (`OpenTarget`); the safety gate has
/// asked about new web sites before this runs.
public struct WorkspaceOpener: AppOpening {
    public init() {}

    /// What `open(name)` will open, decided without touching anything.
    public enum Plan: Equatable, Sendable {
        case link(URL)
        case folder(URL)
        /// An app by name or bundle id, looked up when it opens.
        case app(String)
        /// A link the link rules refuse.
        case refused
    }

    /// Pure: links first (a name with a URL scheme never falls through to an
    /// app), then plain folders (paths and well-known home folders), else an app.
    public static func plan(
        _ name: String, home: String, isFolder: (String) -> Bool, list: (String) -> [String] = { _ in [] }
    ) -> Plan {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if let url = try OpenTarget.linkURL(trimmed) { return .link(url) }
        } catch {
            return .refused
        }
        if case .folder(let path)? = OpenTarget.resolve(trimmed, home: home, isFolder: isFolder, list: list) {
            return .folder(URL(fileURLWithPath: path, isDirectory: true))
        }
        return .app(trimmed)
    }

    /// An existing directory that is not a package (an app, a bundle).
    static func isPlainFolder(_ path: String) -> Bool {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &dir), dir.boolValue else { return false }
        return !NSWorkspace.shared.isFilePackage(atPath: path)
    }

    static func plan(_ name: String) -> Plan {
        plan(name, home: FileManager.default.homeDirectoryForCurrentUser.path, isFolder: isPlainFolder)
    }

    public func open(_ name: String, activate: Bool) async -> OpenOutcome {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        switch Self.plan(name) {
        case .refused:
            return .unsupported
        case .link(let url), .folder(let url):
            do {
                let app = try await NSWorkspace.shared.open(url, configuration: config)
                return .opened(bundleID: app.bundleIdentifier)
            } catch {
                return .failed
            }
        case .app(let trimmed):
            guard let url = await Self.resolve(trimmed) else { return .notFound }
            do {
                let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
                return .opened(bundleID: app.bundleIdentifier)
            } catch {
                return .failed
            }
        }
    }

    public func bundleID(for name: String) async -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch Self.plan(trimmed) {
        case .refused:
            return nil
        case .link(let url), .folder(let url):
            return NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
        case .app:
            break
        }
        if let url = await Self.resolve(trimmed) { return Bundle(url: url)?.bundleIdentifier }
        // A path: an app bundle itself, or a file and the app that opens it
        // (checked against the never-look list; `open` itself refuses files).
        let path = (trimmed as NSString).expandingTildeInPath
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path)
        if url.pathExtension.lowercased() == "app" { return Bundle(url: url)?.bundleIdentifier }
        return NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    @MainActor
    static func resolve(_ name: String) -> URL? {
        guard !name.isEmpty else { return nil }
        let ws = NSWorkspace.shared
        if name.contains("."), !name.hasSuffix(".app"), let url = ws.urlForApplication(withBundleIdentifier: name) { return url }
        let wanted = name.lowercased().replacingOccurrences(of: ".app", with: "")
        if let running = ws.runningApplications.first(where: {
            $0.localizedName?.lowercased() == wanted || $0.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() == wanted
        }), let url = running.bundleURL {
            return url
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = [
            "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
            home + "/Applications",
        ]
        for folder in folders {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: folder) else { continue }
            if let hit = items.first(where: { $0.lowercased() == wanted + ".app" }) {
                return URL(fileURLWithPath: folder).appendingPathComponent(hit)
            }
        }
        return nil
    }
}
