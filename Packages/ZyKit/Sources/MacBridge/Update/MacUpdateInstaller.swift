// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation
import Synchronization

/// The disk side of updates: unpack the verified zip with `ditto`, read
/// code signatures, copy the new app next to the running one, and swap it
/// in with `FileManager.replaceItemAt` (an atomic exchange on APFS).
public struct MacUpdateInstaller: UpdateInstalling {
    let signatures: CodeSignatureReader
    /// Seconds `ditto` may take for one unpack or copy.
    let toolTimeout: TimeInterval

    public init(signatures: CodeSignatureReader = CodeSignatureReader(), toolTimeout: TimeInterval = 300) {
        self.signatures = signatures
        self.toolTimeout = toolTimeout
    }

    public func signature(of app: URL) -> CodeSignatureFacts {
        signatures.facts(of: app)
    }

    /// `ditto -x -k` into a new private folder, then exactly one real `.app`
    /// folder at the top (macOS's own `__MACOSX` resource folder aside).
    public func extractApp(from archive: URL, into folder: URL) async throws -> URL {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw UpdateFailure.installFailed
        }
        let status = await ToolRun.run(
            "/usr/bin/ditto", ["-x", "-k", archive.path(percentEncoded: false), folder.path(percentEncoded: false)],
            timeout: toolTimeout)
        guard status == 0 else { throw UpdateFailure.badArchive }
        return try Self.singleApp(in: folder)
    }

    static func singleApp(in folder: URL) throws -> URL {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
            .filter { $0 != "__MACOSX" }
        guard names.count == 1, let name = names.first, name.hasSuffix(".app") else { throw UpdateFailure.badArchive }
        // lstat on the path without a trailing slash (which would follow a
        // link): a link named like an app is refused, never followed.
        var st = stat()
        let entry = folder.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false)
        guard lstat(entry, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else {
            throw UpdateFailure.badArchive
        }
        return folder.appending(path: name, directoryHint: .isDirectory)
    }

    public func stage(_ app: URL, at destination: URL) async throws {
        let status = await ToolRun.run(
            "/usr/bin/ditto", [app.path(percentEncoded: false), destination.path(percentEncoded: false)],
            timeout: toolTimeout)
        guard status == 0 else { throw UpdateFailure.notWritable }
    }

    public func replace(_ running: URL, with staged: URL) throws {
        do {
            _ = try FileManager.default.replaceItemAt(running, withItemAt: staged)
        } catch {
            throw UpdateFailure.installFailed
        }
    }

    public func canReplace(_ running: URL) -> Bool {
        let fm = FileManager.default
        return fm.isWritableFile(atPath: running.deletingLastPathComponent().path(percentEncoded: false))
            && fm.isWritableFile(atPath: running.path(percentEncoded: false))
    }

    public func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Runs a system tool with no input and no output, ending it after `timeout`.
enum ToolRun {
    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) async -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let ended = Mutex(false)
        return await withCheckedContinuation { (c: CheckedContinuation<Int32, Never>) in
            process.terminationHandler = { finished in
                ended.withLock { $0 = true }
                c.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                c.resume(returning: -1)
                return
            }
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                // Only while it has not ended, so the number cannot belong to another process yet.
                ended.withLock { if !$0 { kill(pid, SIGKILL) } }
            }
        }
    }
}
