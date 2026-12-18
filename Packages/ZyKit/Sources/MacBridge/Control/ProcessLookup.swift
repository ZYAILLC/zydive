// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import Darwin

/// Identifies running processes by pid plus kernel start time, so an action
/// aimed at one process never lands in a different process that later got
/// the same pid.
public enum ProcessLookup {
    /// The running process under `pid`, or nil if no process has that pid.
    /// The bundle id comes from Launch Services when the process is an app.
    public static func target(pid: pid_t) -> TargetProcess? {
        guard let started = startTime(pid: pid) else { return nil }
        let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        return TargetProcess(pid: pid, startedAt: started, bundleID: bundleID)
    }

    /// True when `target` still names the same running process.
    public static func isAlive(_ target: TargetProcess) -> Bool {
        startTime(pid: target.pid) == target.startedAt
    }

    /// The user id `pid` runs as, or nil if no process has that pid.
    public static func userID(pid: pid_t) -> uid_t? {
        guard pid > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else {
            return nil
        }
        return info.kp_eproc.e_ucred.cr_uid
    }

    /// Kernel start time of `pid`, microsecond precision.
    public static func startTime(pid: pid_t) -> Date? {
        guard pid > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else {
            return nil
        }
        let t = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
    }
}
