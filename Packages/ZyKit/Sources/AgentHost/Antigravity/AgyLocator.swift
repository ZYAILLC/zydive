import Foundation

/// Finds the user's `agy` and asks it whether the user is signed in. It
/// never installs, updates or signs in anything, and reads nothing of agy's
/// own files: signing in is the user's own `agy login` in Terminal.
public struct AgyLocator: Sendable {
    public let home: URL
    /// A path the user chose in Settings; tried first.
    public let userPath: String?
    private let isExecutable: @Sendable (String) -> Bool
    private let shellLookup: @Sendable () async -> String?

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, userPath: String? = nil) {
        self.init(
            home: home, userPath: userPath, isExecutable: Self.isExecutableFile,
            shellLookup: { await Self.loginShellLookup() })
    }

    init(
        home: URL, userPath: String?, isExecutable: @escaping @Sendable (String) -> Bool,
        shellLookup: @escaping @Sendable () async -> String?
    ) {
        self.home = home
        self.userPath = userPath
        self.isExecutable = isExecutable
        self.shellLookup = shellLookup
    }

    /// The places looked at first, in order.
    public var candidates: [String] {
        var out: [String] = []
        if let userPath, userPath.hasPrefix("/") { out.append(userPath) }
        out.append(home.appending(path: ".local/bin/agy").path(percentEncoded: false))
        out += ["/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        return out
    }

    /// The first executable `agy`: the candidates, then the user's login
    /// shell's `PATH`. Nil when there is none.
    public func locate() async -> String? {
        if let found = candidates.first(where: isExecutable) { return found }
        guard let path = await shellLookup(), path.hasPrefix("/"), (path as NSString).lastPathComponent == "agy",
            isExecutable(path)
        else { return nil }
        return path
    }

    static func isExecutableFile(_ path: String) -> Bool {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
        return access(path, X_OK) == 0
    }

    /// `command -v agy` in the user's login shell (with its profile, so a
    /// `PATH` set there counts), at most 5 seconds.
    static func loginShellLookup() async -> String? {
        guard let entry = getpwuid(getuid()), let raw = entry.pointee.pw_shell else { return nil }
        let shell = String(cString: raw)
        guard shell.hasPrefix("/"), isExecutableFile(shell) else { return nil }
        let home = String(cString: entry.pointee.pw_dir)
        let env = ["HOME": home, "USER": String(cString: entry.pointee.pw_name), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let run = await AgyLocator.run(
            ChildProcess.Spec(executable: shell, arguments: ["-l", "-c", "command -v agy"], environment: env, directory: home),
            timeout: 5)
        guard run.status == 0 else { return nil }
        return run.output.last.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: signed in?

    public enum LoginStatus: Hashable, Sendable {
        case signedIn
        case signedOut
        /// agy did not answer (did not start, or took too long).
        case unknown
    }

    /// `agy login --status`: exit code 0 means signed in.
    public static func loginStatus(agy: String, environment: [String: String], timeout: Double = 20) async
        -> LoginStatus
    {
        let run = await run(
            ChildProcess.Spec(executable: agy, arguments: ["login", "--status"], environment: environment, directory: nil),
            timeout: timeout)
        guard let status = run.status else { return .unknown }
        return status == 0 ? .signedIn : .signedOut
    }

    /// The command line that signs in, for the user to run in Terminal.
    public static let loginCommand = "agy login"

    /// Runs a short command to its end; its standard output, line by line.
    /// A command still running after `timeout` seconds is ended (with
    /// everything it started) and has no status.
    static func run(_ spec: ChildProcess.Spec, timeout: Double) async -> (status: Int32?, output: [String]) {
        guard let child = try? ChildProcess.spawn(spec, maxLine: 64 * 1024) else { return (nil, []) }
        child.closeInput()
        let collect = Task {
            var lines: [String] = []
            for await line in child.output where lines.count < 100 {
                lines.append(String(decoding: line, as: UTF8.self))
            }
            return lines
        }
        let drain = Task { for await _ in child.errors {} }
        let end = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, timeout) * 1e9)
        while !child.hasExited, DispatchTime.now().uptimeNanoseconds < end {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let ended = child.hasExited
        let status: Int32?
        if ended {
            status = child.exitStatus
            _ = await child.finish(wait: 0, grace: 0.5)
        } else {
            status = nil
            _ = await child.stop(grace: 0.5)
        }
        let lines = await collect.value
        drain.cancel()
        return (status, lines)
    }
}
