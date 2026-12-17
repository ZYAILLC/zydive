// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Known web browsers. Find, back, forward, reload and new tab keys mean
/// something else outside a browser (cmd+r is Run in Xcode and Reply in Mail,
/// cmd+[ outdents in code editors, cmd+t opens the Fonts panel in Mail), so
/// those instant commands run only when the app input goes to is one of these.
public enum Browsers {
    /// Browser names as macOS reports them (`localizedName`), lowercased.
    static let names: Set<String> = [
        "chrome", "edge", "arc", "orion", "zen", "zen browser", "duckduckgo", "librewolf", "waterfox", "floorp",
        "vivaldi", "sigmaos", "dia", "comet", "thorium", "yandex", "whale", "naver whale",
    ]

    /// Families with channels and editions: "Google Chrome Canary", "Firefox
    /// Developer Edition", "Safari Technology Preview", "Microsoft Edge Beta".
    private static let family = InstantRegex(
        #"^(?:google\s+chrome|chromium|microsoft\s+edge|mozilla\s+firefox|firefox|safari|brave(?:\s+browser)?|opera)(?:\s.*)?$"#,
        caseInsensitive: true)

    /// Bundle identifiers of the same browsers (and their channels).
    static let bundlePrefixes: [String] = [
        "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome", "org.chromium.chromium",
        "com.microsoft.edgemac", "org.mozilla.firefox", "org.mozilla.nightly", "company.thebrowser.browser",
        "company.thebrowser.dia", "com.brave.browser", "com.operasoftware.opera", "com.vivaldi.vivaldi",
        "com.kagi.kagimacos", "app.zen-browser.zen", "com.duckduckgo.macos.browser", "org.mozilla.librewolf",
        "net.waterfox.waterfox", "one.ablaze.floorp", "com.sigmaos.sigmaos", "ai.perplexity.comet",
        "org.chromium.thorium", "ru.yandex.desktop.yandex-browser", "com.naver.whale",
    ]

    /// True when `name` (a reported app name) is a known web browser.
    public static func isBrowser(name: String?) -> Bool {
        guard let name else { return false }
        var n = name.pyStripped.lowercased()
        if n.hasSuffix(".app") { n = String(n.dropLast(4)).pyStripped }
        return names.contains(n) || family.full(n) != nil
    }

    /// True when the bundle identifier belongs to a known web browser.
    public static func isBrowser(bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased(), !id.isEmpty else { return false }
        return bundlePrefixes.contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    /// A known browser by bundle identifier or by name.
    public static func isBrowser(_ app: InstantApp?) -> Bool {
        guard let app else { return false }
        return isBrowser(bundleID: app.bundleID) || isBrowser(name: app.name)
    }
}
