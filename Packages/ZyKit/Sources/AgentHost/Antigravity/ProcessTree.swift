import Darwin

/// One process as the kernel lists it.
struct ProcessEntry: Hashable, Sendable {
    let pid: pid_t
    let ppid: pid_t
    let pgid: pid_t
    /// Start time; with the pid it tells a process apart from a later one
    /// that got the same pid.
    let started: ProcessStart
    /// Ended, not reaped yet by its parent.
    let zombie: Bool

    var identity: ProcessIdentity { ProcessIdentity(pid: pid, started: started) }
}

struct ProcessStart: Hashable, Sendable {
    let seconds: Int
    let microseconds: Int32
}

/// A process, not just a pid: pids are reused.
struct ProcessIdentity: Hashable, Sendable {
    let pid: pid_t
    let started: ProcessStart
}

/// Reads the process table (`sysctl` `KERN_PROC`). Only ever reads; it
/// signals nothing.
enum ProcessTree {
    /// Every process of the system now; empty when the table cannot be read.
    static func snapshot() -> [ProcessEntry] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        for _ in 0..<4 {
            var size = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
            let stride = MemoryLayout<kinfo_proc>.stride
            // Room for processes that start between the two calls.
            var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
            size = procs.count * stride
            let rc = procs.withUnsafeMutableBytes { sysctl(&mib, UInt32(mib.count), $0.baseAddress, &size, nil, 0) }
            if rc != 0 {
                if errno == ENOMEM { continue }
                return []
            }
            return procs.prefix(size / stride).map(entry)
        }
        return []
    }

    /// One process; nil when there is none with this pid.
    static func entry(_ pid: pid_t) -> ProcessEntry? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let e = entry(info)
        return e.pid == pid ? e : nil
    }

    private static func entry(_ p: kinfo_proc) -> ProcessEntry {
        let start = p.kp_proc.p_un.__p_starttime
        return ProcessEntry(
            pid: p.kp_proc.p_pid, ppid: p.kp_eproc.e_ppid, pgid: p.kp_eproc.e_pgid,
            started: ProcessStart(seconds: start.tv_sec, microseconds: start.tv_usec),
            zombie: p.kp_proc.p_stat == SZOMB)
    }

    /// Whether `pid` is `root` or descends from it (its parent, its
    /// parent's parent, … is `root`). A process whose parent ended was
    /// handed to launchd and descends from nothing but launchd.
    static func isDescendant(_ pid: pid_t, of root: pid_t) -> Bool {
        isDescendant(pid, of: root, parent: { entry($0)?.ppid })
    }

    static func isDescendant(_ pid: pid_t, of root: pid_t, parent: (pid_t) -> pid_t?) -> Bool {
        guard pid > 1, root > 1 else { return false }
        var current = pid
        for _ in 0..<64 {
            if current == root { return true }
            guard let up = parent(current), up > 1, up != current else { return false }
            current = up
        }
        return false
    }

    /// The processes of `table` that descend from one of `roots` (by parent
    /// links), or that are in process group `group`. The roots themselves
    /// are included when they are in the table.
    static func family(of roots: Set<pid_t>, group: pid_t?, in table: [ProcessEntry]) -> [ProcessEntry] {
        var children: [pid_t: [ProcessEntry]] = [:]
        var byPID: [pid_t: ProcessEntry] = [:]
        for e in table {
            children[e.ppid, default: []].append(e)
            byPID[e.pid] = e
        }
        var seen: Set<pid_t> = []
        var queue: [ProcessEntry] = roots.compactMap { byPID[$0] }
        if let group { queue += table.filter { $0.pgid == group } }
        var out: [ProcessEntry] = []
        while let e = queue.popLast() {
            guard e.pid > 1, seen.insert(e.pid).inserted else { continue }
            out.append(e)
            queue += children[e.pid] ?? []
        }
        return out
    }
}
