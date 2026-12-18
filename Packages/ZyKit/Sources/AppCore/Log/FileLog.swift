import Foundation

/// How much log is kept.
public struct LogLimits: Hashable, Sendable {
    /// Files started longer ago than this are deleted.
    public var maxAge: TimeInterval
    /// All log files together stay under this many bytes; the oldest go first.
    public var maxTotalBytes: Int
    /// A file is closed and a new one started past this size (and at the
    /// start of every UTC day), so old entries can be dropped file by file.
    public var maxFileBytes: Int

    public init(maxAge: TimeInterval = 7 * 86_400, maxTotalBytes: Int = 20 * 1024 * 1024, maxFileBytes: Int = 2 * 1024 * 1024) {
        self.maxAge = maxAge
        self.maxTotalBytes = maxTotalBytes
        self.maxFileBytes = max(1, min(maxFileBytes, maxTotalBytes))
    }

    /// At most 7 days or 20 MB.
    public static let standard = LogLimits()
}

/// The local log in `~/Library/Logs/<name>/`: JSON lines in files named by
/// the UTC time they were started (`log-20261218T093000Z.jsonl`). The folder
/// is 0700 and the files 0600.
///
/// Old files are deleted when a file is started and whenever the oldest one
/// passes `maxAge`; the oldest files also go whenever the total would pass
/// `maxTotalBytes`. Writing never throws: a log that cannot be written is
/// skipped (`droppedEntries` counts them), the app carries on.
public actor FileLog: LogSink {
    public nonisolated let directory: URL
    public nonisolated let limits: LogLimits
    private let now: @Sendable () -> Date

    private struct Segment {
        var name: String
        var started: Date
        var size: Int
    }

    /// Oldest first; the last one is being written.
    private var segments: [Segment] = []
    private var fd: Int32 = -1
    private var opened = false
    public private(set) var droppedEntries = 0

    public init(directory: URL, limits: LogLimits = .standard, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.limits = limits
        self.now = now
    }

    /// The log in the standard folder (`Brand.logDirectory`).
    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> FileLog {
        FileLog(directory: Brand.logDirectory(home: home))
    }

    deinit {
        if fd >= 0 { Darwin.close(fd) }
    }

    public func write(_ entry: LogEntry) {
        let data = Data(entry.line.utf8)
        let time = now()
        do {
            try openIfNeeded(at: time)
            if needsNewFile(for: data.count, at: time) { try startFile(at: time) }
            pruneAge(at: time)
            pruneSize(adding: data.count)
            if let failure = SecureFiles.writeAll(fd, data) { throw failure }
            segments[segments.count - 1].size += data.count
        } catch {
            droppedEntries += 1
            closeFile()
        }
    }

    /// The log files there are now, oldest first.
    public func files() -> [URL] {
        segments.map { directory.appending(path: $0.name) }
    }

    /// Closes the current file; the next entry starts a new one.
    public func close() {
        closeFile()
    }

    // MARK: files

    private func openIfNeeded(at time: Date) throws {
        if opened, fd >= 0 { return }
        try SecureFiles.prepareDirectory(directory)
        if !opened {
            segments = existingSegments()
            opened = true
        }
        try startFile(at: time)
    }

    private func needsNewFile(for bytes: Int, at time: Date) -> Bool {
        guard let current = segments.last else { return true }
        if current.size > 0, current.size + bytes > limits.maxFileBytes { return true }
        return Self.utcDay(current.started) != Self.utcDay(time)
    }

    private func startFile(at time: Date) throws {
        closeFile()
        var name = Self.fileName(time, suffix: 0)
        var n = 0
        while segments.contains(where: { $0.name == name }) {
            n += 1
            name = Self.fileName(time, suffix: n)
        }
        fd = try SecureFiles.openForAppend(directory.appending(path: name))
        segments.append(Segment(name: name, started: time, size: 0))
    }

    private func closeFile() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
    }

    /// Deletes files started more than `maxAge` ago (never the current one).
    private func pruneAge(at time: Date) {
        while segments.count > 1, time.timeIntervalSince(segments[0].started) > limits.maxAge {
            remove(at: 0)
        }
    }

    /// Deletes the oldest files until `bytes` more fit under the total.
    private func pruneSize(adding bytes: Int) {
        var total = segments.reduce(0) { $0 + $1.size }
        while segments.count > 1, total + bytes > limits.maxTotalBytes {
            total -= segments[0].size
            remove(at: 0)
        }
    }

    private func remove(at index: Int) {
        let segment = segments.remove(at: index)
        unlink(directory.appending(path: segment.name).path(percentEncoded: false))
    }

    /// The log files already in the folder (from earlier launches), oldest first.
    private func existingSegments() -> [Segment] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        return names.compactMap { name -> Segment? in
            guard let started = Self.startTime(of: name) else { return nil }
            var st = stat()
            guard lstat(directory.appending(path: name).path(percentEncoded: false), &st) == 0,
                (st.st_mode & S_IFMT) == S_IFREG
            else { return nil }
            return Segment(name: name, started: started, size: Int(st.st_size))
        }
        .sorted { ($0.started, $0.name) < ($1.started, $1.name) }
    }

    // MARK: names

    static let prefix = "log-"
    static let suffix = ".jsonl"

    static func fileName(_ date: Date, suffix n: Int) -> String {
        var t = time_t(date.timeIntervalSince1970.rounded(.down))
        var p = tm()
        gmtime_r(&t, &p)
        let stamp = String(
            format: "%04d%02d%02dT%02d%02d%02dZ", Int(p.tm_year) + 1900, Int(p.tm_mon) + 1, Int(p.tm_mday),
            Int(p.tm_hour), Int(p.tm_min), Int(p.tm_sec))
        return prefix + stamp + (n > 0 ? "-\(n)" : "") + suffix
    }

    /// The start time in a log file's name; nil for any other file.
    static func startTime(of name: String) -> Date? {
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        let stamp = name.dropFirst(prefix.count).dropLast(suffix.count).prefix(16)
        let digits = Array(stamp.utf8)
        guard digits.count == 16, digits[8] == UInt8(ascii: "T"), digits[15] == UInt8(ascii: "Z") else { return nil }
        func number(_ r: Range<Int>) -> Int32? { Int32(String(decoding: digits[r], as: UTF8.self)) }
        guard let y = number(0..<4), let mo = number(4..<6), let d = number(6..<8), let h = number(9..<11),
            let mi = number(11..<13), let s = number(13..<15)
        else { return nil }
        var p = tm()
        p.tm_year = y - 1900
        p.tm_mon = mo - 1
        p.tm_mday = d
        p.tm_hour = h
        p.tm_min = mi
        p.tm_sec = s
        let t = timegm(&p)
        return t == -1 ? nil : Date(timeIntervalSince1970: TimeInterval(t))
    }

    static func utcDay(_ date: Date) -> Int { Int((date.timeIntervalSince1970 / 86_400).rounded(.down)) }
}
