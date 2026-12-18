import Foundation

/// Turns the name in "open X" / "打开 X" into what `open` should get: an
/// installed app's name or a common folder's path. Returns nil when the name
/// is not something on this Mac; the request then goes to the model.
///
/// The installed apps come from the Mac side (NSWorkspace and the app
/// bundles' localized names); `AppCatalog` does the matching.
public protocol OpenNameResolver: Sendable {
    /// What to open for `name`, or nil.
    /// `folderOnly`: the user said "folder" ("下载文件夹"), so only folders count.
    func resolve(_ name: String, folderOnly: Bool) -> String?

    /// The same, with an explicit allowance for near misses (`.spoken` when
    /// the name came from speech recognition).
    func resolve(_ name: String, folderOnly: Bool, tolerance: NameTolerance) -> String?
}

extension OpenNameResolver {
    /// Resolvers without near misses answer the same for every tolerance.
    public func resolve(_ name: String, folderOnly: Bool, tolerance: NameTolerance) -> String? {
        resolve(name, folderOnly: folderOnly)
    }
}

/// How far an app name in "open X" may be from an installed app's name and
/// still open it. Folders and web addresses always need the exact name.
public enum NameTolerance: Sendable, Hashable, CaseIterable {
    /// Exact names only.
    case exact
    /// Typed text: the one app within edit distance 1 for names of 4 to 6
    /// characters, 2 for longer ones; none below 4.
    case typed
    /// Text from speech recognition, which mishears names ("Crome",
    /// "VS coate"): for names of 5 characters or more, the one app within
    /// edit distance 1; when there is none, the one app within 2. Shorter
    /// names take no guess: speech turns names into other real words
    /// ("come" for "Chrome"), which are often one edit from a short app
    /// name ("Code"). Two apps equally close are never guessed between.
    case spoken

    /// The edit distances tried in turn for a name of `length` characters.
    /// At each step exactly one app may be that close: one wins, several
    /// end the search with no guess, none go on to the next step.
    public func steps(forLength length: Int) -> [Int] {
        guard length >= 4 else { return [] }
        switch self {
        case .exact: return []
        case .typed: return [length >= 7 ? 2 : 1]
        case .spoken: return length >= 5 ? [1, 2] : []
        }
    }

    /// The largest edit distance allowed for a name of `length` characters.
    public func limit(forLength length: Int) -> Int { steps(forLength: length).last ?? 0 }
}

/// One installed app.
public struct InstalledApp: Hashable, Sendable {
    /// The name `open` uses (the bundle's display name, e.g. "Google Chrome").
    public var name: String
    /// Other names the app goes by: localized display names ("备忘录" for
    /// Notes), the bundle name, the file name without ".app".
    public var otherNames: [String]
    public var bundleID: String?

    public init(name: String, otherNames: [String] = [], bundleID: String? = nil) {
        self.name = name
        self.otherNames = otherNames
        self.bundleID = bundleID
    }
}

/// A folder "open X" may name, with the path `open` gets.
public struct CommonFolder: Hashable, Sendable {
    public var path: String
    public var names: [String]

    public init(path: String, names: [String]) {
        self.path = path
        self.names = names
    }

    /// The folders in every home, in English and Chinese.
    public static let standard: [CommonFolder] = [
        CommonFolder(path: "~/Downloads", names: ["Downloads", "下载"]),
        CommonFolder(path: "~/Desktop", names: ["Desktop", "桌面"]),
        CommonFolder(path: "~/Documents", names: ["Documents", "文稿", "文档", "我的文档"]),
        CommonFolder(path: "~/Pictures", names: ["Pictures", "图片"]),
        CommonFolder(path: "~/Movies", names: ["Movies", "影片"]),
        CommonFolder(path: "~/Music", names: ["Music", "音乐"]),
        CommonFolder(path: "/Applications", names: ["Applications", "应用程序"]),
        CommonFolder(path: "~", names: ["Home", "个人文件夹", "主文件夹", "用户文件夹"]),
    ]
}

