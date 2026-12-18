// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Opens the app again once this process has exited, so the new build
/// never meets this one's shortcuts, sockets or windows. The caller quits
/// right after.
public enum AppRelauncher {
    /// `/bin/sh` arguments that wait for `pid` to exit, then open `app`.
    /// The paths go in as positional parameters, never into the script text.
    public static func arguments(waitingFor pid: pid_t, app: URL) -> [String] {
        [
            "-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"", "sh",
            String(pid), app.path(percentEncoded: false),
        ]
    }

    /// Starts the waiting shell; false when it could not start (then the
    /// caller should not quit).
    public static func relaunchAfterExit(app: URL, pid: pid_t = ProcessInfo.processInfo.processIdentifier) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = arguments(waitingFor: pid, app: app)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return (try? process.run()) != nil
    }
}
