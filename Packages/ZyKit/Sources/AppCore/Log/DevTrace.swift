import Foundation

/// Detailed tracing for development builds only.
///
/// Debug builds started with `ZY_TRACE=1` write free-form trace lines (which
/// may include text the local log never keeps) to `ZY_TRACE_DIR`, or to a
/// `trace` folder inside the log folder when that is not set. The island
/// says that tracing is on (`isOn`). Release builds compile none of this:
/// `start` returns nil and `write` is empty, so neither the environment
/// variable nor the file code is in a release binary.
public struct DevTrace: Sendable {
    /// Where the trace file is.
    public let file: URL

    #if DEBUG
    private let writer: TraceWriter

    /// Starts tracing when `environment` asks for it; nil otherwise.
    public static func start(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaultDirectory: URL = Brand.logDirectory().appending(path: "trace", directoryHint: .isDirectory),
        now: Date = Date()
    ) -> DevTrace? {
        guard environment["ZY_TRACE"] == "1" else { return nil }
        let folder = environment["ZY_TRACE_DIR"].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
            ?? defaultDirectory
        let file = folder.appending(path: "trace-" + FileLog.fileName(now, suffix: 0).dropFirst(FileLog.prefix.count))
        guard (try? SecureFiles.prepareDirectory(folder)) != nil, let fd = try? SecureFiles.openForAppend(file) else {
            return nil
        }
        return DevTrace(file: file, writer: TraceWriter(fd: fd))
    }

    /// Adds one line to the trace.
    public func write(_ message: @autoclosure () -> String) async {
        await writer.write(message())
    }
    #else
    /// Release builds never trace.
    public static func start(
        environment: [String: String] = [:], defaultDirectory: URL? = nil, now: Date = Date()
    ) -> DevTrace? { nil }

    public func write(_ message: @autoclosure () -> String) async {}
    #endif

    /// Whether this build can trace at all (debug builds only).
    public static var isCompiledIn: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }
}

#if DEBUG
/// Appends trace lines to one file, up to 50 MB.
private actor TraceWriter {
    private var fd: Int32
    private var written = 0
    private static let limit = 50 * 1024 * 1024

    init(fd: Int32) {
        self.fd = fd
    }

    deinit {
        if fd >= 0 { Darwin.close(fd) }
    }

    func write(_ message: String) {
        guard fd >= 0, written < Self.limit else { return }
        let data = Data((message + "\n").utf8)
        if SecureFiles.writeAll(fd, data) == nil { written += data.count }
    }
}
#endif
