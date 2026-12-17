// Portions derived from Freefall (MIT). See NOTICE.
import AppKit
import Foundation

/// What `open "name"` did.
public enum OpenOutcome: Equatable, Sendable {
    /// The app is running (launched or already open); its bundle id.
    case opened(bundleID: String?)
    case notFound
    case failed
    /// Not something this opener handles (links go through the link rules).
    case unsupported
}

/// Opens apps for `open "name"`. Background mode never brings anything
/// forward.
public protocol AppOpening: Sendable {
    func open(_ name: String, activate: Bool) async -> OpenOutcome

    /// The bundle id of the app `open(name)` would start or bring up (for a
    /// file or folder, the app that opens it), found without launching
    /// anything; nil when nothing matches. Checked against the never-look
    /// list before `open`.
    func bundleID(for name: String) async -> String?
}

/// Opens apps through Launch Services, found by bundle id or by name
/// (running apps first, then the usual Applications folders).
public struct WorkspaceOpener: AppOpening {
    public init() {}

    public func open(_ name: String, activate: Bool) async -> OpenOutcome {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("://") || trimmed.lowercased().hasPrefix("mailto:") { return .unsupported }
        guard let url = await Self.resolve(trimmed) else { return .notFound }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        do {
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            return .opened(bundleID: app.bundleIdentifier)
        } catch {
            return .failed
        }
    }

    public func bundleID(for name: String) async -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("://") || trimmed.lowercased().hasPrefix("mailto:") { return nil }
        if let url = await Self.resolve(trimmed) { return Bundle(url: url)?.bundleIdentifier }
        // A path: an app bundle itself, or a file or folder and the app that opens it.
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