/// Common names that are not an app's own name in either language, and the
/// app names they stand for (the first installed one wins).
public enum AppAliases {
    public static let standard: [(alias: String, apps: [String])] = [
        ("谷歌浏览器", ["Google Chrome"]), ("chrome浏览器", ["Google Chrome"]),
        ("chrome", ["Google Chrome"]), ("火狐", ["Firefox"]), ("火狐浏览器", ["Firefox"]),
        ("苹果浏览器", ["Safari"]), ("safari浏览器", ["Safari"]), ("edge", ["Microsoft Edge"]),
        ("edge浏览器", ["Microsoft Edge"]), ("微软浏览器", ["Microsoft Edge"]),
        ("微信", ["WeChat", "微信"]), ("企业微信", ["WeCom", "企业微信"]), ("钉钉", ["DingTalk", "钉钉"]),
        ("飞书", ["Feishu", "Lark", "飞书"]), ("腾讯会议", ["TencentMeeting", "腾讯会议", "VooV Meeting"]),
        ("网易云音乐", ["NeteaseMusic", "网易云音乐"]), ("qq音乐", ["QQMusic", "QQ音乐"]),
        ("访达", ["Finder"]), ("备忘录", ["Notes"]), ("提醒事项", ["Reminders"]), ("日历", ["Calendar"]),
        ("邮件", ["Mail"]), ("信息", ["Messages"]), ("短信", ["Messages"]), ("地图", ["Maps"]),
        ("照片", ["Photos"]), ("相册", ["Photos"]), ("音乐", ["Music"]), ("播客", ["Podcasts"]),
        ("终端", ["Terminal"]), ("计算器", ["Calculator"]), ("活动监视器", ["Activity Monitor"]),
        ("系统设置", ["System Settings"]), ("系统偏好设置", ["System Settings", "System Preferences"]),
        ("应用商店", ["App Store"]), ("文本编辑", ["TextEdit"]), ("预览", ["Preview"]), ("通讯录", ["Contacts"]),
        ("天气", ["Weather"]), ("时钟", ["Clock"]), ("家庭", ["Home"]), ("快捷指令", ["Shortcuts"]),
        ("截屏", ["Screenshot"]), ("磁盘工具", ["Disk Utility"]), ("图书", ["Books"]), ("股市", ["Stocks"]),
        ("vscode", ["Visual Studio Code"]), ("vs code", ["Visual Studio Code"]),
    ]
}

/// Resolves names against the installed apps, the alias table and the common
/// folders, in that order. Exact names (any case, spaces ignored) first;
/// then, for an app only, a near miss ("Crome") when exactly one app is that
/// close (`NameTolerance`). Folders and web addresses need the exact name.
public struct AppCatalog: OpenNameResolver {
    private var byKey: [String: Set<String>] = [:]
    private var keysByApp: [(key: String, name: String)] = []
    private var aliasByKey: [String: [String]] = [:]
    private var folderByKey: [String: String] = [:]

    public init(
        apps: [InstalledApp], folders: [CommonFolder] = CommonFolder.standard,
        aliases: [(alias: String, apps: [String])] = AppAliases.standard
    ) {
        for app in apps {
            for n in [app.name] + app.otherNames {
                let k = Self.key(n)
                guard !k.isEmpty else { continue }
                byKey[k, default: []].insert(app.name)
                keysByApp.append((k, app.name))
            }
        }
        for (alias, names) in aliases { aliasByKey[Self.key(alias)] = names }
        // Near misses may also be of an alias ("Crome" for "Chrome"), as long
        // as the app it stands for is installed.
        let installed = byKey
        for (key, names) in aliasByKey {
            if let name = names.compactMap({ installed[Self.key($0)] }).first(where: { $0.count == 1 })?.first {
                keysByApp.append((key, name))
            }
        }
        for folder in folders {
            for n in folder.names { folderByKey[Self.key(n)] = folder.path }
        }
    }

    /// Lowercased, compatibility-normalised, without spaces and ".app".
    static func key(_ name: String) -> String {
        var k = name.precomposedStringWithCompatibilityMapping.lowercased()
        k.unicodeScalars.removeAll(where: Py.isSpace)
        if k.hasSuffix(".app") { k = String(k.dropLast(4)) }
        return k
    }

    public func resolve(_ name: String, folderOnly: Bool) -> String? {
        resolve(name, folderOnly: folderOnly, tolerance: .typed)
    }

    public func resolve(_ name: String, folderOnly: Bool, tolerance: NameTolerance) -> String? {
        let k = Self.key(name)
        guard !k.isEmpty else { return nil }
        if folderOnly { return folderByKey[k] }
        if let names = byKey[k] { return names.count == 1 ? names.first : nil }
        if let candidates = aliasByKey[k] {
            for c in candidates {
                if let names = byKey[Self.key(c)], names.count == 1 { return names.first }
            }
        }
        if let path = folderByKey[k] { return path }
        return nearMiss(k, tolerance: tolerance)
    }

    /// The one app whose name is within `tolerance` of `k` (measured on the
    /// heard name's length), or nil when none or several are.
    private func nearMiss(_ k: String, tolerance: NameTolerance) -> String? {
        let s = Array(k.unicodeScalars)
        for limit in tolerance.steps(forLength: s.count) {
            var found: Set<String> = []
            for (key, name) in keysByApp {
                let t = Array(key.unicodeScalars)
                guard abs(t.count - s.count) <= limit, t.count >= 4 else { continue }
                if Self.distance(s, t, limit: limit) <= limit {
                    found.insert(name)
                    if found.count > 1 { return nil }
                }
            }
            if let name = found.first { return name }
        }
        return nil
    }

    /// Levenshtein distance, cut off above `limit`.
    static func distance(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar], limit: Int) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            var rowMin = cur[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
                rowMin = min(rowMin, cur[j])
            }
            if rowMin > limit { return limit + 1 }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }
}
