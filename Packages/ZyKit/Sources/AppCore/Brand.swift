import Foundation

/// The product's names, identifiers and addresses.
///
/// This is the only Swift file that spells the product name. Everything else
/// (UI strings via placeholders, paths, log subsystems, keychain services)
/// reads it from here, so a rename touches one file plus the build settings
/// (`project.yml`), which `scripts/check_source.py` keeps in sync with this file.
public enum Brand {
    /// Display name, used in UI text, documentation and window titles.
    public static let appName = "ZyDive"

    /// Lowercase name for folders, the command-line helper and log categories.
    public static let slug = "zydive"

    /// Bundle identifier of the app. Development builds use the `.dev` suffix;
    /// the release identifier is decided before the first public release and
    /// never changes afterwards (permissions and keychain access are tied to it).
    public static let bundleID = "ai.z-y.zydive.dev"

    /// Bundle identifier of the bundled MCP helper.
    public static let helperBundleID = "ai.z-y.zydive.dev.mcp"

    /// Bundle identifier of the test fixture app.
    public static let fixtureBundleID = "ai.z-y.zydive.dev.fixture"

    /// Name of the command-line helper that other AI tools launch.
    public static let helperName = "zydive-mcp"

    /// Folder name under `~/Library/Application Support/` and `~/Library/Logs/`.
    public static let dataDirectoryName = "zydive-dev"

    /// Prefix for keychain service names, so every item this app stores is
    /// recognisable and never collides with another app's.
    public static let keychainServicePrefix = "ai.z-y.zydive.dev"

    /// Source code and release downloads. Planned address: the repository is
    /// not public yet, so nothing may depend on it resolving.
    public static let repositoryURL = URL(string: "https://github.com/zyaiteamofficial/zydive")!

    /// Release metadata for the update check.
    public static let releasesURL = URL(string: "https://github.com/zyaiteamofficial/zydive/releases")!

    /// The signed update manifest of the newest release (`UpdateFeed.github`).
    public static let updateManifestURL = URL(
        string: "https://github.com/zyaiteamofficial/zydive/releases/latest/download/latest.json")!

    /// `~/Library/Application Support/<dataDirectoryName>/`.
    public static func dataDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appending(path: "Library/Application Support/\(dataDirectoryName)", directoryHint: .isDirectory)
    }

    /// `~/Library/Logs/<dataDirectoryName>/`.
    public static func logDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appending(path: "Library/Logs/\(dataDirectoryName)", directoryHint: .isDirectory)
    }
}
